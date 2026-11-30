import Foundation

/// Keeps the edits a language model prefers. A proposer that rewrites more than it should still proposes most
/// fixes; the model reads each edit in place and keeps it only when the edited text is clearly more likely than
/// the text as written.
public struct EditVerifier: Sendable {
    /// The log probability of `continuation` after `before`.
    public typealias Score = @Sendable (_ before: String, _ continuation: String) async throws -> Double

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
            let gain: Double?
            do {
                let written = try await score(before, edit.original + after)
                let edited = try await score(before, edit.replacement + after)
                gain = edited - written
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                gain = nil
            }
            margins.append(gain)
            guard let gain else { continue }
            if let contextMargin, gain > contextMargin { context.append(edit) }
            if gain >= margin { accepted.append(edit) }
        }
        return Result(accepted: accepted, margins: margins)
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
    /// Scores the word as written and each candidate in its place, each followed by the rest of the sentence;
    /// nil when no candidate could be scored. A failed score leaves that candidate out.
    static func best(
        of candidates: [String], replacing range: Range<Int>, in characters: [Character], textAfterLimit: Int, score: Score
    ) async throws -> ScoredEdit? {
        let original = String(characters[range])
        let before = String(characters[..<range.lowerBound])
        let after = textAfter(characters, from: range.upperBound, upTo: characters.count, limit: textAfterLimit)
        func logprob(_ word: String) async throws -> Double? {
            do {
                return try await score(before, word + after)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                return nil
            }
        }
        guard let written = try await logprob(original) else { return nil }
        var best: (word: String, logprob: Double)?
        for candidate in candidates {
            guard let value = try await logprob(candidate), value > best?.logprob ?? -.infinity else { continue }
            best = (candidate, value)
        }
        guard let best else { return nil }
        return ScoredEdit(edit: TextEdit(range: range, original: original, replacement: best.word), margin: best.logprob - written)
    }
}
