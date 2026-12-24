import Foundation

/// Keeps the edits a language model prefers. A proposer that rewrites more than it should still proposes most
/// fixes; the model reads each edit in place and keeps it only when the edited text is clearly more likely than
/// the text as written.
public struct EditVerifier: Sendable {
    /// The log probability of each of `continuations` after `before`; nil for one that could not be scored.
    public typealias Score = @Sendable (_ before: String, _ continuations: [String]) async throws -> [Double?]

    public struct Result: Sendable, Hashable {
        public var accepted: [TextEdit]
        /// Per proposed edit, the log probability of the edited text minus that of the text as written, in nats;
        /// nil when it could not be scored.
        public var margins: [Double?]
    }

    public static let defaultTextAfter = 120
    static let sentenceEnds: Set<Character> = [".", "!", "?", "\n", "。", "！", "？", "؟"]

    public var margin: Double
    /// Earlier edits with at least this margin stay in the text before later ones; nil scores every edit in the
    /// text as written. Either way margins do not depend on `margin`, so one pass can be judged at any threshold.
    public var contextMargin: Double?
    /// How many characters after an edit are read with it, at most.
    public var textAfterLimit: Int

    public init(margin: Double = 2, contextMargin: Double? = 0, textAfterLimit: Int = defaultTextAfter) {
        self.margin = margin
        self.contextMargin = contextMargin
        self.textAfterLimit = textAfterLimit
    }

    public func verify(_ edits: [TextEdit], in text: String, score: Score) async throws -> Result {
        let characters = Array(text)
        var accepted: [TextEdit] = []
        var margins: [Double?] = []
        var context: [TextEdit] = []
        for (index, edit) in edits.enumerated() {
            try Task.checkCancellation()
            let before = TextEdit.apply(context, to: String(characters[..<edit.range.lowerBound]))
            let next = edits.indices.contains(index + 1) ? edits[index + 1].range.lowerBound : characters.count
            let after = Self.textAfter(characters, from: edit.range.upperBound, upTo: next, limit: textAfterLimit)
            let logprobs = try await Self.logprobs(of: [edit.original + after, edit.replacement + after], after: before, score: score)
                .compactMap { $0 }
            let gain = logprobs.count == 2 ? logprobs[1] - logprobs[0] : nil
            margins.append(gain)
            guard let gain else { continue }
            if let contextMargin, gain > contextMargin { context.append(edit) }
            if gain >= margin { accepted.append(edit) }
        }
        return Result(accepted: accepted, margins: margins)
    }

    /// What `score` gives, or nil for every text when it fails.
    private static func logprobs(of continuations: [String], after before: String, score: Score) async throws -> [Double?] {
        do {
            return try await score(before, continuations)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return continuations.map { _ in nil }
        }
    }

    /// To the end of the sentence or the next edit, so both versions are read with the words that follow them
    /// but not with another error.
    static func textAfter(_ characters: [Character], from start: Int, upTo end: Int, limit: Int) -> String {
        let stop = end
        var end = start
        while end < stop, end - start < limit {
            let character = characters[end]
            end += 1
            if sentenceEnds.contains(character) { break }
        }
        return String(characters[start..<end])
    }
}

/// An edit with the log probability of the edited text minus that of the text as written, in nats.
public struct ScoredEdit: Sendable, Hashable {
    public var edit: TextEdit
    public var margin: Double
}

extension EditVerifier {
    /// A word and the spellings that could replace it.
    struct Candidates: Sendable {
        var range: Range<Int>
        var replacements: [String]
    }

    /// For each word in order, the candidate the model finds most likely in its place, scored against the word as
    /// written, each followed by the text up to the end of the sentence or the next word. As in `verify`, an
    /// earlier pick with a positive margin stays in the text before later words. A word whose written form or
    /// every candidate failed to score is left out.
    static func best(
        of words: [Candidates], in characters: [Character], textAfterLimit: Int, score: Score
    ) async throws -> [ScoredEdit] {
        var result: [ScoredEdit] = []
        var context: [TextEdit] = []
        for (index, word) in words.enumerated() {
            try Task.checkCancellation()
            let range = word.range
            let original = String(characters[range])
            let before = TextEdit.apply(context, to: String(characters[..<range.lowerBound]))
            let next = words.indices.contains(index + 1) ? words[index + 1].range.lowerBound : characters.count
            let after = textAfter(characters, from: range.upperBound, upTo: max(next, range.upperBound), limit: textAfterLimit)
            let scored = try await logprobs(of: ([original] + word.replacements).map { $0 + after }, after: before, score: score)
            guard let written = scored.first.flatMap({ $0 }) else { continue }
            var best: (word: String, logprob: Double)?
            for (candidate, value) in zip(word.replacements, scored.dropFirst()) {
                guard let value, value > best?.logprob ?? -.infinity else { continue }
                best = (candidate, value)
            }
            guard let best else { continue }
            let edit = TextEdit(range: range, original: original, replacement: best.word)
            let margin = best.logprob - written
            if margin > 0 { context.append(edit) }
            result.append(ScoredEdit(edit: edit, margin: margin))
        }
        return result
    }
}
