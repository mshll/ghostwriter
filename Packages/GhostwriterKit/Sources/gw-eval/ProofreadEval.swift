import Actions
import Foundation
import Inference
import Prompting
import Proofing
import Synchronization

struct ProofreadRow: Decodable {
    var id: String
    var lang: String
    var kind: String
    var text: String?
    var truth: String
    /// For a row proofread as a selection that starts mid-sentence: the words of the sentence before it.
    var before: String?
}

struct ProofreadResult: Encodable {
    var id: String
    var lang: String
    var kind: String
    var corrected: String?
    var failure: String?
    var injected = 0
    var fixed = 0
    var otherWords = 0
    var overEdits = 0
    var exact = false
    var unchanged = false
}

struct ProofreadTally: Encodable {
    var rows: Int
    var failures: Int
    var exact: Int
    var unchanged: Int
    var injected: Int
    var fixed: Int
    var otherWords: Int
    var overEdits: Int
    var overEditedRows: Int

    init(_ results: [ProofreadResult]) {
        let answered = results.filter { $0.failure == nil }
        rows = results.count
        failures = rows - answered.count
        exact = answered.filter(\.exact).count
        unchanged = answered.filter(\.unchanged).count
        injected = answered.map(\.injected).reduce(0, +)
        fixed = answered.map(\.fixed).reduce(0, +)
        otherWords = answered.map(\.otherWords).reduce(0, +)
        overEdits = answered.map(\.overEdits).reduce(0, +)
        overEditedRows = answered.filter { $0.overEdits > 0 }.count
    }

    static let header = "  rows  fails  exact  fixed  over-edit  edit-rows"

    var line: String {
        let answered = rows - failures
        return [
            String(rows).leftPadded(6), String(failures).leftPadded(7),
            percent(TypoTally.ratio(exact, answered)).leftPadded(7),
            percent(TypoTally.ratio(fixed, injected)).leftPadded(7),
            percent(TypoTally.ratio(overEdits, otherWords)).leftPadded(11),
            percent(TypoTally.ratio(overEditedRows, answered)).leftPadded(11),
        ].joined()
    }
}

/// One way to correct a row: which proposer, and the verifier margin when the model checks its edits.
struct ProofreadConfig: Encodable {
    var name: String
    var all: ProofreadTally
    var byLanguage: [String: ProofreadTally]
    var byKind: [String: ProofreadTally]
}

struct ProposedRow: Codable {
    var output: String?
    var failure: String?
    var milliseconds: Double
}

struct VerifiedRow: Encodable {
    var id: String
    var proposer: String
    var edits: [String]
    var margins: [Double?]
    var milliseconds: Double
}

struct ProofreadReport: Encodable {
    var configs: [ProofreadConfig]
    var proposerP50: Double
    var proposerP95: Double
    var verifyP50: Double?
    var verifyP95: Double?
    var verified: [VerifiedRow]
}

private let verifierMargins: [Double] = [0, 1, 2, 3, 4, 6]

@MainActor
func evaluateProofread(_ options: Options, set: URL) async throws {
    let rows = try loadProofreadRows(from: set, limit: options.limit)
    if rows.contains(where: { $0.before != nil }) {
        try await evaluateSentenceStart(rows, options: options)
        return
    }
    let proposals = try await proposeWithFoundationModels(rows, options: options)

    var configs: [ProofreadConfig] = []
    func add(_ name: String, _ corrected: (ProofreadRow) -> String?) {
        let results = rows.map { row in
            var result = ProofreadResult(id: row.id, lang: row.lang, kind: row.kind)
            if let text = corrected(row) {
                measure(text, original: row.text ?? "", truth: row.truth, into: &result)
            } else {
                result.failure = proposals[row.id]?.failure ?? "no proposal"
            }
            return result
        }
        configs.append(ProofreadConfig(
            name: name, all: ProofreadTally(results),
            byLanguage: Dictionary(grouping: results, by: \.lang).mapValues(ProofreadTally.init),
            byKind: Dictionary(grouping: results, by: \.kind).mapValues(ProofreadTally.init)
        ))
    }
    add("as written") { $0.text }
    add("apple model") { row in proposals[row.id]?.output.map { Proofread(original: row.text ?? "", modelOutput: $0).corrected } }

    var verified: [VerifiedRow] = []
    var base: [String: BaseProposer.Output] = [:]
    var loaded: CompletionEngine?
    func engine() async throws -> CompletionEngine {
        if let loaded { return loaded }
        let engine = try await Harness.load(options).engine
        loaded = engine
        return engine
    }
    if options.baseProposer != .none {
        let engine = try await engine()
        let proposer = BaseProposer(engine: engine, lookahead: options.lookahead)
        base = try await proposer.propose(rows, cache: options.baseCache)
        add("base model") { row in base[row.id].map { Proofread(original: row.text ?? "", modelOutput: $0.output).corrected } }
        let times = base.values.map(\.milliseconds)
        let characters = rows.compactMap(\.text).map(\.count).reduce(0, +)
        print("base model p50/p95 \(format(Metrics.percentile(times, 0.5), 0)) / \(format(Metrics.percentile(times, 0.95), 0)) ms, "
            + "\(format(times.reduce(0, +) / Double(max(characters, 1)) * 600, 0)) ms per 600 characters, "
            + "\(base.values.map(\.tokens).reduce(0, +)) tokens in \(base.values.map(\.decodes).reduce(0, +)) decodes")
        if options.baseProposer == .quick {
            try printProofread(configs, options: options, report: nil)
            return
        }
    }
    if options.latencyOnly {
        let engine = try await engine()
        let score: EditVerifier.Score = { before, continuation in
            let scored = try await engine.score(prompt: before, continuation: continuation)
            guard scored.characters > 0 else { throw UnscoredContinuation() }
            return scored.logprob
        }
        try await measureCorrectorLatency(rows, textAfter: options.textAfter, score: score)
        try await measureCorrectorLatency(rows, textAfter: options.textAfter, score: score, title: "base model where it has examples") { language in
            appProposer(engine: engine, lookahead: options.lookahead, language: language)
        }
        return
    }
    if FileManager.default.fileExists(atPath: options.model.path) {
        let engine = try await engine()
        let score: EditVerifier.Score = { before, continuation in
            let scored = try await engine.score(prompt: before, continuation: continuation)
            guard scored.characters > 0 else { throw UnscoredContinuation() }
            return scored.logprob
        }
        for (index, row) in rows.enumerated() {
            guard let text = row.text else { continue }
            if let output = proposals[row.id]?.output {
                let corrected = Proofread(original: text, modelOutput: output).corrected
                verified.append(try await verify(TextEdit.edits(from: text, to: corrected), row: row, proposer: "apple", contextMargin: options.verifyContext, textAfter: options.textAfter, score: score))
            }
            let spelled = try await SpellCheck.proposedEdits(in: text, language: row.lang, textAfterLimit: options.textAfter, score: score)
            verified.append(VerifiedRow(id: row.id, proposer: "spell", edits: spelled.map(\.edit.description), margins: spelled.map(\.margin), milliseconds: 0))
            let variants = try await SpellingVariants.proposedEdits(in: text, textAfterLimit: options.textAfter, score: score)
            verified.append(VerifiedRow(id: row.id, proposer: "variants", edits: variants.map(\.edit.description), margins: variants.map(\.margin), milliseconds: 0))
            if let output = base[row.id]?.output {
                let corrected = Proofread(original: text, modelOutput: output).corrected
                verified.append(try await verify(TextEdit.edits(from: text, to: corrected), row: row, proposer: "base", contextMargin: options.verifyContext, textAfter: options.textAfter, score: score))
            }
            if (index + 1) % 50 == 0 { print("verified \(index + 1)/\(rows.count) rows") }
        }
        let byRow = Dictionary(grouping: verified, by: \.id)
        func corrected(_ row: ProofreadRow, proposers: Set<String>, margin: Double) -> String? {
            guard let text = row.text else { return nil }
            var accepted: [TextEdit] = []
            for result in byRow[row.id] ?? [] where proposers.contains(result.proposer) {
                let edits = TextEdit.edits(fromDescriptions: result.edits, in: text)
                for (edit, gain) in zip(edits, result.margins) where (gain ?? -.infinity) >= margin {
                    if !accepted.contains(where: { $0.range.overlaps(edit.range) || $0.range == edit.range }) { accepted.append(edit) }
                }
            }
            return TextEdit.apply(accepted.sorted { $0.range.lowerBound < $1.range.lowerBound }, to: text)
        }
        add("spell, scored with the word as written, 3") { corrected($0, proposers: ["spell"], margin: 3) }
        for margin in verifierMargins {
            add("apple, verified \(format(margin, 0))") { row in
                proposals[row.id]?.output == nil ? nil : corrected(row, proposers: ["apple"], margin: margin)
            }
        }
        for margin in verifierMargins {
            add("apple+spell, verified \(format(margin, 0))") { corrected($0, proposers: ["apple", "spell"], margin: margin) }
        }
        for margin in verifierMargins {
            add("variants, verified \(format(margin, 0))") { corrected($0, proposers: ["variants"], margin: margin) }
        }
        try await measureCorrector(rows, proposals: proposals, textAfter: options.textAfter, score: score, add: add)
        try await measureCorrectorLatency(rows, textAfter: options.textAfter, score: score)
        if !base.isEmpty {
            for margin in verifierMargins {
                add("base, verified \(format(margin, 0))") { row in base[row.id] == nil ? nil : corrected(row, proposers: ["base"], margin: margin) }
            }
            for margin in verifierMargins {
                add("base+spell, verified \(format(margin, 0))") { corrected($0, proposers: ["base", "spell"], margin: margin) }
            }
            var mixed = proposals
            for (id, output) in base { mixed[id] = ProposedRow(output: output.output, failure: nil, milliseconds: output.milliseconds) }
            try await measureCorrector(
                rows, proposals: mixed, name: "app corrector, base model", detectsLanguage: true, textAfter: options.textAfter, score: score, add: add
            )
            try await measureCorrectorLatency(rows, textAfter: options.textAfter, score: score, title: "base model where it has examples") { language in
                appProposer(engine: engine, lookahead: options.lookahead, language: language)
            }
        }
        let rewrites = Set(rows.filter { row in
            guard let text = row.text, let output = proposals[row.id]?.output else { return false }
            return Proofread(original: text, modelOutput: output).rewritesTooMuch
        }.map(\.id))
        print("apple rewrote \(rewrites.count) of \(rows.count) rows")
        for margin in verifierMargins {
            add("guarded apple+spell, \(format(margin, 0))") { row in
                corrected(row, proposers: rewrites.contains(row.id) ? ["spell", "variants"] : ["apple", "spell", "variants"], margin: margin)
            }
        }
    }

    let proposerTimes = proposals.values.filter { $0.failure == nil }.map(\.milliseconds)
    let verifyTimes = verified.map(\.milliseconds)
    let report = ProofreadReport(
        configs: configs,
        proposerP50: Metrics.percentile(proposerTimes, 0.5), proposerP95: Metrics.percentile(proposerTimes, 0.95),
        verifyP50: verifyTimes.isEmpty ? nil : Metrics.percentile(verifyTimes, 0.5),
        verifyP95: verifyTimes.isEmpty ? nil : Metrics.percentile(verifyTimes, 0.95),
        verified: verified
    )
    try printProofread(configs, options: options, report: report)
}

func printProofread(_ configs: [ProofreadConfig], options: Options, report: ProofreadReport?) throws {
    print("\nconfig                         " + ProofreadTally.header)
    for config in configs { print(config.name.padding(toLength: 30, withPad: " ", startingAt: 0), config.all.line) }
    print("(fixed: injected errors fixed; over-edit: other words changed; edit-rows: rows with any over-edit)")
    for config in configs where config.name != "as written" {
        print("\n\(config.name) by kind")
        for (kind, tally) in config.byKind.sorted(by: { $0.key < $1.key }) {
            print(kind.padding(toLength: 30, withPad: " ", startingAt: 0), tally.line)
        }
        print("\(config.name) by language")
        for (language, tally) in config.byLanguage.sorted(by: { $0.key < $1.key }) {
            print(language.padding(toLength: 30, withPad: " ", startingAt: 0), tally.line)
        }
    }
    guard let report else { return }
    print("\napple model p50/p95 \(format(report.proposerP50, 0)) / \(format(report.proposerP95, 0)) ms")
    if let p50 = report.verifyP50 { print("verify (per proposer) p50/p95 \(format(p50, 0)) / \(format(report.verifyP95, 0)) ms") }
    if let json = options.json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(to: json)
        print("wrote \(json.path)")
    }
}

/// The app's path: `Corrector` with the margins the app uses, Apple's outputs from the cache.
@MainActor
private func measureCorrector(
    _ rows: [ProofreadRow], proposals: [String: ProposedRow], name: String = "app corrector", detectsLanguage: Bool = false,
    textAfter: Int, score: @escaping EditVerifier.Score, add: (String, (ProofreadRow) -> String?) -> Void
) async throws {
    struct CachedFailure: Error {}
    let corrector = Corrector(textAfterLimit: textAfter)
    var corrected: [String: String] = [:]
    for row in rows {
        guard let text = row.text else { continue }
        let cached = proposals[row.id]
        let outcome = try await corrector.corrections(
            in: text, language: detectsLanguage ? LanguageDetector.language(ofTextBefore: text) : row.lang,
            propose: { _ in
                guard let output = cached?.output else { throw CachedFailure() }
                return output
            },
            score: score
        )
        corrected[row.id] = TextEdit.apply(outcome.edits, to: text)
    }
    add(name) { corrected[$0.id] }
}

/// Apple's on-device model, run live.
func appleProposer() -> Corrector.Propose {
    let assistant = WritingAssistant()
    return { text in
        var output = text
        for try await partial in assistant.run(.fixGrammar, on: text) { output = partial }
        return output
    }
}

/// The suggestion model where its examples cover the language, as when Apple's model is unavailable, else Apple's.
func appProposer(engine: CompletionEngine, lookahead: Int, language: String?) -> (propose: Corrector.Propose, sharesEngine: Bool) {
    guard case .suggestionModel(let proofreader) = FixProposer(language: language, suggestionModelReady: true, appleModelAvailable: false) else {
        return (appleProposer(), false)
    }
    return ({ text in
        try await proofreader.correct(text) { prompt, draft, maxTokens in
            try await engine.rewrite(prompt: prompt, draft: draft, maxTokens: maxTokens, lookahead: lookahead).text
        }
    }, true)
}

/// Whole runs with the proposer live, by scope size, after a warm-up, median of 3: the proposer alone, then
/// everything, with the number of scoring calls and their time. `proposer` picks the proposer for a language.
@MainActor
func measureCorrectorLatency(
    _ rows: [ProofreadRow], textAfter: Int, score: @escaping EditVerifier.Score, title: String = "Apple's model",
    proposer: (String?) -> (propose: Corrector.Propose, sharesEngine: Bool) = { _ in (appleProposer(), false) }
) async throws {
    let corrector = Corrector(textAfterLimit: textAfter)
    let calls = Mutex<(count: Int, milliseconds: Double)>((0, 0))
    let counted: EditVerifier.Score = { before, continuation in
        let start = ContinuousClock.now
        defer { calls.withLock { $0 = ($0.count + 1, $0.milliseconds + milliseconds(since: start)) } }
        return try await score(before, continuation)
    }
    func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }
    _ = try? await proposer("en").propose("Warm up the model with a short sentence.")
    print("\n\(title)\nlang  chars  propose ms  total ms  scores  score ms  edits")
    for language in ["en", "fr", "ar"] {
        // Rows whose text is in another language than their label would time a translation, not a correction.
        let texts = rows.filter { $0.lang == language && $0.kind != "clean" }.compactMap(\.text)
            .filter { LanguageDetector.language(ofTextBefore: $0)?.hasPrefix(language) == true }
        for size in [300, 600, 1_000, 2_000] {
            var scope = ""
            for text in texts where scope.count + text.count + 2 <= size {
                scope += (scope.isEmpty ? "" : "\n\n") + text
            }
            let detected = LanguageDetector.language(ofTextBefore: scope)
            let (live, sharesEngine) = proposer(detected)
            var proposing: [Double] = []
            var totals: [Double] = []
            var edits = 0
            for _ in 0..<3 {
                let start = ContinuousClock.now
                _ = try? await live(scope)
                proposing.append(milliseconds(since: start))
                calls.withLock { $0 = (0, 0) }
                let begin = ContinuousClock.now
                edits = try await corrector.corrections(
                    in: scope, language: detected, propose: live, score: counted, proposesFirst: sharesEngine
                ).edits.count
                totals.append(milliseconds(since: begin))
            }
            let scored = calls.withLock { $0 }
            print([language + "  ", String(scope.count).leftPadded(5), format(median(proposing), 0).leftPadded(11),
                   format(median(totals), 0).leftPadded(9), String(scored.count).leftPadded(7),
                   format(scored.milliseconds, 0).leftPadded(9), String(edits).leftPadded(6)].joined(separator: " "))
        }
    }
}

func loadProofreadRows(from url: URL, limit: Int?) throws -> [ProofreadRow] {
    let decoder = JSONDecoder()
    let rows = try String(contentsOf: url, encoding: .utf8)
        .split(whereSeparator: \.isNewline)
        .filter { !$0.allSatisfy(\.isWhitespace) }
        .map { try decoder.decode(ProofreadRow.self, from: Data($0.utf8)) }
        .filter { $0.text != nil }
    return limit.map { Array(rows.prefix($0)) } ?? rows
}

/// Apple's model is slow to run over a whole set, so its outputs are kept next to the set and reused.
func proposeWithFoundationModels(_ rows: [ProofreadRow], options: Options) async throws -> [String: ProposedRow] {
    let cacheURL = options.proposerCache
    var cache: [String: ProposedRow] = [:]
    if let cacheURL, FileManager.default.fileExists(atPath: cacheURL.path) {
        cache = try JSONDecoder().decode([String: ProposedRow].self, from: Data(contentsOf: cacheURL))
    }
    let assistant = WritingAssistant()
    var proposals: [String: ProposedRow] = [:]
    for (index, row) in rows.enumerated() {
        guard let text = row.text else { continue }
        let key = "\(row.id)|\(text.hashValueStable)"
        if let cached = cache[key] {
            proposals[row.id] = cached
            continue
        }
        let start = ContinuousClock.now
        var output = ""
        var failure: String?
        do {
            for try await snapshot in assistant.run(.fixGrammar, on: text) { output = snapshot }
        } catch {
            failure = String(describing: error)
        }
        let proposed = ProposedRow(output: failure == nil ? output : nil, failure: failure, milliseconds: milliseconds(since: start))
        proposals[row.id] = proposed
        cache[key] = proposed
        if options.verbose { print("\(row.id) \(format(proposed.milliseconds, 0)) ms: \(clip(output, 120))") }
        if (index + 1) % 50 == 0 {
            print("proposed \(index + 1)/\(rows.count) rows")
            if let cacheURL { try JSONEncoder().encode(cache).write(to: cacheURL) }
        }
    }
    if let cacheURL { try JSONEncoder().encode(cache).write(to: cacheURL) }
    return proposals
}

private func verify(
    _ edits: [TextEdit], row: ProofreadRow, proposer: String, contextMargin: Double?, textAfter: Int, score: @escaping EditVerifier.Score
) async throws -> VerifiedRow {
    let start = ContinuousClock.now
    let result = try await EditVerifier(margin: 0, contextMargin: contextMargin, textAfterLimit: textAfter).verify(edits, in: row.text ?? "", score: score)
    return VerifiedRow(
        id: row.id, proposer: proposer, edits: edits.map(\.description), margins: result.margins,
        milliseconds: milliseconds(since: start)
    )
}

func measure(_ corrected: String, original text: String, truth: String, into result: inout ProofreadResult) {
    let original = words(text)
    let truthWords = words(truth)
    let correctedWords = words(corrected)
    result.corrected = corrected
    result.exact = corrected == truth
    result.unchanged = corrected == text
    guard original.count == truthWords.count else { return }
    let injected = Set(original.indices.filter { original[$0] != truthWords[$0] })
    let truthLost = removedOffsets(correctedWords.difference(from: truthWords))
    let originalLost = removedOffsets(correctedWords.difference(from: original))
    result.injected = injected.count
    result.fixed = injected.subtracting(truthLost).count
    result.otherWords = original.count - injected.count
    result.overEdits = originalLost.subtracting(injected).count
}

private func words(_ text: String) -> [String] {
    text.split(whereSeparator: \.isWhitespace).map(String.init)
}

private func removedOffsets(_ difference: CollectionDifference<String>) -> Set<Int> {
    Set(difference.removals.map { change in
        switch change {
        case .remove(let offset, _, _), .insert(let offset, _, _): offset
        }
    })
}

private extension TextEdit {
    var description: String { "\(range.lowerBound)-\(range.upperBound)\t\(original)\t\(replacement)" }

    static func edits(fromDescriptions descriptions: [String], in text: String) -> [TextEdit] {
        descriptions.compactMap { line in
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let bounds = parts.first?.split(separator: "-").compactMap { Int($0) } ?? []
            guard parts.count == 3, bounds.count == 2 else { return nil }
            return TextEdit(range: bounds[0]..<bounds[1], original: parts[1], replacement: parts[2])
        }
    }
}
