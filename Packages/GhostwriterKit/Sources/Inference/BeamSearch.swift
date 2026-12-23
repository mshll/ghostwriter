import Foundation

struct ScoredPath {
    var logprob = 0.0
    var ends: [Int] = []
    var logprobs: [Double] = []

    func appending(end: Int, logprob tokenLogprob: Double) -> ScoredPath {
        ScoredPath(logprob: logprob + tokenLogprob, ends: ends + [end], logprobs: logprobs + [tokenLogprob])
    }
}

struct Beam {
    var sequence = Session.baseSequence
    /// Index of the parent in the list being expanded; -1 once the beam owns `sequence`.
    var parent = -1
    var tokens: [Int32] = []
    var bytes: [UInt8] = []
    var path = ScoredPath()
    var probabilitySum = 0.0
    var probabilityCount = 0
    var pendingSentenceEnd = false
    var endsSentence = false

    var meanProbability: Double { probabilityCount > 0 ? probabilitySum / Double(probabilityCount) : 0 }

    func extended(with token: Int32, piece: ArraySlice<UInt8>, logprob: Double, parent: Int) -> Beam {
        var child = self
        child.sequence = -1
        child.parent = parent
        child.tokens.append(token)
        child.bytes += piece
        child.path = path.appending(end: child.bytes.count, logprob: logprob)
        return child
    }

    func remaining(_ required: [UInt8]) -> ArraySlice<UInt8> {
        bytes.count < required.count ? required[bytes.count...] : []
    }

    func follows(_ required: [UInt8]) -> Bool {
        bytes.count >= required.count ? bytes.starts(with: required) : required.starts(with: bytes)
    }
}

struct FinishedText {
    var bytes: [UInt8]
    var path: ScoredPath
    var parked: Int?
}

struct ParkedBeam {
    var id: Int
    var beam: Beam
    var slot: Int
}

final class BeamSearch {
    static let parkLimit = 6

    private let session: Session
    private(set) var request: CompletionRequest
    let prompt: PreparedPrompt
    let rootVersion: Int
    private let abort: AbortSignal
    private let parks: Bool
    private let inline: Bool
    private let width: Int
    private let topK: Int
    private let maxWords: Double
    private let stopStrings: [String]
    private let lineStopStrings: [String]
    private(set) var required: [UInt8]
    private var anchor = 0
    private var echoSource: String
    private var echoGrams: Set<String>
    private var spaceBeforeCandidates: Bool
    private(set) var steps = 0
    private var pending: [Beam] = []
    private var finished: [FinishedText] = []
    private var parked: [ParkedBeam] = []
    private var nextParkedID = 0
    private var parkRequested = false
    private var expanding: Set<Int32> = []
    /// Mid-line, by the bytes since the prompt: the log probability of a text and the first token after the caret.
    private var fits: [[UInt8]: Double] = [:]
    private var tokensAfter: [String: Int32?] = [:]

    private static let draftMinimumWords = 8.0
    private static let newline: UInt8 = 0x0A
    private static let space: UInt8 = 0x20

    init(session: Session, request: CompletionRequest, prompt: PreparedPrompt, abort: AbortSignal, parks: Bool) {
        self.session = session
        self.request = request
        self.prompt = prompt
        self.abort = abort
        rootVersion = session.rootVersion
        inline = request.mode == .inline
        self.parks = parks && inline
        let beams = min(max(request.beams, 1), session.maxBeams)
        let midLineBeams = request.textAfter.isEmpty ? beams : min(beams, max(request.tuning.midLineBeams ?? beams, 1))
        width = inline ? midLineBeams : min(beams, 2)
        topK = max(request.topK, 1)
        maxWords = Double(max(request.maxWords, 1))
        stopStrings = request.stopStrings.filter { !$0.isEmpty && !$0.hasPrefix("\n") }
        lineStopStrings = request.stopStrings.filter { $0.hasPrefix("\n") }
        required = prompt.required
        spaceBeforeCandidates = TextRules.endsWithSpaceAfterText(prompt.tail + TextRules.decodeComplete(prompt.required))
        echoSource = prompt.context
        echoGrams = TextRules.wordGrams(TextRules.words(prompt.context), length: TextRules.echoWords)
    }

    private func stopIndex(in text: String) -> String.Index? {
        let anywhere = stopStrings.compactMap { text.range(of: $0)?.lowerBound }.min()
        guard !lineStopStrings.isEmpty else { return anywhere }
        for index in text.indices where text[index] == "\n" {
            if let anywhere, index >= anywhere { break }
            let rest = text[index...]
            if lineStopStrings.contains(where: { rest.hasPrefix($0) }) { return index }
        }
        return anywhere
    }

    private var context: any DecodeContext { session.context }
    private var vocabulary: LlamaVocabulary { session.vocabulary }

    private var isNarrowed: Bool {
        guard inline, let narrowAfter = request.tuning.narrowAfterSteps else { return false }
        return steps >= narrowAfter
    }

    private var maxDepth: Int { (inline ? request.maxWords * 3 + 6 : 120) + required.count }

    var isDone: Bool {
        guard !pending.isEmpty else { return !isMidLine || fits.isEmpty || fits[required] != nil }
        if isLineEnd, request.tuning.ranksByExpectedSavings {
            return request.tuning.lineEndLookahead.map(isSettled) ?? false
        }
        guard let margin = request.tuning.earlyStopMargin, let bestFinished = finished.map({ score($0.path) }).max(),
              let bestLive = pending.map({ score($0.path) }).max() else { return false }
        return bestFinished >= bestLive + margin
    }

    var stableText: String? {
        guard var common = pending.first?.bytes else { return nil }
        for beam in pending.dropFirst() {
            common = Array(common.prefix(zip(common, beam.bytes).prefix { $0 == $1 }.count))
        }
        guard common.count > required.count, common.starts(with: required) else { return nil }
        let text = TextRules.trimmingTrailingWhitespace(TextRules.trimmingPartialWord(TextRules.decodeComplete(common[required.count...])))
        return TextRules.hasWordCharacter(text) ? text : nil
    }

    func start() throws {
        _ = session.workRow.update(fromContentsOf: UnsafeBufferPointer(session.promptLogits))
        guard let row = session.workRow.baseAddress else { throw InferenceError.decodeFailed(-1) }
        let root = Beam()
        var children: [Beam] = []
        expand(root, parent: 0, row: row, biased: false, slot: nil, into: &children)
        try select(children, parents: [root])
    }

    func step() throws {
        if abort.isCancelled || Task.isCancelled { throw CancellationError() }
        let decoding = pending
        let unchanged = unchangedLine()
        do {
            try context.decode(decoding.map {
                DecodeEntry(token: $0.tokens.last ?? 0, position: prompt.tokens.count + $0.tokens.count - 1, sequence: $0.sequence, wantsLogits: true)
            } + (unchanged?.entries ?? []))
        } catch {
            if let unchanged { session.discard(unchanged) }
            throw error
        }
        if let unchanged { fits[required] = try session.collect(unchanged, offset: decoding.count) }
        steps += 1
        expanding = Set(decoding.map(\.sequence))
        defer { expanding = [] }
        var children: [Beam] = []
        for (index, beam) in decoding.enumerated() {
            guard let row = context.logits(at: index) else { throw InferenceError.decodeFailed(-1) }
            if beam.tokens.count >= maxDepth {
                finishAtLimit(beam, row: row)
            } else {
                expand(beam, parent: index, row: row, biased: false, slot: nil, into: &children)
            }
        }
        try select(children, parents: decoding)
    }

    func follow(_ request: CompletionRequest, appended: [UInt8], anchor: Int) throws -> Bool {
        self.request = request
        required += appended
        spaceBeforeCandidates = TextRules.endsWithSpaceAfterText(prompt.tail + TextRules.decodeComplete(required))
        if anchor != self.anchor {
            self.anchor = anchor
            let typed = TextRules.decodeComplete(required.prefix(anchor))
            echoSource = String((prompt.context + typed).suffix(Session.echoWindow))
            echoGrams = TextRules.wordGrams(TextRules.words(echoSource), length: TextRules.echoWords)
        }
        finished.removeAll { text(of: $0) == nil }
        fits = fits.filter { $0.key.starts(with: required) }
        var carried: [Beam] = []
        for beam in pending {
            if beam.follows(required), !doublesSpace(text(of: beam)) {
                carried.append(beam)
            } else {
                session.releaseSequence(beam.sequence)
            }
        }
        pending = carried
        var revived: [ParkedBeam] = []
        let previouslyParked = parked
        parked = []
        for entry in previouslyParked {
            if !entry.beam.follows(required) || doublesSpace(text(of: entry.beam)) {
                session.releaseSequence(entry.beam.sequence)
                session.releaseRow(entry.slot)
            } else if entry.beam.remaining(required).isEmpty, TextRules.wordUnits(text(of: entry.beam)) >= maxWords {
                parked.append(entry)
            } else {
                revived.append(entry)
            }
        }
        let revivedIDs = Set(revived.map(\.id))
        finished.removeAll { $0.parked.map(revivedIDs.contains) ?? false }
        var children: [Beam] = []
        expanding = Set(revived.map(\.beam.sequence))
        defer { expanding = [] }
        for (index, entry) in revived.enumerated() {
            expand(entry.beam, parent: index, row: session.row(entry.slot), biased: true, slot: entry.slot, into: &children)
            if !parked.contains(where: { $0.slot == entry.slot }) { session.releaseRow(entry.slot) }
        }
        try select(carried + children, parents: revived.map(\.beam))
        return !pending.isEmpty || !finished.isEmpty || fits.keys.contains { $0.count > required.count }
    }

    func release() {
        for beam in pending { session.releaseSequence(beam.sequence) }
        for entry in parked {
            session.releaseSequence(entry.beam.sequence)
            session.releaseRow(entry.slot)
        }
        pending = []
        parked = []
    }

    func ranked() -> [Candidate] {
        // A search that settled can still hold its best phrase in a live beam.
        if isLineEnd, request.tuning.ranksByExpectedSavings { return provisional() }
        if isMidLine { return fitting() }
        return best(of: finished.compactMap { entry in text(of: entry).map { appraised($0, path: entry.path) } })
    }

    var leaderEndsInCJK: Bool {
        guard let leader = pending.first, let last = text(of: leader).last else { return false }
        return TextRules.isCJK(last)
    }

    func provisional() -> [Candidate] {
        // Inserted text rarely ends a sentence, so one that does waits until it is weighed against every candidate.
        if isMidLine { return fitting().filter { TextRules.sentenceEnd(of: TextRules.trimmingTrailingWhitespace($0.text)) == .none } }
        var candidates = finished.compactMap { entry in text(of: entry).map { appraised($0, path: entry.path) } }
        for (index, beam) in pending.enumerated() {
            let raw = text(of: beam)
            let confirmed = index == 0 && raw == request.localSuffix
            let text = confirmed ? raw : TextRules.trimmingTrailingWhitespace(TextRules.trimmingPartialWord(raw))
            if TextRules.hasWordCharacter(text) { candidates.append(appraised(text, path: beam.path)) }
        }
        return best(of: candidates)
    }

    private func best(of candidates: [Candidate]) -> [Candidate] {
        let limit = min(max(request.tuning.maxCandidates, 1), session.maxBeams - 1)
        var seen = Set<String>()
        return Array(candidates.sorted { $0.score > $1.score }.filter { seen.insert($0.text).inserted }.prefix(limit))
    }

    // MARK: Mid-line

    /// Texts that fit before the text after the caret better than inserting nothing, best first.
    private func fitting() -> [Candidate] {
        guard let unchanged = fits[required] else { return [] }
        let tuning = request.tuning
        return best(of: fits.compactMap { bytes, fit in
            guard let text = text(of: bytes), !TextRules.clashes(insertion: text, before: request.textAfter) else { return nil }
            let units = TextRules.wordUnits(text)
            let gain = fit + tuning.midLineWordBonus * units - unchanged
            guard units <= maxWords, gain > tuning.midLineMargin else { return nil }
            return Candidate(text: TextRules.insertion(text, before: request.textAfter), score: gain)
        })
    }

    private func recordFit(of beam: Beam, logits: UnsafeBufferPointer<Float>, normalizer: Float) {
        guard let token = tokenAfter(TextRules.decodeComplete(beam.bytes)) else { return }
        let fit = beam.path.logprob + Double(logits[Int(token)] - normalizer)
        fits[beam.bytes] = max(fit, fits[beam.bytes] ?? fit)
    }

    private func tokenAfter(_ text: String) -> Int32? {
        let after = TextRules.insertion(text, before: request.textAfter).dropFirst(text.count) + request.textAfter
        if let known = tokensAfter[String(after)] { return known }
        let token = vocabulary.tokenize(String(after), addSpecial: false).first
        tokensAfter[String(after)] = token
        return token
    }

    /// The typed text and the text after the caret with nothing between them, until it is known how likely that is.
    private func unchangedLine() -> SequenceBatch? {
        guard isMidLine, fits[required] == nil else { return nil }
        let typed = TextRules.decodeComplete(required)
        let head = vocabulary.tokenize(TextRules.trimmingTrailingWhitespace(typed), addSpecial: false).count
        let tokens = Array(vocabulary.tokenize(typed + request.textAfter, addSpecial: false).prefix(head + 1))
        return session.batch(of: tokens, room: context.batchCapacity - pending.count)
    }

    // MARK: Selection

    private func select(_ candidates: [Beam], parents: [Beam]) throws {
        let ranked = candidates.sorted { score($0.path) > score($1.path) }
        var next = Array(ranked.prefix(isNarrowed ? 1 : width))
        let parkedSequences = Set(parked.map(\.beam.sequence))
        var claimed = Set<Int32>()
        var copies: [Int] = []
        for index in next.indices where next[index].parent >= 0 {
            let source = parents[next[index].parent].sequence
            if source != Session.baseSequence, !parkedSequences.contains(source), claimed.insert(source).inserted {
                next[index].sequence = source
            } else {
                copies.append(index)
            }
        }
        for parent in parents where parent.sequence != Session.baseSequence && !claimed.contains(parent.sequence)
            && !parkedSequences.contains(parent.sequence)
        {
            session.releaseSequence(parent.sequence)
        }
        let keptOwners = Set(next.filter { $0.parent < 0 }.map(\.sequence))
        for beam in candidates where beam.parent < 0 && !keptOwners.contains(beam.sequence) {
            session.releaseSequence(beam.sequence)
        }
        for (done, index) in copies.enumerated() {
            guard let sequence = session.allocateSequence() else {
                // Parents are released above, so pending lists only what the kept beams hold.
                let missing = Set(copies[done...])
                pending = next.indices.filter { !missing.contains($0) }.map { next[$0] }
                throw InferenceError.decodeFailed(-1)
            }
            context.copySequence(parents[next[index].parent].sequence, to: sequence)
            next[index].sequence = sequence
        }
        for index in next.indices { next[index].parent = -1 }
        pending = next
    }

    // MARK: Expansion

    private func expand(
        _ beam: Beam, parent: Int, row: UnsafeMutablePointer<Float>, biased: Bool, slot: Int?, into children: inout [Beam]
    ) {
        if !biased { applyBias(to: row, for: beam) }
        let logits = UnsafeBufferPointer(start: row, count: vocabulary.count)
        let normalizer = LogitMath.logSumExp(logits, scratch: session.scratch)
        parkRequested = false
        if beam.remaining(required).isEmpty {
            expandFree(beam, parent: parent, logits: logits, normalizer: normalizer, into: &children)
        } else {
            expandConstrained(beam, parent: parent, logits: logits, normalizer: normalizer, into: &children)
        }
        if parkRequested { park(beam, row: row, slot: slot) }
    }

    private func expandFree(
        _ beam: Beam, parent: Int, logits: UnsafeBufferPointer<Float>, normalizer: Float, into children: inout [Beam]
    ) {
        let ranked = LogitMath.topK(logits, k: topK + 16).filter { !vocabulary.isBanned($0.token) }
        guard let best = ranked.first else { return }
        if isMidLine, beam.bytes != required, !continuesWord(best.token) { recordFit(of: beam, logits: logits, normalizer: normalizer) }
        if isMidLine, beam.endsSentence { return }
        let bestProbability = exp(Double(best.logit - normalizer))
        let ratio = request.textAfter.isEmpty ? request.tuning.confidenceRatio : request.tuning.midLineConfidenceRatio
        let losesConfidence = beam.probabilityCount > 0 && bestProbability < ratio * beam.meanProbability
        let narrowedUnsure = isNarrowed && bestProbability < request.tuning.narrowedStopProbability
        if inline, losesConfidence || narrowedUnsure {
            finish(beam, trim: continuesWord(best.token))
            return
        }
        if beam.pendingSentenceEnd, vocabulary.isEndOfGeneration(best.token) || startsWithWhitespace(best.token) {
            finish(beam, trim: false)
            return
        }
        var parentFinished = false
        var kept = 0
        let floor = inline ? request.tuning.probabilityFloor : 0
        for (rank, option) in ranked.enumerated() where kept < topK {
            let logprob = Double(option.logit - normalizer)
            if rank > 0, exp(logprob) < floor { break }
            let token = option.token
            let endsText = vocabulary.isEndOfGeneration(token)
            if endsText || isParagraphBreak(vocabulary.piece(token), after: beam) {
                if !inline, TextRules.wordUnits(text(of: beam)) < Self.draftMinimumWords { continue }
            }
            if endsText {
                finishParent(beam, &parentFinished)
                continue
            }
            let piece = vocabulary.piece(token)
            if token == beam.tokens.last, piece.contains(Self.space) || beam.tokens.dropLast().last == token { continue }
            if let newline = piece.firstIndex(of: Self.newline) {
                if inline || isParagraphBreak(piece, after: beam) || closesDraft(beam, with: piece[..<newline]) {
                    if newline == piece.startIndex {
                        finishParent(beam, &parentFinished)
                    } else {
                        finish(beam, extra: Array(piece[..<newline]), extraLogprob: logprob, trim: false)
                    }
                    continue
                }
            }
            var child = beam.extended(with: token, piece: piece, logprob: logprob, parent: parent)
            child.probabilitySum += exp(logprob)
            child.probabilityCount += 1
            guard admit(&child, parent: beam, parentFinished: &parentFinished) else { continue }
            children.append(child)
            kept += 1
        }
    }

    private func expandConstrained(
        _ beam: Beam, parent: Int, logits: UnsafeBufferPointer<Float>, normalizer: Float, into children: inout [Beam]
    ) {
        let remaining = beam.remaining(required)
        let options = LogitMath.topK(logits, among: vocabulary.tokens(satisfying: remaining).lazy.map(Int.init), k: topK)
        var parentFinished = false
        for option in options {
            let piece = vocabulary.piece(option.token)
            let overflow = piece.dropFirst(remaining.count)
            if overflow.contains(Self.newline) { continue }
            let logprob = Double(option.logit - normalizer)
            var child = beam.extended(with: option.token, piece: piece, logprob: logprob, parent: parent)
            if !overflow.isEmpty {
                child.probabilitySum += exp(logprob)
                child.probabilityCount += 1
                guard admit(&child, parent: beam, parentFinished: &parentFinished) else { continue }
            }
            children.append(child)
        }
    }

    private func admit(_ child: inout Beam, parent: Beam, parentFinished: inout Bool) -> Bool {
        let text = text(of: child)
        if doublesSpace(text) || text.unicodeScalars.contains("\u{FFFD}") { return false }
        if TextRules.wordUnits(text) > maxWords {
            if !parentFinished {
                parentFinished = true
                parkRequested = true
            }
            return false
        }
        child.pendingSentenceEnd = false
        if let stop = stopIndex(in: text) {
            record(String(text[..<stop]), path: child.path)
            return false
        }
        if request.tuning.blocksEchoes, let start = TextRules.echoStart(text, source: echoSource, sourceGrams: echoGrams) {
            if !inline { record(TextRules.trimmingToBoundary(String(text[..<start])), path: parent.path) }
            return false
        }
        guard inline else { return true }
        if TextRules.repeatsLastBigram(text) { return false }
        guard TextRules.hasWordCharacter(text) else { return true }
        switch TextRules.sentenceEnd(of: text) {
        case .definite where isMidLine:
            child.endsSentence = true
            return true
        case .definite:
            finish(child, trim: false)
            return false
        case .ambiguous:
            child.pendingSentenceEnd = true
            return true
        case .none:
            return true
        }
    }

    private func applyBias(to row: UnsafeMutablePointer<Float>, for beam: Beam) {
        guard let bias = request.bias, bias.strength != 0 else { return }
        let remaining = beam.remaining(required)
        guard remaining.isEmpty || beam.bytes.allSatisfy({ $0 == Self.space }) else { return }
        let recent = prompt.tail + TextRules.decodeComplete(beam.bytes)
        guard let word = TextRules.lastWord(of: recent) else { return }
        let key = word.lowercased().replacingOccurrences(of: "’", with: "'")
        let before = recent.reversed().drop { $0 == " " || $0 == "\t" }.dropFirst(word.count)
        let phrase = TextRules.lastWord(of: String(before.reversed())).map {
            $0.lowercased().replacingOccurrences(of: "’", with: "'") + " " + key
        }
        guard let followers = phrase.flatMap({ bias.followers[$0] }) ?? bias.followers[key] else { return }
        let prefix = remaining.drop { $0 == Self.space }
        var weights: [Int32: Double] = [:]
        for (follower, weight) in followers where follower.utf8.starts(with: prefix) {
            guard let token = session.firstToken(of: follower) else { continue }
            weights[token] = max(weight, weights[token] ?? 0)
        }
        for (token, weight) in weights {
            row[Int(token)] += Float(bias.strength * log1p(weight))
        }
    }

    // MARK: Finishing

    private func park(_ beam: Beam, row: UnsafeMutablePointer<Float>, slot existing: Int?) {
        guard parks, beam.sequence != Session.baseSequence, let slot = existing ?? parkingSlot(for: beam) else {
            finish(beam, trim: false)
            return
        }
        if existing == nil { (session.row(slot)).update(from: row, count: vocabulary.count) }
        let id = nextParkedID
        nextParkedID += 1
        finish(beam, trim: false, parked: id)
        parked.append(ParkedBeam(id: id, beam: beam, slot: slot))
    }

    private func parkingSlot(for beam: Beam) -> Int? {
        if parked.count < Self.parkLimit, let slot = session.allocateRow() { return slot }
        // Not one parked during this expansion: its sequence is still a parent the selection reads.
        guard let weakest = parked.indices.filter({ !expanding.contains(parked[$0].beam.sequence) })
            .min(by: { score(parked[$0].beam.path) < score(parked[$1].beam.path) }),
              score(parked[weakest].beam.path) < score(beam.path) else { return nil }
        let evicted = parked.remove(at: weakest)
        session.releaseSequence(evicted.beam.sequence)
        for index in finished.indices where finished[index].parked == evicted.id { finished[index].parked = nil }
        return evicted.slot
    }

    private func finishAtLimit(_ beam: Beam, row: UnsafeMutablePointer<Float>) {
        let logits = UnsafeBufferPointer(start: row, count: vocabulary.count)
        let next = LogitMath.topK(logits, k: 16).first { !vocabulary.isBanned($0.token) }
        finish(beam, trim: next.map { continuesWord($0.token) } ?? true)
    }

    private func finishParent(_ beam: Beam, _ done: inout Bool) {
        guard !done else { return }
        done = true
        finish(beam, trim: false)
    }

    private func finish(_ beam: Beam, extra: [UInt8] = [], extraLogprob: Double? = nil, trim: Bool, parked: Int? = nil) {
        guard beam.remaining(required).isEmpty else { return }
        let text = TextRules.decodeComplete(beam.bytes.dropFirst(required.count) + extra)
        let path = extraLogprob.map { beam.path.appending(end: beam.bytes.count + extra.count, logprob: $0) } ?? beam.path
        record(trim ? TextRules.trimmingPartialWord(text) : text, path: path, parked: parked)
    }

    private func record(_ text: String, path: ScoredPath, parked: Int? = nil) {
        let text = TextRules.trimmingTrailingWhitespace(inline ? text : TextRules.truncatingAtRepeatedLine(text))
        guard TextRules.hasWordCharacter(text) else { return }
        finished.append(FinishedText(bytes: required + Array(text.utf8), path: path, parked: parked))
    }

    // MARK: Scoring and text

    /// Drafts rank by mean logprob so a long paragraph is not outranked by an early stop.
    private var lengthPenalty: Double { inline ? request.tuning.lengthPenalty : 1 }

    private func score(_ path: ScoredPath) -> Double {
        var logprob = path.logprob
        var tokens = path.ends.count
        for (end, tokenLogprob) in zip(path.ends, path.logprobs) {
            guard end <= anchor else { break }
            logprob -= tokenLogprob
            tokens -= 1
        }
        return LogitMath.normalizedScore(logprob: logprob, tokens: tokens, lengthPenalty: lengthPenalty)
    }

    private var isLineEnd: Bool { inline && request.textAfter.isEmpty }

    private var isMidLine: Bool { inline && !request.textAfter.isEmpty }

    private struct Word {
        var end: Int
        var characters: Int
        /// The probability of the word given the words before it.
        var chance: Double
    }

    private func appraised(_ text: String, path: ScoredPath) -> Candidate {
        guard isLineEnd, request.tuning.ranksByExpectedSavings else { return Candidate(text: text, score: score(path)) }
        let bytes = Array(text.utf8)
        let words = words(in: bytes, path: path)
        let unsureStarts = zip(words, words.dropFirst()).filter { isUnsure($1) }.map {
            String(decoding: bytes[..<$0.0.end], as: UTF8.self).count
        }
        return Candidate(text: text, score: log(expectedSavings(words)), unsureStarts: unsureStarts)
    }

    private func isUnsure(_ word: Word) -> Bool { word.chance < request.tuning.unsureChance }

    /// Each word's characters times the probability that the text up to the end of that word is what comes next.
    private func expectedSavings(_ words: [Word]) -> Double {
        var chance = 1.0
        return words.reduce(0) { savings, word in
            chance *= word.chance
            return savings + chance * Double(word.characters)
        }
    }

    private func words(in text: [UInt8], path: ScoredPath) -> [Word] {
        var words: [Word] = []
        var logprob = 0.0
        var characters = 0
        var start = 0
        for (end, tokenLogprob) in zip(path.ends, path.logprobs) {
            let isTyped = end <= anchor
            let end = min(end - required.count, text.count)
            if start > 0, start < end, text[start] == Self.space || TextRules.startsWithCJK(text[start..<end]) {
                words.append(Word(end: start, characters: characters, chance: exp(logprob)))
                characters = 0
                logprob = 0
            }
            if !isTyped { logprob += tokenLogprob }
            guard end > start else { continue }
            characters += text[start..<end].count { $0 & 0xC0 != 0x80 }
            start = end
            if start == text.count { break }
        }
        return words + [Word(end: text.count, characters: characters, chance: exp(logprob))]
    }

    /// Whether what shows would stay the same if every live beam went on as well as `lookahead` characters more allow.
    private func isSettled(lookahead: Double) -> Bool {
        guard let best = provisional().first.map({ exp($0.score) }) else { return false }
        return pending.allSatisfy { beam in
            let text = text(of: beam)
            guard TextRules.hasWordCharacter(text) else { return false }
            let words = words(in: Array(text.utf8), path: beam.path)
            let mayGrow = !words.dropFirst().contains(where: isUnsure)
            let chance = words.reduce(1) { $0 * $1.chance }
            return expectedSavings(words) + (mayGrow ? chance * lookahead : 0) <= best
        }
    }

    private func text(of finished: FinishedText) -> String? { text(of: finished.bytes) }

    private func text(of bytes: [UInt8]) -> String? {
        guard bytes.count > required.count, bytes.starts(with: required) else { return nil }
        let text = TextRules.decodeComplete(bytes[required.count...])
        return TextRules.hasWordCharacter(text) && !doublesSpace(text) ? text : nil
    }

    /// After a lone space token the model often writes the next word with its own space.
    private func doublesSpace(_ text: String) -> Bool {
        spaceBeforeCandidates && text.first.map { $0.isWhitespace && !$0.isNewline } == true
    }

    private func text(of beam: Beam) -> String {
        guard beam.remaining(required).isEmpty else { return "" }
        return TextRules.decodeComplete(beam.bytes.dropFirst(required.count))
    }

    private func continuesWord(_ token: Int32) -> Bool {
        !vocabulary.isEndOfGeneration(token) && TextRules.continuesWord(vocabulary.pieceText(token))
    }

    /// Base models drift into unrelated text after a line break, so a long enough draft ends at one.
    private func closesDraft(_ beam: Beam, with head: ArraySlice<UInt8>) -> Bool {
        TextRules.wordUnits(text(of: beam) + String(decoding: head, as: UTF8.self)) >= Self.draftMinimumWords
    }

    private func isParagraphBreak(_ piece: ArraySlice<UInt8>, after beam: Beam) -> Bool {
        piece.contains(Self.newline) && TextRules.containsBlankLine(beam.bytes.suffix(8) + piece)
    }

    private func startsWithWhitespace(_ token: Int32) -> Bool {
        guard let first = vocabulary.piece(token).first else { return false }
        return first == Self.space || first == Self.newline || first == 0x09
    }
}
