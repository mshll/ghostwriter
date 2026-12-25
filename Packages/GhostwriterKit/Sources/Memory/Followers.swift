import Foundation
import GRDB

struct FollowersKey: Hashable {
    var language: String?
    var limit: Int
}

struct FollowersBuild {
    var generation: Int
    var tables: [FollowersKey: [String: [String: Double]]]
    var words: [String: [String?]]
}

extension MemoryStore {
    static let followerSessionLimit = 500
    static let minimumPairCount = 2

    /// While a save rebuilds the table, returns the one from before that save.
    public func followers(language: String?, limit: Int) throws -> [String: [String: Double]] {
        guard limit > 0 else { return [:] }
        let key = FollowersKey(language: language, limit: limit)
        if let cached = state.withLock({ $0.followers[key] }) { return cached }
        return try followersBuilding.withLock { _ in
            while true {
                if let cached = state.withLock({ $0.followers[key] }) { return cached }
                install(try buildFollowers(for: [key]))
            }
        }
    }

    /// Does nothing when no writing was saved since the last refresh.
    public func refreshFollowers() {
        followersBuilding.withLock { _ in
            let keys = state.withLock { state in
                defer { state.savedSinceRefresh = false }
                return state.savedSinceRefresh ? Array(state.followers.keys) : []
            }
            guard !keys.isEmpty else { return }
            do {
                install(try buildFollowers(for: keys))
            } catch {
                state.withLock { $0.forgetFollowers() }
                Self.log.error("Refreshing word preferences failed: \(error, privacy: .private)")
            }
        }
    }

    func buildFollowers(for keys: [FollowersKey]) throws -> FollowersBuild {
        let (generation, known) = state.withLock { ($0.followersGeneration, $0.sessionWords) }
        var build = FollowersBuild(generation: generation, tables: [:], words: [:])
        for key in keys {
            let texts = try readWriting { db, hidden in
                try String.fetchAll(
                    db,
                    sql: """
                        SELECT text FROM writing_sessions
                        WHERE (:language IS NULL OR language = :language) AND id NOT IN (\(hidden))
                        ORDER BY updatedAt DESC LIMIT :limit
                        """,
                    arguments: ["language": key.language, "limit": Self.followerSessionLimit]
                )
            }
            let sessions = texts.map { text in
                let words = build.words[text] ?? known[text] ?? Bigrams.words(in: text)
                build.words[text] = words
                return words
            }
            build.tables[key] = Bigrams.followers(in: sessions, limit: key.limit, minimumCount: Self.minimumPairCount)
        }
        return build
    }

    /// Drops a build that started before writing was erased.
    func install(_ build: FollowersBuild) {
        state.withLock { state in
            guard state.followersGeneration == build.generation else { return }
            state.followers.merge(build.tables) { $1 }
            let coversAllTables = state.followers.count == build.tables.count
            state.sessionWords = coversAllTables ? build.words : state.sessionWords.merging(build.words) { $1 }
        }
    }
}

enum Bigrams {
    static let breaks: Set<Character> = [".", "!", "?", "…", "؟", "。", "！", "？", ";", ":"]

    static func words(in text: String) -> [String?] {
        var words: [String?] = []
        var lastEnd = text.startIndex
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { word, range, _, _ in
            defer { lastEnd = range.upperBound }
            guard let word else { return }
            if text[lastEnd..<range.lowerBound].contains(where: { $0.isNewline || breaks.contains($0) }) {
                words.append(nil)
            }
            guard let first = word.first, !first.isNumber else {
                words.append(nil)
                return
            }
            words.append(word.replacingOccurrences(of: "\u{2019}", with: "'"))
        }
        return words
    }

    static func followers(in sessions: [[String?]], limit: Int, minimumCount: Int) -> [String: [String: Double]] {
        var counts: [String: [String: Int]] = [:]
        for words in sessions {
            var earlier: String?
            var previous: String?
            for word in words {
                guard let word else {
                    earlier = nil
                    previous = nil
                    continue
                }
                if let previous {
                    counts[previous, default: [:]][word, default: 0] += 1
                    if let earlier { counts[earlier + " " + previous, default: [:]][word, default: 0] += 1 }
                }
                earlier = previous
                previous = word.lowercased()
            }
        }
        var table: [String: [String: Double]] = [:]
        for (word, next) in counts {
            let total = Double(next.values.reduce(0, +))
            let kept = next
                .filter { $0.value >= minimumCount }
                .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
                .prefix(limit)
            guard !kept.isEmpty else { continue }
            table[word] = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, Double($0.value) / total) })
        }
        return table
    }
}
