import Dispatch
import Foundation
import GRDB
import Testing
@testable import Memory

private let retention = MemoryStore.Retention(maxSessions: 3)

private func insert(_ sessions: [WritingSession], into store: MemoryStore) throws {
    try store.writer.write { db in
        for session in sessions {
            try db.execute(
                sql: """
                    INSERT INTO writing_sessions (key, bundleID, text, bigrams, language, updatedAt, createdAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    session.key, session.bundleID, session.text, Words.indexedBigrams(in: session.text),
                    session.language, session.updatedAt, session.updatedAt,
                ]
            )
        }
    }
}

private func keys(_ store: MemoryStore) throws -> [String] {
    try store.writer.read { try String.fetchAll($0, sql: "SELECT key FROM writing_sessions ORDER BY key") }
}

private let stored = [
    session("kept", "\(topics[0]) marmalade kept word. marmalade kept word."),
    session("password", "\(topics[1]) marmalade password word. marmalade password word.", app: "com.1password.1password", age: day),
    session("second", "\(topics[2]) marmalade second word. marmalade second word.", age: 2 * day),
    session("surplus", "\(topics[3]) marmalade surplus word. marmalade surplus word.", age: 3 * day),
    session("expired", "\(topics[4]) marmalade expired word. marmalade expired word.", age: 100 * day),
]

private func expectOnlyKeptWriting(in store: MemoryStore) throws {
    for query in ["marmalade", ""] {
        let examples = try store.examples(query: query, bundleID: "com.apple.mail", language: nil, limit: 5, excludingKey: nil)
        #expect(Set(examples) == [stored[0].text, stored[2].text])
    }
    #expect(try store.followers(language: nil, limit: 8)["marmalade"] == ["kept": 0.5, "second": 0.5])
    #expect(try store.sessionCount(containing: "marmalade") == 2)
    for word in ["password", "surplus", "expired"] { #expect(try store.sessionCount(containing: word) == 0) }
}

@Suite struct LaunchPurge {
    private func withStore(retention: MemoryStore.Retention = retention, _ body: (MemoryStore) async throws -> Void) async throws {
        let folder = URL.temporaryDirectory.appending(path: "launch-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: folder) } catch { Issue.record(error) }
        }
        let path = folder.appending(path: "store.sqlite").path(percentEncoded: false)
        func open() throws -> MemoryStore {
            let pool = try DatabasePool(path: path, configuration: MemoryStore.configuration(key: nil))
            return try MemoryStore(writer: pool, retention: retention)
        }
        let earlier = try open()
        try insert(stored, into: earlier)
        try earlier.writer.close()
        try await body(open())
    }

    @Test func readsLeaveOutWritingThePurgeHasNotDeletedYet() async throws {
        try await withStore { store in
            #expect(try keys(store).count == stored.count)
            try expectOnlyKeptWriting(in: store)
            await store.purgeInBackground().value
            #expect(try keys(store) == ["kept", "second"])
            try expectOnlyKeptWriting(in: store)
        }
    }

    @Test(arguments: [2, 10, 45, 100])
    func thePurgeDeletesExactlyWhatReadsLeaveOut(cap: Int) throws {
        let writer = try DatabaseQueue(configuration: MemoryStore.configuration(key: nil))
        let store = try MemoryStore(writer: writer, retention: MemoryStore.Retention(maxSessions: cap))
        let sessions = (0..<60).map { index in
            session(
                "k\(index)", topics[index % topics.count], app: index % 7 == 0 ? "com.1password.1password" : "com.apple.mail",
                age: Double(index * 37 % 60) * 2 * day + day / 2
            )
        }
        try insert(sessions, into: store)
        let kept = sessions
            .filter { $0.updatedAt > .now.addingTimeInterval(-90 * day) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(cap)
            .filter { $0.bundleID == "com.apple.mail" }
            .map(\.key).sorted()
        let visible = try store.readWriting { db, hidden in
            try String.fetchAll(db, sql: "SELECT key FROM writing_sessions WHERE id NOT IN (\(hidden)) ORDER BY key")
        }
        #expect(!kept.isEmpty)
        #expect(visible == kept)
        try store.purge(now: .now)
        #expect(try keys(store) == kept)
    }

    @Test(arguments: [true, false]) func aRefreshDuringASavesPurgeDoesNotKeepWhatThePurgeDeletes(imports: Bool) async throws {
        try await withStore(retention: MemoryStore.Retention(interval: 0)) { store in
            await store.purgeInBackground().value
            try insert([stored[4]], into: store)
            #expect(try store.followers(language: nil, limit: 8)["marmalade"]?["expired"] != nil)
            try await store.writer.write { db in
                db.add(function: DatabaseFunction("refresh_now", argumentCount: 0) { _ in
                    store.refreshFollowers()
                    return nil
                })
                try db.execute(sql: """
                    CREATE TEMP TRIGGER refresh AFTER DELETE ON main.writing_sessions WHEN old.key = 'expired'
                    BEGIN SELECT refresh_now(); END
                    """)
            }
            if imports {
                try store.importSessions([session("new", topics[0])])
            } else {
                try store.upsertSession(session("new", topics[0]))
            }
            #expect(try store.followers(language: nil, limit: 8)["marmalade"]?["expired"] == nil)
        }
    }

    @Test func aFailedPurgeKeepsItsWritingHiddenUntilTheNextOne() async throws {
        try await withStore { store in
            try await store.writer.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER stop_midway AFTER DELETE ON writing_sessions WHEN old.key = 'surplus'
                    BEGIN SELECT RAISE(ABORT, 'stopped'); END
                    """)
            }
            await store.purgeInBackground().value
            #expect(try keys(store).count == stored.count)
            try expectOnlyKeptWriting(in: store)
            try await store.writer.write { try $0.execute(sql: "DROP TRIGGER stop_midway") }
            try store.upsertSession(stored[0])
            #expect(try keys(store) == ["kept", "second"])
            try expectOnlyKeptWriting(in: store)
        }
    }

    @Test(.serialized, arguments: [nil, "com.apple.mail"])
    func readsSavesAndErasesWorkDuringThePurge(erased: String?) async throws {
        try await withStore { store in
            let (started, startedPurge) = AsyncStream.makeStream(of: Void.self)
            let resume = DispatchSemaphore(value: 0)
            defer { resume.signal() }
            try await store.writer.write { db in
                db.add(function: DatabaseFunction("hold_purge", argumentCount: 0) { _ in
                    startedPurge.finish()
                    resume.wait()
                    return nil
                })
                try db.execute(sql: """
                    CREATE TEMP TRIGGER hold AFTER DELETE ON main.writing_sessions WHEN old.key = 'expired'
                    BEGIN SELECT hold_purge(); END
                    """)
            }
            let purge = store.purgeInBackground()
            for await _ in started {}
            try expectOnlyKeptWriting(in: store)
            #expect(try store.snippets().isEmpty)

            let save = Task.detached { try store.upsertSession(session("new", topics[0], app: "com.apple.Notes")) }
            let erase = Task.detached { try store.eraseWriting(bundleID: erased) }
            resume.signal()
            await purge.value
            try await save.value
            try await erase.value
            #expect(try Set(keys(store)).isDisjoint(with: stored.map(\.key)))
            if erased != nil { #expect(try keys(store) == ["new"]) }
            try await store.writer.write { db in
                try db.execute(sql: "INSERT INTO writing_sessions_ft(writing_sessions_ft, rank) VALUES('integrity-check', 1)")
            }
        }
    }
}
