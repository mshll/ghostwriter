import Accelerate
import Foundation

/// A greedy continuation and what it cost.
public struct Rewrite: Sendable, Hashable {
    public var text: String
    public var tokens: Int
    /// Decode calls after the prompt.
    public var decodes: Int
}

extension Session {
    /// Tokens past the draft's length that a rewrite must have room for.
    static let rewriteSlack = 8

    /// The greedy continuation of `prompt` up to the first line break, the end of text or `maxTokens`. The model
    /// is expected to mostly copy `draft`, so each decode also checks up to `lookahead` draft tokens and keeps the
    /// ones the model picks itself. The result is the plain greedy continuation; the draft only saves decodes.
    func rewrite(prompt: String, draft: String, maxTokens: Int, lookahead: Int, abort: AbortSignal) throws -> Rewrite {
        let promptTokens = vocabulary.tokenize(prompt, addSpecial: true)
        let guesses = vocabulary.tokenize(draft, addSpecial: false)
        // The context must hold the draft and a few tokens more; an output cut beyond that is no longer a copy of it.
        let room = context.contextSize - promptTokens.count - 1
        guard !promptTokens.isEmpty, room > 0, room >= min(maxTokens, guesses.count + Self.rewriteSlack) else {
            return Rewrite(text: "", tokens: 0, decodes: 0)
        }
        let maxTokens = min(maxTokens, room)
        var stats = GenerationStats()
        let width = max(0, min(lookahead, context.batchCapacity - 1))
        try prefill(promptTokens, reserve: maxTokens + width + 1, abort: abort, stats: &stats)
        guard let sequence = allocateSequence() else { throw InferenceError.decodeFailed(-1) }
        defer { releaseSequence(sequence) }
        context.copySequence(Self.baseSequence, to: sequence)

        var output: [UInt8] = []
        var tokens: [Int32] = []
        var cursor = 0
        var position = promptTokens.count
        var decodes = 0
        guard let first = promptLogits.baseAddress else { throw InferenceError.decodeFailed(-1) }
        var next = Self.argmax(first, count: vocabulary.count)

        /// Appends `token` unless it ends the text; false when it does.
        func take(_ token: Int32) -> Bool {
            if vocabulary.isEndOfGeneration(token) || vocabulary.isBanned(token) { return false }
            let piece = vocabulary.piece(token)
            if let newline = piece.firstIndex(of: 0x0A) {
                output += piece[..<newline]
                return false
            }
            output += piece
            tokens.append(token)
            return true
        }

        while tokens.count < maxTokens {
            if abort.isCancelled || Task.isCancelled { throw CancellationError() }
            guard take(next) else { break }
            cursor = Self.realign(cursor, after: tokens, in: guesses)
            let guess = Array(guesses[min(cursor, guesses.count)..<min(cursor + width, guesses.count, cursor + maxTokens - tokens.count)])
            let entries = ([next] + guess).enumerated().map { offset, token in
                DecodeEntry(token: token, position: position + offset, sequence: sequence, wantsLogits: true)
            }
            try context.decode(entries)
            decodes += 1
            var picks: [Int32] = []
            for index in entries.indices {
                guard let row = context.logits(at: index) else { throw InferenceError.decodeFailed(-1) }
                picks.append(Self.argmax(row, count: vocabulary.count))
            }
            var accepted = 0
            var ended = false
            while accepted < guess.count, picks[accepted] == guess[accepted] {
                guard take(guess[accepted]) else {
                    ended = true
                    break
                }
                accepted += 1
            }
            if ended { break }
            cursor += accepted
            position += 1 + accepted
            next = picks[accepted]
            if accepted < guess.count, !context.removeTokens(sequence: sequence, from: position) {
                throw InferenceError.decodeFailed(-1)
            }
        }
        return Rewrite(text: String(decoding: output, as: UTF8.self), tokens: tokens.count, decodes: decodes)
    }

    /// Where the draft continues after `tokens`: the next draft token when the last pick matched it, otherwise
    /// just after the nearest place the draft repeats the last two picks (or the last one), searching a little
    /// behind and ahead of `cursor`; `cursor` itself when there is none.
    static func realign(_ cursor: Int, after tokens: [Int32], in draft: [Int32]) -> Int {
        guard let last = tokens.last else { return cursor }
        if cursor < draft.count, draft[cursor] == last { return cursor + 1 }
        let window = max(0, cursor - 4)..<min(draft.count, cursor + 16)
        for length in [2, 1] where tokens.count >= length {
            let tail = Array(tokens.suffix(length))
            let starts = window.lowerBound..<max(window.lowerBound, window.upperBound - length + 1)
            if let start = starts.sorted(by: { abs($0 - cursor) < abs($1 - cursor) }).first(where: { Array(draft[$0..<$0 + length]) == tail }) {
                return start + length
            }
        }
        return cursor
    }

    static func argmax(_ row: UnsafePointer<Float>, count: Int) -> Int32 {
        var maximum: Float = 0
        var index: vDSP_Length = 0
        vDSP_maxvi(row, 1, &maximum, &index, vDSP_Length(count))
        return Int32(index)
    }
}
