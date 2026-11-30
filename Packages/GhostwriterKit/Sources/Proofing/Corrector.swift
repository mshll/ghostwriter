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
        /// How many edits each source proposed and how many were kept, for diagnostics.
        public var counts = Counts()
    }

    public struct Counts: Sendable, CustomStringConvertible {
        public var proposed = 0, keptProposed = 0
        public var spelled = 0, knownWords = 0, keptSpelled = 0
        public var variants = 0, keptVariants = 0

        public var description: String {
            "writing model \(keptProposed)/\(proposed), spelling \(keptSpelled)/\(spelled) (\(knownWords) known words), variants \(keptVariants)/\(variants)"
        }
    }

    /// The margins, in nats, by which the suggestion model must prefer an edit to the text as written.
    public var proposedMargin: Double
    public var spellingMargin: Double
    public var variantMargin: Double
    /// For an edit the writing model and the spell checker both propose.
    public var agreedMargin: Double
    public var textAfterLimit: Int

    public init(
        proposedMargin: Double = 3, spellingMargin: Double = 3, variantMargin: Double = 1, agreedMargin: Double = 0.5,
        textAfterLimit: Int = EditVerifier.defaultTextAfter
    ) {
        self.proposedMargin = proposedMargin
        self.spellingMargin = spellingMargin
        self.variantMargin = variantMargin
        self.agreedMargin = agreedMargin
        self.textAfterLimit = textAfterLimit
    }

    /// Without `score`, the writing model's edits stand unchecked unless they rewrite much of the text, and the
    /// spell checker proposes nothing. No edit changes a word in `ignoredWords` (lowercased). The spell checker
    /// alone leaves words `isKnownWord` says the person writes often, but its fix still counts as agreement when
    /// the writing model proposes the same one.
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
        var counts = Counts()
        var spelled: [ScoredEdit] = []
        var knownWords: [ScoredEdit] = []
        for scored in try await SpellCheck.proposedEdits(in: text, language: language, textAfterLimit: textAfterLimit, score: score) {
            counts.spelled += 1
            if await isKnownWord(scored.edit.original) {
                counts.knownWords += 1
                knownWords.append(scored)
            } else {
                spelled.append(scored)
            }
        }
        let variants = try await SpellingVariants.proposedEdits(in: text, textAfterLimit: textAfterLimit, score: score)
        let (proposed, proposerError) = try await proposal
        let checked = allowed(proposed)
        let margins = try await EditVerifier(margin: proposedMargin, textAfterLimit: textAfterLimit).verify(checked, in: text, score: score).margins
        let modelled = zip(checked, margins).compactMap { edit, margin in margin.map { ScoredEdit(edit: edit, margin: $0) } }
        let fromModel = Self.kept(modelled, margin: proposedMargin, agreeing: spelled + knownWords, agreedMargin: agreedMargin)
        let fromSpelling = Self.kept(spelled, margin: spellingMargin, agreeing: modelled, agreedMargin: agreedMargin)
        let fromVariants = variants.filter { $0.margin >= variantMargin }.map(\.edit)
        counts.proposed = checked.count
        counts.keptProposed = fromModel.count
        counts.keptSpelled = fromSpelling.count
        counts.variants = variants.count
        counts.keptVariants = fromVariants.count
        return Outcome(
            edits: Self.merge(fromModel, allowed(Self.merge(fromSpelling, fromVariants))), proposerError: proposerError, counts: counts
        )
    }

    /// The edits with at least `margin`, or `agreedMargin` where the other source proposes the same edit.
    static func kept(_ edits: [ScoredEdit], margin: Double, agreeing other: [ScoredEdit], agreedMargin: Double) -> [TextEdit] {
        let agreed = Set(other.filter { $0.margin >= agreedMargin }.map(\.edit))
        return edits.filter { $0.margin >= (agreed.contains($0.edit) ? agreedMargin : margin) }.map(\.edit)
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
