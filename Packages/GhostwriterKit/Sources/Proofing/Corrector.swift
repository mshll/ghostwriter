/// Finds the corrections for a text: edits proposed by a writing model, the spell checker and common spelling
/// variants, each kept only when the suggestion model reads the edited text as clearly more likely than the text
/// as written.
@MainActor
public struct Corrector {
    /// The whole text corrected.
    public typealias Propose = @Sendable (String) async throws -> String

    public struct Outcome: Sendable {
        public var edits: [TextEdit]
        /// Why the writing model proposed nothing, when it failed.
        public var proposerError: (any Error)?
    }

    public var proposedMargin: Double
    public var spellingMargin: Double

    public init(proposedMargin: Double, spellingMargin: Double) {
        self.proposedMargin = proposedMargin
        self.spellingMargin = spellingMargin
    }

    /// Without `score`, the writing model's edits stand unchecked unless they rewrite much of the text, and the
    /// spell checker proposes nothing. No edit changes a word in `ignoredWords` (lowercased), and the spell
    /// checker leaves alone words `isKnownWord` says the person writes often.
    public func corrections(
        in text: String, language: String?, propose: Propose?, score: EditVerifier.Score?,
        ignoredWords: Set<String> = [], isKnownWord: (String) async -> Bool = { _ in false }
    ) async throws -> Outcome {
        async let proposal = Self.proposal(for: text, propose: propose, unchecked: score == nil)
        func allowed(_ edits: [TextEdit]) -> [TextEdit] {
            edits.filter { edit in !Self.words(in: edit.original).contains { ignoredWords.contains($0) } }
        }
        guard let score else {
            let (edits, error) = try await proposal
            return Outcome(edits: allowed(edits), proposerError: error)
        }
        var misspelled: [TextEdit] = []
        for edit in try await SpellCheck.proposedEdits(in: text, language: language, score: score) where !(await isKnownWord(edit.original)) {
            misspelled.append(edit)
        }
        let variants = try await SpellingVariants.proposedEdits(in: text, score: score)
        let fromSpelling = try await EditVerifier(margin: spellingMargin)
            .verify(allowed(Self.merge(misspelled, variants)), in: text, score: score).accepted
        let (proposed, proposerError) = try await proposal
        let fromModel = try await EditVerifier(margin: proposedMargin).verify(allowed(proposed), in: text, score: score).accepted
        return Outcome(edits: Self.merge(fromModel, fromSpelling), proposerError: proposerError)
    }

    /// Unchecked edits stand only if they do not rewrite much of the text.
    private static func proposal(
        for text: String, propose: Propose?, unchecked: Bool
    ) async throws -> (edits: [TextEdit], error: (any Error)?) {
        guard let propose else { return ([], nil) }
        do {
            let proofread = Proofread(original: text, modelOutput: try await propose(text))
            guard !unchecked || !proofread.rewritesTooMuch else { return ([], nil) }
            return (TextEdit.edits(from: text, to: proofread.corrected), nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return ([], error)
        }
    }

    static func words(in text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "\u{2019}" }).map { $0.lowercased() }
    }

    /// In order; where edits overlap, the first list wins.
    static func merge(_ first: [TextEdit], _ second: [TextEdit]) -> [TextEdit] {
        let extra = second.filter { edit in
            !first.contains { $0.range.overlaps(edit.range) || $0.range.lowerBound == edit.range.lowerBound }
        }
        return (first + extra).sorted { $0.range.lowerBound < $1.range.lowerBound }
    }
}
