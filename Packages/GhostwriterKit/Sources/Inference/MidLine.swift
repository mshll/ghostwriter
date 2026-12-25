import Foundation

struct SequenceBatch {
    var tokens: [Int32]
    var sequence: Int32
    var entries: [DecodeEntry]
}

extension Session {
    /// The decodes that tell how likely `tokens` are after the prompt.
    func batch(of tokens: [Int32], room: Int) -> SequenceBatch? {
        guard !tokens.isEmpty, tokens.count - 1 <= room, let sequence = allocateSequence() else { return nil }
        context.copySequence(Self.baseSequence, to: sequence)
        let entries = tokens.dropLast().enumerated().map { offset, token in
            DecodeEntry(token: token, position: promptLength + offset, sequence: sequence, wantsLogits: true)
        }
        return SequenceBatch(tokens: tokens, sequence: sequence, entries: entries)
    }

    func collect(_ batch: SequenceBatch, offset: Int) throws -> Double {
        defer { discard(batch) }
        return try logprob(of: batch, offset: offset)
    }

    /// The log probability of the batch's tokens from the one at `start` on, each given all the tokens before it.
    /// `offset` is where the batch's entries start in the last decode.
    func logprob(of batch: SequenceBatch, offset: Int, from start: Int = 0) throws -> Double {
        var row = UnsafePointer(promptLogits.baseAddress)
        var total = 0.0
        for (index, token) in batch.tokens.enumerated() {
            if index > 0 { row = context.logits(at: offset + index - 1).map { UnsafePointer($0) } }
            guard index >= start else { continue }
            guard let row else { throw InferenceError.decodeFailed(-1) }
            let normalizer = LogitMath.logSumExp(UnsafeBufferPointer(start: row, count: vocabulary.count), scratch: scratch)
            total += Double(row[Int(token)] - normalizer)
        }
        return total
    }

    func discard(_ batch: SequenceBatch) {
        releaseSequence(batch.sequence)
    }
}
