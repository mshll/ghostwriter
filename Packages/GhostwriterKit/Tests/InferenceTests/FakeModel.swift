import Foundation
@testable import Inference

/// A word-bigram language model over a small vocabulary. Logits depend only on the token sequence, so a
/// search gives the same numbers however its decodes are batched.
struct ToyLanguage {
    static let followers: [String: [(String, Float)]] = [
        "i": [("saw", 5), ("ran", 3)],
        "saw": [("the", 5), ("a", 3)],
        "the": [("quick", 5), ("lazy", 4), ("cat", 2)],
        "a": [("red", 5), ("cat", 3)],
        "quick": [("brown", 6)],
        "brown": [("fox", 6)],
        "fox": [("jumps", 5), ("ran", 3)],
        "jumps": [("over", 6)],
        "over": [("the", 6)],
        "lazy": [("dog", 6)],
        "dog": [(".", 5), ("and", 3)],
        "cat": [("sat", 5), ("ran", 3)],
        "sat": [("on", 6)],
        "on": [("the", 6)],
        "red": [("car", 6)],
        "car": [(".", 4), ("and", 3)],
        "ran": [("away", 6)],
        "away": [(".", 6)],
        "and": [("then", 6)],
        "then": [("the", 4), ("ran", 3)],
        ".": [("</s>", 6)],
        // `space` is the lone space token, which real models also give some weight to after a word.
        "she": [(space, 6), ("said", 4)],
        "said": [("hi", 6)],
        "hi": [(".", 6)],
        "city": [("東京", 6)],
        "is": [("ok", 5), ("extraordinary", 4)],
        "ok": [(".", 6)],
        "extraordinary": [(".", 6)],
        "cafe": [(half, 6), ("ok", 4)],
        "cafe\u{FFFD}": [("ok", 6)],
    ]
    static let space = "<space>"
    /// The first two of the three bytes of a character, as byte tokens give them.
    static let half = "<half>"

    let pieces: [[UInt8]]
    let bos: Int32 = 0
    let eos: Int32 = 1
    private let ids: [String: Int32]
    private let idsByFirstByte: [UInt8: [Int]]

    init() {
        var pieces: [String] = ["<s>", "</s>", ".", "\n"]
        let words = Set(Self.followers.keys.filter { !$0.contains("\u{FFFD}") }).union(Self.followers.values.flatMap { $0.map(\.0) }).subtracting([".", "</s>", Self.space, Self.half]).sorted()
        pieces += words.map { " " + $0 } + words
        let letters = "abcdefghijklmnopqrstuvwxyz".map(String.init)
        pieces += letters.map { " " + $0 } + letters + [" "]
        var seen = Set<String>()
        pieces = pieces.filter { seen.insert($0).inserted }
        pieces.append(Self.half)
        self.pieces = pieces.map { $0 == Self.half ? [0xE6, 0x9D] : Array($0.utf8) }
        ids = Dictionary(uniqueKeysWithValues: pieces.enumerated().map { ($1, Int32($0)) })
        idsByFirstByte = Dictionary(grouping: self.pieces.indices.dropFirst(2)) { [pieces = self.pieces] in pieces[$0][0] }
    }

    func vocabulary() -> LlamaVocabulary {
        LlamaVocabulary(pieces: pieces, endOfGeneration: [eos], bos: bos) { text, addSpecial in
            self.tokenize(text, addSpecial: addSpecial)
        }
    }

    func tokenize(_ text: String, addSpecial: Bool) -> [Int32] {
        let bytes = Array(text.utf8)
        var tokens: [Int32] = addSpecial ? [bos] : []
        var index = 0
        while index < bytes.count {
            var best: (Int32, Int)?
            for id in idsByFirstByte[bytes[index]] ?? [] where pieces[id].count > (best?.1 ?? 0) {
                if bytes[index...].starts(with: pieces[id]) { best = (Int32(id), pieces[id].count) }
            }
            guard let best else { break }
            tokens.append(best.0)
            index += best.1
        }
        return tokens
    }

    func logits(after tokens: [Int32]) -> [Float] {
        var row = [Float](repeating: -8, count: pieces.count)
        row[Int(eos)] = -6
        let text = String(decoding: tokens.filter { $0 != bos }.flatMap { pieces[Int($0)] }, as: UTF8.self)
        let last = text.hasSuffix(".") ? "." : text.split(separator: " ").last.map(String.init) ?? ""
        for (word, logit) in Self.followers[last] ?? [] {
            let piece = [".", "</s>", Self.half].contains(word) ? word : word == Self.space ? " " : " " + word
            if let id = ids[piece] { row[Int(id)] = logit }
        }
        return row
    }
}

final class FakeContext: DecodeContext, @unchecked Sendable {
    let language: ToyLanguage
    let batchCapacity = 512
    let contextSize: Int
    /// Nil unless the test asks for it: following every cell makes long prompts slow in debug builds.
    private var cells: FakeCells?
    private var slidingCells: FakeCells?
    /// Tokens decoded while part of their attention window was gone, which gives wrong logits.
    private(set) var decodesWithGaps = 0
    private(set) var sequences: [Int32: [Int32]] = [:]
    private(set) var decodeCalls = 0
    private(set) var decodedTokens = 0
    private(set) var decodeSizes: [Int] = []
    private var rows: UnsafeMutablePointer<Float>
    private var rowCount = 0
    private var outputRows: [Int: Int] = [:]

    init(language: ToyLanguage, contextSize: Int = 4096, tracksCells: Bool = false) {
        self.language = language
        self.contextSize = contextSize
        if tracksCells {
            cells = FakeCells(count: contextSize, window: .max)
            slidingCells = FakeCells(count: contextSize)
        }
        rows = .allocate(capacity: language.pieces.count * batchCapacity)
    }

    deinit { rows.deallocate() }

    var usedCells: Int? { cells?.used }

    var busySequences: Int { sequences.filter { $0.key != 0 && !$0.value.isEmpty }.count }

    func decode(_ entries: [DecodeEntry]) throws {
        guard cells?.place(entries) != false, slidingCells?.place(entries) != false else { throw InferenceError.decodeFailed(1) }
        decodesWithGaps += slidingCells?.gaps(in: entries) ?? 0
        decodeCalls += 1
        decodedTokens += entries.count
        decodeSizes.append(entries.count)
        rowCount = 0
        outputRows = [:]
        for (index, entry) in entries.enumerated() {
            var tokens = sequences[entry.sequence] ?? []
            precondition(tokens.count == entry.position, "sequence \(entry.sequence) holds \(tokens.count) tokens, decode at \(entry.position)")
            tokens.append(entry.token)
            sequences[entry.sequence] = tokens
            guard entry.wantsLogits else { continue }
            let row = language.logits(after: tokens)
            (rows + rowCount * row.count).update(from: row, count: row.count)
            outputRows[index] = rowCount
            rowCount += 1
        }
    }

    /// Like llama: a batch index, or outputs counted from the end when negative.
    func logits(at index: Int) -> UnsafeMutablePointer<Float>? {
        guard let resolved = index < 0 ? rowCount + index : outputRows[index], resolved >= 0, resolved < rowCount else { return nil }
        return rows + resolved * language.pieces.count
    }

    func removeTokens(sequence: Int32, from position: Int) -> Bool {
        sequences[sequence] = Array((sequences[sequence] ?? []).prefix(position))
        cells?.remove(sequence, from: position)
        slidingCells?.remove(sequence, from: position)
        return true
    }

    func clearSequence(_ sequence: Int32) {
        sequences[sequence] = nil
        cells?.remove(sequence, from: 0)
        slidingCells?.remove(sequence, from: 0)
    }

    func copySequence(_ source: Int32, to destination: Int32) {
        precondition((sequences[destination] ?? []).isEmpty, "copy into busy sequence \(destination)")
        sequences[destination] = sequences[source] ?? []
        cells?.copy(source, to: destination)
        slidingCells?.copy(source, to: destination)
    }

    func maxPosition(sequence: Int32) -> Int {
        (sequences[sequence]?.count ?? 0) - 1
    }

    func clearAll() {
        sequences = [:]
        if cells != nil {
            cells = FakeCells(count: contextSize, window: .max)
            slidingCells = FakeCells(count: contextSize)
        }
    }
}

/// llama's unified cache: copies share cells. In sliding-window layers, a cell that one sequence holds and the window
/// has passed is free to overwrite (find_slot and apply_ubatch in llama-kv-cache.cpp).
struct FakeCells {
    private let window: Int
    private var positions: [Int]
    /// One bit per sequence that holds the cell.
    private var owners: [UInt64]
    private var head = 0
    /// The end of the cells ever used, so that the work does not grow with the context size.
    private var end = 0

    init(count: Int, window: Int = 16) {
        self.window = window
        positions = Array(repeating: 0, count: count)
        owners = Array(repeating: 0, count: count)
    }

    var used: Int { owners[..<end].count { $0 != 0 } }

    mutating func place(_ entries: [DecodeEntry]) -> Bool {
        if head > used + 2 * entries.count { head = 0 }
        var ends = Array(repeating: 0, count: 64)
        for index in 0..<(window == .max ? 0 : end) {
            var rest = owners[index]
            while rest != 0 {
                let owner = rest.trailingZeroBitCount
                ends[owner] = max(ends[owner], positions[index] + 1)
                rest &= rest - 1
            }
        }
        var slots: [Int] = []
        var purged: [Int: Int] = [:]
        for offset in owners.indices {
            if slots.count == entries.count { break }
            let index = (head + offset) % owners.count
            guard owners[index] != 0 else {
                slots.append(index)
                continue
            }
            guard window != .max else { continue }
            let owner = owners[index].trailingZeroBitCount
            guard owners[index].nonzeroBitCount == 1, ends[owner] - positions[index] >= window else { continue }
            slots.append(index)
            purged[owner] = max(purged[owner] ?? 0, positions[index])
        }
        guard slots.count == entries.count, let last = slots.last else { return false }
        for (owner, position) in purged {
            for index in 0..<end where positions[index] <= position { owners[index] &= ~(1 << UInt64(owner)) }
        }
        for (slot, entry) in zip(slots, entries) {
            positions[slot] = entry.position
            owners[slot] = 1 << UInt64(entry.sequence)
        }
        head = last + 1
        end = max(end, (slots.max() ?? 0) + 1)
        return true
    }

    /// How many of `entries` lack a cell of their window.
    func gaps(in entries: [DecodeEntry]) -> Int {
        var held: [Int32: Set<Int>] = [:]
        for entry in entries { held[entry.sequence] = [] }
        let first = (entries.map(\.position).min() ?? 0) - window
        for index in 0..<end where positions[index] > first {
            for sequence in held.keys where owners[index] & (1 << UInt64(sequence)) != 0 {
                held[sequence]?.insert(positions[index])
            }
        }
        return entries.count { entry in
            !(max(0, entry.position - window + 1)...entry.position).allSatisfy { held[entry.sequence]?.contains($0) == true }
        }
    }

    mutating func remove(_ sequence: Int32, from position: Int) {
        let owner: UInt64 = 1 << UInt64(sequence)
        for index in 0..<end where owners[index] & owner != 0 && positions[index] >= position {
            owners[index] &= ~owner
            if owners[index] == 0 { head = min(head, index) }
        }
    }

    mutating func copy(_ source: Int32, to destination: Int32) {
        for index in 0..<end where owners[index] & (1 << UInt64(source)) != 0 { owners[index] |= 1 << UInt64(destination) }
    }
}

struct ToyEngine {
    let engine: CompletionEngine
    let context: FakeContext

    static func make(stepping: CompletionEngine.Stepping = .manual, sequences: Int = CompletionEngine.sequenceCount, tracksCells: Bool = false) async -> ToyEngine {
        let language = ToyLanguage()
        let context = FakeContext(language: language, tracksCells: tracksCells)
        let toy = ToyEngine(engine: CompletionEngine(stepping: stepping), context: context)
        await toy.engine.attach(Session(
            vocabulary: language.vocabulary(), context: context, maxBeams: CompletionEngine.maxBeams,
            sequences: sequences, rowSlots: BeamSearch.parkLimit
        ))
        return toy
    }

    func settle(_ request: CompletionRequest) async -> [SuggestionUpdate] {
        let subscription = engine.suggestions(for: request)
        var updates: [SuggestionUpdate] = []
        while let unit = await engine.runUnit() {
            updates += unit.publications.filter { $0.request == subscription.id }.map(\.update)
        }
        return updates
    }
}

extension CompletionRequest {
    static func toy(_ text: String, after: String = "", beams: Int = 6, reuses: Bool = true) -> CompletionRequest {
        let partial = String(text.reversed().prefix { $0.isLetter }.reversed())
        var tuning = SearchTuning()
        tuning.narrowAfterSteps = nil
        tuning.reusesBeams = reuses
        return CompletionRequest(
            prompt: String(text.dropLast(partial.count)), partialWord: partial, textAfter: after, maxWords: 4, beams: beams, tuning: tuning
        )
    }
}
