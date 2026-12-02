import Foundation
import Inference
import Prompting
import Proofing

/// Selections that start mid-sentence, through the app's corrector with the suggestion model proposing: without
/// the words before the selection (as written, and with the first letter's case kept, the earlier fix), and with
/// them read before the selection by both the proposer and the scorer.
@MainActor
func evaluateSentenceStart(_ rows: [ProofreadRow], options: Options) async throws {
    let engine = try await Harness.load(options).engine
    let lookahead = options.lookahead
    let score: EditVerifier.Score = { before, continuation in
        let scored = try await engine.score(prompt: before, continuation: continuation)
        guard scored.characters > 0 else { throw UnscoredContinuation() }
        return scored.logprob
    }
    enum Variant: String, CaseIterable {
        case none = "no sentence start", keptCase = "first letter's case kept", proposerOnly = "sentence start, proposer only"
        case sentenceStart = "sentence start read"
        case apple = "apple, no sentence start", appleScored = "apple, sentence start scored"
    }
    struct NoProposal: Error {}
    let proposals = try await proposeWithFoundationModels(rows, options: options)
    var corrected: [Variant: [String: String]] = [:]
    let corrector = Corrector(textAfterLimit: options.textAfter)
    for (index, row) in rows.enumerated() {
        guard let text = row.text, let proofreader = ExampleProofreader(language: LanguageDetector.language(ofTextBefore: text)) else { continue }
        let lead = row.before ?? ""
        for variant in [Variant.apple, .appleScored] {
            let output = proposals[row.id]?.output
            let outcome = try await corrector.corrections(
                in: text, language: proofreader.language,
                propose: { _ in
                    guard let output else { throw NoProposal() }
                    return output
                },
                score: score, sentenceStart: variant == .appleScored ? lead : ""
            )
            corrected[variant, default: [:]][row.id] = TextEdit.apply(outcome.edits, to: text)
        }
        for variant in Variant.allCases where variant != .apple && variant != .appleScored {
            let start = variant == .sentenceStart ? lead : ""
            let proposerStart = variant == .sentenceStart || variant == .proposerOnly ? lead : ""
            let outcome = try await corrector.corrections(
                in: text, language: proofreader.language,
                propose: { text in
                    let output = try await proofreader.correct(text, sentenceStart: proposerStart) { prompt, draft, maxTokens in
                        try await engine.rewrite(prompt: prompt, draft: draft, maxTokens: maxTokens, lookahead: lookahead).text
                    }
                    return variant == .keptCase && !lead.isEmpty ? keepingFirstLetterCase(of: text, in: output) : output
                },
                score: score, proposesFirst: true, sentenceStart: start
            )
            corrected[variant, default: [:]][row.id] = TextEdit.apply(outcome.edits, to: text)
        }
        if (index + 1) % 25 == 0 { print("corrected \(index + 1)/\(rows.count) rows") }
    }
    var configs: [ProofreadConfig] = []
    func add(_ name: String, _ correct: (ProofreadRow) -> String?) {
        let results = rows.map { row in
            var result = ProofreadResult(id: row.id, lang: row.lang, kind: row.kind)
            if let text = correct(row) {
                measure(text, original: row.text ?? "", truth: row.truth, into: &result)
            } else {
                result.failure = "no proposal"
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
    for variant in Variant.allCases { add(variant.rawValue) { corrected[variant]?[$0.id] } }
    if options.verbose {
        for row in rows {
            let outputs = Variant.allCases.map { corrected[$0]?[row.id] ?? "-" }
            guard Set(outputs).count > 1 || outputs[0] != row.truth else { continue }
            print("\n\(row.id)\n  truth: \(row.truth)" + zip(Variant.allCases, outputs).map { "\n  \($0.rawValue): \($1)" }.joined())
        }
    }
    try printProofread(configs, options: options, report: nil)
}

/// The earlier fix: the model capitalizes the first word of a text that starts mid-sentence, so a lowercase
/// first letter stays lowercase, except English "I".
private func keepingFirstLetterCase(of original: String, in corrected: String) -> String {
    guard let first = original.first(where: \.isLetter), first.isLowercase,
          let index = corrected.firstIndex(where: \.isLetter), corrected[index].isUppercase,
          corrected[index...].prefix(while: \.isLetter) != "I" else { return corrected }
    return corrected.replacingCharacters(in: index...index, with: corrected[index].lowercased())
}
