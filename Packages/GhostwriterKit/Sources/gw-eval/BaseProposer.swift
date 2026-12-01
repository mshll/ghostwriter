import Foundation
import Inference
import Prompting
import Proofing
import Synchronization

enum BaseProposerMode: String { case none, quick, full }

/// Proposes corrections with the suggestion model itself, through `ExampleProofreader`.
struct BaseProposer {
    var engine: CompletionEngine
    var lookahead: Int

    struct Output: Codable {
        var output: String
        var milliseconds: Double
        var tokens: Int
        var decodes: Int
    }

    /// Nil for a language without examples.
    func correct(_ text: String, language: String?) async throws -> Output? {
        guard let proofreader = ExampleProofreader(language: language) else { return nil }
        let start = ContinuousClock.now
        let totals = Mutex<(tokens: Int, decodes: Int)>((0, 0))
        let engine = engine
        let lookahead = lookahead
        let output = try await proofreader.correct(text) { prompt, draft, maxTokens in
            let result = try await engine.rewrite(prompt: prompt, draft: draft, maxTokens: maxTokens, lookahead: lookahead)
            totals.withLock { $0 = ($0.tokens + result.tokens, $0.decodes + result.decodes) }
            return result.text
        }
        let counted = totals.withLock { $0 }
        return Output(output: output, milliseconds: milliseconds(since: start), tokens: counted.tokens, decodes: counted.decodes)
    }

    /// Outputs per row id, read from and saved to `cache` when given.
    func propose(_ rows: [ProofreadRow], cache cacheURL: URL?) async throws -> [String: Output] {
        var cache: [String: Output] = [:]
        if let cacheURL, FileManager.default.fileExists(atPath: cacheURL.path) {
            cache = try JSONDecoder().decode([String: Output].self, from: Data(contentsOf: cacheURL))
        }
        var outputs: [String: Output] = [:]
        for (index, row) in rows.enumerated() {
            guard let text = row.text else { continue }
            // As in the app: the detected language, not the row's label.
            let language = LanguageDetector.language(ofTextBefore: text)
            let key = "detected|\(language ?? "-")|\(row.id)|\(text.hashValueStable)"
            if let cached = cache[key] {
                outputs[row.id] = cached
                continue
            }
            guard let output = try await correct(text, language: language) else { continue }
            outputs[row.id] = output
            cache[key] = output
            if (index + 1) % 50 == 0 {
                print("base proposed \(index + 1)/\(rows.count) rows")
                if let cacheURL { try JSONEncoder().encode(cache).write(to: cacheURL) }
            }
        }
        if let cacheURL { try JSONEncoder().encode(cache).write(to: cacheURL) }
        return outputs
    }
}

extension String {
    var hashValueStable: String {
        var hash: UInt64 = 1_469_598_103_934_665_603
        for byte in utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }
}
