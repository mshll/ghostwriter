import Foundation
import GRDB
import Testing
@testable import Memory

@Suite struct FollowersRefresh {
    static let keys = [
        FollowersKey(language: nil, limit: 8), FollowersKey(language: "en", limit: 8), FollowersKey(language: "de", limit: 1),
    ]

    static let words = [
        "send", "to", "Maya", "maya", "the", "The", "don\u{2019}t", "don't", "stra\u{DF}e", "caf\u{E9}", "cafe\u{301}",
        "42", "2nd", "e-mail", "\u{4F60}\u{597D}", "\u{645}\u{631}\u{62D}\u{628}\u{627}", "\u{1F600}",
    ]
    static let separators = [" ", " ", " ", " ", ", ", ". ", "\n", "? ", "\u{2026} ", "; "]

    static func recounted(_ store: MemoryStore, _ key: FollowersKey) throws -> [String: [String: Double]] {
        let texts = try store.writer.read { db in
            try String.fetchAll(
                db, sql: "SELECT text FROM writing_sessions WHERE ? IS NULL OR language = ? ORDER BY updatedAt DESC LIMIT 500",
                arguments: [key.language, key.language]
            )
        }
        var counts: [String: [String: Int]] = [:]
        for text in texts {
            var earlier: String?
            var previous: String?
            var lastEnd = text.startIndex
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { word, range, _, _ in
                defer { lastEnd = range.upperBound }
                guard let word else { return }
                if text[lastEnd..<range.lowerBound].contains(where: { $0.isNewline || Bigrams.breaks.contains($0) }) {
                    earlier = nil
                    previous = nil
                }
                guard let first = word.first, !first.isNumber else {
                    earlier = nil
                    previous = nil
                    return
                }
                let current = word.replacingOccurrences(of: "\u{2019}", with: "'")
                if let previous {
                    counts[previous, default: [:]][current, default: 0] += 1
                    if let earlier { counts[earlier + " " + previous, default: [:]][current, default: 0] += 1 }
                }
                earlier = previous
                previous = current.lowercased()
            }
        }
        return counts.compactMapValues { next in
            let total = Double(next.values.reduce(0, +))
            let kept = next.filter { $0.value >= 2 }
                .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
                .prefix(key.limit)
            return kept.isEmpty ? nil : Dictionary(uniqueKeysWithValues: kept.map { ($0.key, Double($0.value) / total) })
        }
    }

    static func text(using random: inout SeededGenerator) -> String {
        (0..<Int.random(in: 0..<30, using: &random)).reduce(into: "") { text, _ in
            text += words[Int.random(in: 0..<words.count, using: &random)]
            text += separators[Int.random(in: 0..<separators.count, using: &random)]
        }
    }

    @Test(arguments: [1, 2] as [UInt64])
    func tablesMatchAFullRecountAfterEveryChange(seed: UInt64) throws {
        var random = SeededGenerator(state: seed)
        let store = try MemoryStore.inMemory(retention: .init(maxAge: 30 * day, maxSessions: 620, interval: 0))
        var age = 0.0
        func next(_ key: String) -> WritingSession {
            age += 1
            let old = Bool.random(using: &random)
            return session(
                key, Self.text(using: &random), app: "app\(Int.random(in: 0..<4, using: &random))",
                language: ["en", "en", "en", "de", nil][Int.random(in: 0..<5, using: &random)],
                age: old ? 1_000 + age * 1_000 : -age
            )
        }
        try store.importSessions((0..<610).map { next("k\($0)") })
        for step in 0..<20 {
            switch step % 10 {
            case 4: try store.importSessions((0..<8).map { next("import\(step)-\($0)") })
            case 9: try store.eraseWriting(bundleID: "app\(step / 10)")
            default: try store.upsertSession(next("k\(Int.random(in: 0..<620, using: &random))"))
            }
            for key in Self.keys {
                #expect(try store.followers(language: key.language, limit: key.limit) == Self.recounted(store, key))
            }
            let stored = try store.writer.read { try Set(String.fetchAll($0, sql: "SELECT text FROM writing_sessions")) }
            #expect(store.state.withLock { Set($0.sessionWords.keys) }.isSubset(of: stored))
        }
    }

    @Test func aRequestDuringARebuildGetsThePreviousTable() throws {
        let store = try MemoryStore.inMemory()
        try store.upsertSession(session("a", "see you soon. see you soon."))
        let table = try store.followers(language: nil, limit: 3)
        let served = try store.followersBuilding.withLock { _ in try store.followers(language: nil, limit: 3) }
        #expect(served == table)
    }

    @Test func aSaveWithoutARefreshDoesNotWaitForARebuild() throws {
        let store = try MemoryStore.inMemory()
        try store.upsertSession(session("a", "see you soon. see you soon."))
        let table = try store.followers(language: nil, limit: 3)
        try store.followersBuilding.withLock { _ in
            try store.upsertSession(session("b", "call me back. call me back."), refreshesFollowers: false)
        }
        #expect(try store.followers(language: nil, limit: 3) == table)
        store.refreshFollowers()
        #expect(try store.followers(language: nil, limit: 3)["call"] == ["me": 1])
    }

    @Test func aRefreshWithNothingSavedKeepsTheTables() throws {
        let store = try MemoryStore.inMemory()
        try store.upsertSession(session("a", "see you soon. see you soon."))
        let table = try store.followers(language: nil, limit: 3)
        try store.writer.write { try $0.execute(sql: "UPDATE writing_sessions SET text = 'call me back. call me back.'") }
        store.refreshFollowers()
        #expect(try store.followers(language: nil, limit: 3) == table)
    }

    @Test func eraseDropsTheTablesAndABuildThatStartedBeforeIt() throws {
        let store = try MemoryStore.inMemory()
        let key = FollowersKey(language: nil, limit: 3)
        try store.upsertSession(session("a", "see you soon. see you soon."))
        #expect(try store.followers(language: nil, limit: 3).isEmpty == false)
        let build = try store.buildFollowers(for: [key])
        #expect(build.tables[key]?.isEmpty == false)
        try store.eraseWriting(bundleID: "com.apple.mail")
        store.install(build)
        #expect(store.state.withLock { $0.followers.isEmpty && $0.sessionWords.isEmpty })
        #expect(try store.followers(language: nil, limit: 3).isEmpty)
    }

    @Test func aFailedRebuildDropsTheTables() throws {
        let store = try MemoryStore.inMemory()
        try store.upsertSession(session("a", "see you soon. see you soon."))
        #expect(try store.followers(language: nil, limit: 3).isEmpty == false)
        try store.upsertSession(session("b", "call me back. call me back."), refreshesFollowers: false)
        try store.writer.write { try $0.execute(sql: "ALTER TABLE writing_sessions RENAME TO moved") }
        store.refreshFollowers()
        #expect(store.state.withLock { $0.followers.isEmpty && $0.sessionWords.isEmpty })
    }
}

struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
