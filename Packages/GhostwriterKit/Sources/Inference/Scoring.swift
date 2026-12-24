import Foundation

public struct ContinuationScore: Sendable, Hashable {
    public var logprob: Double
    /// Characters of the scored text: the continuation plus any prompt characters sharing its first token.
    public var characters: Int
    public var tokens: Int

    public var bitsPerCharacter: Double { characters > 0 ? -logprob / log(2) / Double(characters) : 0 }
}

extension Session {
    /// Scored tokens per decode when several texts share one: llama keeps 1 MB of logits for each, and no
    /// suggestion runs during a decode.
    static let scoredTokensPerDecode = 64

    /// How likely each text is after `prompt`, several texts per decode; nil for a text too long to score.
    func scores(prompt: String, continuations: [String], abort: AbortSignal) throws -> [ContinuationScore?] {
        let promptTokens = vocabulary.tokenize(prompt, addSpecial: true)
        let texts = continuations.map { continuation -> (tokens: [Int32], start: Int)? in
            let tokens = vocabulary.tokenize(prompt + continuation, addSpecial: true)
            let start = min(commonPrefixLength(promptTokens, tokens), tokens.count - 1)
            return start >= 1 ? (tokens, start) : nil
        }
        // A text can change the prompt's last tokens, so the cached prompt ends where the first text differs from it.
        guard let root = texts.compactMap({ $0?.start }).min(), let first = texts.compactMap({ $0 }).first else {
            return continuations.map { _ in nil }
        }
        var stats = GenerationStats()
        try prefill(Array(first.tokens.prefix(root)), abort: abort, stats: &stats)

        var result = [ContinuationScore?](repeating: nil, count: texts.count)
        var waiting = texts.indices.filter { texts[$0].map { $0.tokens.count - root <= context.batchCapacity } ?? false }[...]
        while !waiting.isEmpty {
            if abort.isCancelled || Task.isCancelled { throw CancellationError() }
            var group: [(index: Int, offset: Int, batch: SequenceBatch)] = []
            defer { group.forEach { discard($0.batch) } }
            var entries: [DecodeEntry] = []
            while let index = waiting.first, let text = texts[index], let batch = batch(
                of: Array(text.tokens.dropFirst(root)),
                room: group.isEmpty ? context.batchCapacity : Self.scoredTokensPerDecode - entries.count
            ) {
                group.append((index, entries.count, batch))
                entries += batch.entries
                waiting.removeFirst()
            }
            guard !group.isEmpty else { throw InferenceError.decodeFailed(-1) }
            if !entries.isEmpty { try context.decode(entries) }
            for (index, offset, batch) in group {
                guard let start = texts[index]?.start else { continue }
                let scored = batch.tokens.dropFirst(start - root)
                let text = String(decoding: scored.flatMap { vocabulary.piece($0) }, as: UTF8.self)
                result[index] = ContinuationScore(
                    logprob: try logprob(of: batch, offset: offset, from: start - root), characters: text.count, tokens: scored.count
                )
            }
        }
        return result
    }
}
