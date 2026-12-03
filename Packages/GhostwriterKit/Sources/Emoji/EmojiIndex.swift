import Foundation
import GWCore
import os

public struct EmojiMatch: Sendable, Hashable {
    public let emoji: String
    public let shortcode: String
}

public final class EmojiIndex: Sendable {
    private static let log = Logger.gw("Emoji")

    public static let shared = EmojiIndex(
        tsv: bundledTSV(),
        maxVersion: supportedVersion(on: ProcessInfo.processInfo.operatingSystemVersion)
    )

    private let entries: [Entry]
    private let shortcodes: TokenTable
    private let phrases: TokenTable
    private let words: TokenTable
    private let fuzzy: [(text: [Unicode.Scalar], postings: [Posting])]
    private let longestToken: Int

    public init(tsv: String, maxVersion: Double) {
        var entries: [Entry] = []
        var shortcodes: [[UInt8]: [Posting]] = [:]
        var phrases: [[UInt8]: [Posting]] = [:]
        var words: [[UInt8]: [Posting]] = [:]
        var fuzzy: [[UInt8]: [Posting]] = [:]
        for line in tsv.utf8.split(separator: Byte.newline) {
            let columns = line.split(separator: Byte.tab, omittingEmptySubsequences: false)
            guard columns.count == 5, let version = Double(String(decoding: columns[1], as: UTF8.self)), version <= maxVersion else {
                continue
            }
            let codes = columns[3].split(separator: Byte.space).map(Array.init)
            guard !codes.isEmpty else { continue }
            let keywords = columns[4].split(separator: Byte.bar).map(Array.init)
            let nameWords = Self.words(ofName: columns[2])
            let id = Int32(entries.count)
            entries.append(Entry(emoji: String(decoding: columns[0], as: UTF8.self), shortcodes: codes.map { String(decoding: $0, as: UTF8.self) }))
            for (slot, code) in codes.enumerated() {
                shortcodes[code, default: []].append(Posting(entry: id, field: 0, slot: Int16(slot)))
                fuzzy[code, default: []].append(Posting(entry: id, field: 0, slot: Int16(slot)))
            }
            for keyword in keywords {
                phrases[keyword, default: []].append(Posting(entry: id, field: 1))
                fuzzy[keyword, default: []].append(Posting(entry: id, field: 1))
            }
            if !nameWords.isEmpty {
                phrases[Array(nameWords.joined(separator: [Byte.underscore])), default: []].append(Posting(entry: id, field: 1))
            }
            for word in nameWords {
                fuzzy[word, default: []].append(Posting(entry: id, field: 2))
            }
            for word in nameWords + (keywords + codes).flatMap({ $0.split(separator: Byte.underscore).map(Array.init) }) {
                words[word, default: []].append(Posting(entry: id, field: 2))
            }
        }
        self.entries = entries
        self.shortcodes = TokenTable(shortcodes)
        self.phrases = TokenTable(phrases)
        self.words = TokenTable(words)
        self.fuzzy = fuzzy.map { (Array(String(decoding: $0.key, as: UTF8.self).unicodeScalars), $0.value) }
        longestToken = self.fuzzy.map(\.text.count).max() ?? 0
    }

    static func bundledTSV(searching directories: [URL?] = [Bundle.main.resourceURL, Bundle(for: EmojiIndex.self).resourceURL]) -> String {
        let bundles = directories.lazy.compactMap { $0.flatMap { Bundle(url: $0.appending(path: "GhostwriterKit_Emoji.bundle")) } }
        guard let url = bundles.compactMap({ $0.url(forResource: "emoji", withExtension: "tsv") }).first else {
            log.error("Emoji data not found")
            return ""
        }
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            log.error("Emoji data could not be read: \(error.localizedDescription, privacy: .public)")
            return ""
        }
    }

    public func search(_ query: String, limit: Int, recent: [String] = []) -> [EmojiMatch] {
        let terms = Self.terms(of: query)
        guard limit > 0, !terms.isEmpty else { return [] }
        let normalized = terms.joined(separator: "_")
        let bytes = Array(normalized.utf8)
        var best = [Rank?](repeating: nil, count: entries.count)

        shortcodes.forEach(prefixedBy: bytes) { token, postings in
            let exact = token.count == bytes.count
            for posting in postings {
                best[Int(posting.entry)].improve(Rank(tier: exact ? 0 : 1, closeness: exact ? 0 : Self.length(token), slot: posting.slot))
            }
        }
        phrases.forEach(prefixedBy: bytes) { token, postings in
            let exact = token.count == bytes.count
            for posting in postings {
                best[Int(posting.entry)].improve(Rank(tier: exact ? 2 : 3, closeness: exact ? 0 : Self.length(token)))
            }
        }
        var covered = [Int](repeating: 0, count: entries.count)
        for (index, term) in terms.enumerated() {
            words.forEach(prefixedBy: Array(term.utf8)) { _, postings in
                for posting in postings where covered[Int(posting.entry)] == index {
                    covered[Int(posting.entry)] = index + 1
                }
            }
        }
        for entry in entries.indices where best[entry] == nil && covered[entry] == terms.count {
            best[entry] = Rank(tier: 4)
        }

        if best.lazy.filter({ $0 != nil }).count < limit, normalized.count >= 3 {
            addTolerantMatches(to: &best, query: Array(normalized.unicodeScalars))
        }

        let recentRank = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return best.indices
            .compactMap { entry in
                best[entry].map { rank in
                    (key: (rank.tier, recentRank[entries[entry].emoji] ?? .max, rank.closeness, rank.field, entry), rank: rank)
                }
            }
            .sorted { $0.key < $1.key }
            .prefix(limit)
            .map { hit in
                let entry = entries[hit.key.4]
                return EmojiMatch(emoji: entry.emoji, shortcode: entry.shortcode(for: hit.rank, terms: terms))
            }
    }

    private func addTolerantMatches(to best: inout [Rank?], query: [Unicode.Scalar]) {
        let maxDistance = query.count >= 6 ? 2 : 1
        var rows = DistanceRows(length: longestToken + 1)
        for (text, postings) in fuzzy {
            let distance = rows.distance(query, text, limit: maxDistance)
            var substring: Bool?
            for posting in postings {
                let entry = Int(posting.entry)
                guard best[entry].map({ $0.tier == 5 }) ?? true else { continue }
                if let distance {
                    let closeness = distance * 2 + (query.starts(with: text) ? 0 : 1)
                    best[entry].improve(Rank(tier: 5, closeness: closeness, field: Int(posting.field), slot: posting.slot))
                } else if posting.field < 2 {
                    if substring == nil { substring = Self.contains(text, query) }
                    if substring == true {
                        best[entry].improve(Rank(tier: 5, closeness: (maxDistance + 1) * 2, field: Int(posting.field), slot: posting.slot))
                    }
                }
            }
        }
    }

    public static func pendingQuery(in textBefore: String) -> String? {
        guard let colon = textBefore.lastIndex(of: ":") else { return nil }
        let query = textBefore[textBefore.index(after: colon)...]
        let precededByBoundary = colon == textBefore.startIndex || textBefore[textBefore.index(before: colon)].isWhitespace
        guard precededByBoundary, query.count >= 2, let first = query.first, first.isLetter || first == "+" || query == "-1",
              query.allSatisfy(isQueryCharacter) else { return nil }
        return String(query)
    }

    public static func isQueryCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "+" || character == "-"
    }

    /// macOS 26.4 added Emoji 17.0.
    public static func supportedVersion(on os: OperatingSystemVersion) -> Double {
        (os.majorVersion, os.minorVersion) >= (26, 4) ? 17 : 16
    }

    static func terms(of query: String) -> [Substring] {
        let folded = query.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        var terms = folded.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == " " })
        if folded.first == "-", folded.dropFirst().first?.isNumber == true {
            terms[0] = folded[..<terms[0].endIndex]
        }
        return terms
    }

    private static func words(ofName name: Substring.UTF8View) -> [[UInt8]] {
        guard name.allSatisfy({ $0 < 0x80 }) else {
            return String(decoding: name, as: UTF8.self).lowercased()
                .folding(options: .diacriticInsensitive, locale: nil)
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map { Array($0.utf8) }
        }
        return name.split(whereSeparator: { !Byte.isAlphanumeric($0) }).map { $0.map(Byte.lowercased) }
    }

    private static func length(_ utf8: [UInt8]) -> Int {
        utf8.reduce(0) { $1 & 0xC0 == 0x80 ? $0 : $0 + 1 }
    }

    private static func contains(_ text: [Unicode.Scalar], _ query: [Unicode.Scalar]) -> Bool {
        guard text.count >= query.count else { return false }
        return (0...(text.count - query.count)).contains { start in
            query.indices.allSatisfy { text[start + $0] == query[$0] }
        }
    }
}

private struct Entry: Sendable {
    let emoji: String
    let shortcodes: [String]

    func shortcode(for rank: Rank, terms: [Substring]) -> String {
        if rank.slot >= 0 { return shortcodes[Int(rank.slot)] }
        if rank.tier == 4, let covering = shortcodes.first(where: { shortcode in
            let parts = shortcode.split(separator: "_")
            return terms.allSatisfy { term in parts.contains { $0.hasPrefix(term) } }
        }) {
            return covering
        }
        return shortcodes[0]
    }
}

private struct Posting: Sendable {
    let entry: Int32
    let field: UInt8
    var slot: Int16 = -1
}

private struct Rank {
    let tier: Int
    var closeness = 0
    var field = 0
    var slot: Int16 = -1
}

extension Rank? {
    fileprivate mutating func improve(_ candidate: Rank) {
        guard let current = self else {
            self = candidate
            return
        }
        if (candidate.tier, candidate.closeness, candidate.field, candidate.slot) < (current.tier, current.closeness, current.field, current.slot) {
            self = candidate
        }
    }
}

private struct TokenTable: Sendable {
    private let tokens: [[UInt8]]
    private let postings: [[Posting]]

    init(_ map: [[UInt8]: [Posting]]) {
        let sorted = map.sorted { $0.key.lexicographicallyPrecedes($1.key) }
        tokens = sorted.map(\.key)
        postings = sorted.map(\.value)
    }

    func forEach(prefixedBy prefix: [UInt8], _ body: ([UInt8], [Posting]) -> Void) {
        var low = 0
        var high = tokens.count
        while low < high {
            let middle = (low + high) / 2
            if tokens[middle].lexicographicallyPrecedes(prefix) { low = middle + 1 } else { high = middle }
        }
        while low < tokens.count, tokens[low].starts(with: prefix) {
            body(tokens[low], postings[low])
            low += 1
        }
    }
}

private struct DistanceRows {
    private var beforePrevious: [Int]
    private var previous: [Int]
    private var current: [Int]

    init(length: Int) {
        beforePrevious = [Int](repeating: 0, count: length)
        previous = beforePrevious
        current = beforePrevious
    }

    mutating func distance(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar], limit: Int) -> Int? {
        guard !a.isEmpty, !b.isEmpty, abs(a.count - b.count) <= limit else { return nil }
        for j in 0...b.count { previous[j] = j }
        for i in 1...a.count {
            current[0] = i
            var rowMinimum = i
            for j in 1...b.count {
                var value = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    value = min(value, beforePrevious[j - 2] + 1)
                }
                current[j] = value
                rowMinimum = min(rowMinimum, value)
            }
            if rowMinimum > limit { return nil }
            swap(&beforePrevious, &previous)
            swap(&previous, &current)
        }
        return previous[b.count] <= limit ? previous[b.count] : nil
    }
}

private enum Byte {
    static let newline = UInt8(ascii: "\n")
    static let tab = UInt8(ascii: "\t")
    static let space = UInt8(ascii: " ")
    static let bar = UInt8(ascii: "|")
    static let underscore = UInt8(ascii: "_")

    static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    static func lowercased(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
    }
}
