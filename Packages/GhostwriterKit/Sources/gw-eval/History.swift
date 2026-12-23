import Foundation
import Inference
import Memory
import Prompting
import Synchronization

struct HistorySession: Decodable {
    var id: String
    var bundle: String
    var domain: String?
    var label: String?
    var lang: String?
    var date: Date
    var text: String
}

/// Examples and word-follower bias from a writing history, built as `CompletionCoordinator` builds them.
/// The query shape, follower limit and defaults copy `ContextRequest.examples` and `CompletionCoordinator.bias(for:)`
/// in the app target, which this package cannot import; keep them in sync.
struct Personalization {
    static let appExampleLimit = 2
    static let appBiasStrength = 1.5
    static let queryCharacters = 600
    static let followerLimit = 8

    var memory: MemoryStore
    var exampleLimit = appExampleLimit
    var biasStrength = appBiasStrength
    var ranking = ExampleRanking()
    var upcoming: Upcoming?

    static func load(_ url: URL) throws -> MemoryStore {
        let memory = try MemoryStore.inMemory()
        for session in try decodeLines(HistorySession.self, from: url) {
            try memory.upsertSession(WritingSession(
                key: session.id, bundleID: session.bundle, domain: session.domain, fieldLabel: session.label,
                text: session.text, language: session.lang, updatedAt: session.date
            ))
        }
        return memory
    }

    /// The test set's own sessions become history once a row from a later session comes up, as in real use.
    func advance(to row: Row) throws {
        guard let upcoming, let date = row.date else { return }
        for session in upcoming.take(before: date) { try memory.upsertSession(session) }
    }

    func examples(for row: Row) throws -> [String] {
        let query = String(row.before.suffix(Self.queryCharacters))
        return try memory.examples(
            query: query, field: MemoryStore.fieldText(before: row.before, after: row.after ?? ""), bundleID: row.bundle ?? "",
            language: LanguageDetector.dominantLanguage(of: query), limit: exampleLimit, excludingKey: nil,
            now: row.date ?? .now, ranking: ranking
        )
    }

    func bias(language: String?) throws -> TokenBias? {
        guard biasStrength > 0 else { return nil }
        let followers = try memory.followers(language: language, limit: Self.followerLimit)
        return followers.isEmpty ? nil : TokenBias(followers: followers, strength: biasStrength)
    }
}

/// Sessions of a test set in the order they were written. Each is as much of its text as its rows hold.
final class Upcoming: Sendable {
    private let sessions: Mutex<[WritingSession]>

    init(_ rows: [Row]) {
        let bySession = Dictionary(grouping: rows) { String($0.id.prefix { $0 != "-" }) }
        sessions = Mutex(bySession.compactMap { key, rows in
            guard let longest = rows.max(by: { $0.before.count < $1.before.count }), let date = longest.date else { return nil }
            return WritingSession(
                key: key, bundleID: longest.bundle ?? "", domain: longest.domain, fieldLabel: longest.label,
                text: longest.before + (longest.truth ?? ""), language: longest.lang, updatedAt: date
            )
        }.sorted { $0.updatedAt < $1.updatedAt })
    }

    func take(before date: Date) -> [WritingSession] {
        sessions.withLock { sessions in
            let taken = Array(sessions.prefix { $0.updatedAt < date })
            sessions.removeFirst(taken.count)
            return taken
        }
    }
}
