/// Finds the corrections for a text: edits proposed by a writing model, the spell checker and common spelling
/// variants, each kept only when the suggestion model reads the edited text as clearly more likely than the text
/// as written, and English contractions missing their apostrophe, always.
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
        public var contractions = 0

        public var description: String {
            "writing model \(keptProposed)/\(proposed), spelling \(keptSpelled)/\(spelled) (\(knownWords) known words), variants \(keptVariants)/\(variants), contractions \(contractions)"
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

    /// Set `proposesFirst` when `propose` runs on the same model as `score`.
    /// Without `score`, the writing model's edits stand unchecked unless they rewrite much of the text, and the
    /// spell checker proposes nothing. No edit changes a word in `ignoredWords` (lowercased). The spell checker
    /// alone leaves words `isKnownWord` says the person writes often, but its fix still counts as agreement when
    /// the writing model proposes the same one. `sentenceStart`, the words of the sentence before a `text` that
    /// starts mid-sentence, is read before `text` when scoring; `propose` gets it on its own. A contraction missing
    /// its apostrophe is fixed with or without `score`, also in a word the person writes often, and wins over a
    /// writing model edit that only writes the same fix or its expansion.
    public func corrections(
        in text: String, language: String?, propose: Propose?, score: EditVerifier.Score?,
        ignoredWords: Set<String> = [], isKnownWord: (String) async -> Bool = { _ in false }, proposesFirst: Bool = false,
        sentenceStart: String = ""
    ) async throws -> Outcome {
        let score = score.map { Self.score($0, after: sentenceStart) }
        // A proposer that runs on the scoring model goes first: interleaved, each would evict the other's prompt.
        let early = proposesFirst ? try await Self.proposal(for: text, propose: propose, unchecked: score == nil) : nil
        async let late = proposesFirst ? ([], nil) : Self.proposal(for: text, propose: propose, unchecked: score == nil)
        func allowed(_ edits: [TextEdit]) -> [TextEdit] {
            edits.filter { edit in !Self.words(in: edit.original).contains { ignoredWords.contains($0) } }
        }
        let contractions = allowed(Contractions.edits(in: text, language: language))
        guard let score else {
            let fromLate = try await late
            let (edits, error) = early ?? fromLate
            var counts = Counts()
            let withContractions = Self.withContractions(allowed(edits), contractions, counts: &counts)
            return Outcome(edits: withContractions, proposerError: error, counts: counts)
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
        let fromLate = try await late
        let (proposed, proposerError) = early ?? fromLate
        let checked = allowed(proposed).filter(Self.isSmall)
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
        let withContractions = Self.withContractions(fromModel, contractions, counts: &counts)
        return Outcome(
            edits: Self.merge(withContractions, allowed(Self.merge(fromSpelling, fromVariants))), proposerError: proposerError, counts: counts
        )
    }

    /// The writing model's edits, less those that only reword a contraction, then the contraction fixes.
    static func withContractions(_ proposed: [TextEdit], _ contractions: [TextEdit], counts: inout Counts) -> [TextEdit] {
        let kept = proposed.filter { edit in !contractions.contains { onlyRewords(edit, $0) } }
        let merged = merge(kept, contractions)
        counts.contractions = merged.count - kept.count
        return merged
    }

    /// Whether `edit` writes only what the contraction fix `word` would, or its expansion, around unchanged punctuation.
    static func onlyRewords(_ edit: TextEdit, _ word: TextEdit) -> Bool {
        guard edit.range.lowerBound <= word.range.lowerBound, edit.range.upperBound >= word.range.upperBound else { return false }
        let original = Array(edit.original)
        let start = word.range.lowerBound - edit.range.lowerBound
        let prefix = String(original[..<start])
        let suffix = String(original[(start + word.range.count)...])
        guard (prefix + suffix).allSatisfy({ !$0.isLetter && !$0.isNumber }), edit.replacement.hasPrefix(prefix),
              edit.replacement.hasSuffix(suffix), edit.replacement.count >= prefix.count + suffix.count else { return false }
        return Contractions.isSameFix(String(edit.replacement.dropFirst(prefix.count).dropLast(suffix.count)), for: word)
    }

    /// `score` with `sentenceStart` read before the text.
    static func score(_ score: @escaping EditVerifier.Score, after sentenceStart: String) -> EditVerifier.Score {
        guard !sentenceStart.isEmpty else { return score }
        return { before, continuations in try await score(sentenceStart + before, continuations) }
    }

    /// The edits with at least `margin`, or `agreedMargin` where the other source proposes the same edit.
    static func kept(_ edits: [ScoredEdit], margin: Double, agreeing other: [ScoredEdit], agreedMargin: Double) -> [TextEdit] {
        let agreed = Set(other.filter { $0.margin >= agreedMargin }.map(\.edit))
        return edits.filter { $0.margin >= (agreed.contains($0.edit) ? agreedMargin : margin) }.map(\.edit)
    }

    /// The verifier favours deleting or replacing long stretches, which shortens the scored text, so a proposed
    /// edit may change at most `maxEditWords` words on each side.
    static let maxEditWords = 3

    static func isSmall(_ edit: TextEdit) -> Bool {
        words(in: edit.original).count <= maxEditWords && words(in: edit.replacement).count <= maxEditWords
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
