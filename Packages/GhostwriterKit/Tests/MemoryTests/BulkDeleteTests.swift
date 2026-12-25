import Foundation
import GRDB
import GWCore
import Testing
@testable import Memory

private let rebuildsAlways = MemoryStore.Retention(rebuildShare: 0)
private let rebuildsNever = MemoryStore.Retention(rebuildShare: 1)

private func letters(_ index: Int) -> String {
    String([index / 26, index % 26].map { Character(UnicodeScalar(UInt8(97 + $0))) })
}

private func integrityCheck(_ store: MemoryStore) throws {
    try store.writer.write { db in
        try db.execute(sql: "INSERT INTO writing_sessions_ft(writing_sessions_ft, rank) VALUES('integrity-check', 1)")
    }
}

private func keys(_ store: MemoryStore, matching word: String? = nil) throws -> [String] {
    try store.writer.read { db in
        guard let word else { return try String.fetchAll(db, sql: "SELECT key FROM writing_sessions ORDER BY key") }
        return try String.fetchAll(
            db,
            sql: """
                SELECT s.key FROM writing_sessions_ft f JOIN writing_sessions s ON s.id = f.rowid
                WHERE writing_sessions_ft MATCH ? ORDER BY s.key
                """,
            arguments: [word]
        )
    }
}

private func triggers(_ store: MemoryStore) throws -> [String: String] {
    try store.writer.read { db in
        try Dictionary(uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT name, sql FROM sqlite_schema WHERE type = 'trigger'").map {
            ($0["name"], $0["sql"])
        })
    }
}

private func secureDelete(_ store: MemoryStore) throws -> Int? {
    try store.writer.read { try Int.fetchOne($0, sql: "SELECT v FROM writing_sessions_ft_config WHERE k = 'secure-delete'") }
}

/// A plaintext file, so erased words can be searched for as raw bytes.
private func withFile(_ body: (URL) throws -> Void) throws {
    let folder = URL.temporaryDirectory.appending(path: "bulk-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
        do { try FileManager.default.removeItem(at: folder) } catch { Issue.record(error) }
    }
    try body(folder.appending(path: "store.sqlite"))
}

private func open(_ url: URL, retention: MemoryStore.Retention = MemoryStore.Retention(), now: Date = .now) throws -> MemoryStore {
    let pool = try DatabasePool(path: url.path(percentEncoded: false), configuration: MemoryStore.configuration(key: nil))
    return try MemoryStore(writer: pool, retention: retention, now: now)
}

private func occurrences(of word: String, in url: URL) throws -> Int {
    try ["", "-wal"].reduce(0) { total, suffix in
        let path = url.path(percentEncoded: false) + suffix
        guard FileManager.default.fileExists(atPath: path) else { return total }
        return total + (try Data(contentsOf: URL(filePath: path)).ranges(of: Data(word.utf8)).count)
    }
}

private func checkpoint(_ store: MemoryStore) throws {
    try store.writer.barrierWriteWithoutTransaction { _ = try $0.checkpoint(.truncate) }
}

@Suite struct BulkDelete {
    let marker = "zygomorphicquokka"

    func fill(_ store: MemoryStore, count: Int = 60) throws {
        for index in 0..<count {
            let isOld = index % 2 == 0
            let filler = index % 10 == 0 ? Array(repeating: topics[1], count: 80).joined(separator: " ") : topics[index % topics.count]
            try store.upsertSession(session(
                "k\(letters(index))", "\(filler) \(letters(index))\(isOld ? marker : "keptmarmalade") \(isOld ? "gone" : "stays")",
                app: isOld ? "com.apple.Notes" : "com.apple.mail", age: isOld ? 80 * day : day
            ))
        }
    }

    @Test func purgingWithARebuildLeavesTheSameWritingAsPurgingRowByRow() throws {
        let now = Date.now
        let stores = try [rebuildsAlways, rebuildsNever].map { base in
            var retention = base
            retention.maxSessions = 45
            let store = try MemoryStore.inMemory(retention: retention)
            for index in 0..<60 {
                let app = index % 7 == 0 ? "com.1password.1password" : "com.apple.mail"
                let text = "\(topics[index % topics.count]) \(letters(index))word 東京都\(index)"
                try store.writer.write { db in
                    try db.execute(
                        sql: """
                            INSERT INTO writing_sessions (key, bundleID, text, bigrams, updatedAt, createdAt)
                            VALUES (?, ?, ?, ?, ?, ?)
                            """,
                        arguments: [
                            "k\(letters(index))", app, text, Words.indexedBigrams(in: text),
                            now.addingTimeInterval(-Double(index * 37 % 60) * 2 * day), now,
                        ]
                    )
                }
            }
            try store.purge(now: now)
            try integrityCheck(store)
            return store
        }
        let kept = try keys(stores[0])
        #expect(!kept.isEmpty && kept.count < 45)
        #expect(try keys(stores[1]) == kept)
        for index in 0..<60 {
            let word = "\(letters(index))word"
            #expect(try keys(stores[0], matching: word) == keys(stores[1], matching: word))
        }
        for word in ["ridge", "espresso", "kitten", "train", "tomatoes", "東京"] {
            #expect(try keys(stores[0], matching: word) == keys(stores[1], matching: word))
        }
    }

    @Test func erasingOneAppKeepsTheOtherAppsAndTheirSearchResults() throws {
        try withFile { url in
            let store = try open(url)
            try fill(store)
            let mail = try keys(store, matching: "stays")
            try store.eraseWriting(bundleID: "com.apple.Notes")
            try integrityCheck(store)
            #expect(try keys(store) == mail)
            #expect(try keys(store, matching: "stays") == mail)
            #expect(try keys(store, matching: "gone").isEmpty)
            #expect(try store.writingCount(bundleID: "com.apple.mail") == 30)
        }
    }

    @Test func theIndexFollowsWritingSavedAfterAnErase() throws {
        try withFile { url in
            let store = try open(url)
            let before = try triggers(store)
            try fill(store)
            try store.eraseWriting(bundleID: "com.apple.Notes")
            #expect(before.count == 3)
            #expect(try triggers(store) == before)
            #expect(try secureDelete(store) == 1)

            try store.upsertSession(session("new", "\(topics[0]) \(marker)"))
            #expect(try keys(store, matching: marker) == ["new"])
            try store.upsertSession(session("new", "\(topics[0]) replacement"))
            #expect(try keys(store, matching: marker).isEmpty)
            #expect(try keys(store, matching: "replacement") == ["new"])
            try store.writer.write { try $0.execute(sql: "DELETE FROM writing_sessions WHERE key = 'new'") }
            #expect(try keys(store, matching: "replacement").isEmpty)
            try integrityCheck(store)
            try checkpoint(store)
            #expect(try occurrences(of: marker, in: url) == 0)
        }
    }

    @Test func aFailureMidwayChangesNothing() throws {
        try withFile { url in
            do {
                let store = try open(url, retention: rebuildsAlways)
                try fill(store)
                let rows = try keys(store)
                try store.writer.write { db in
                    try db.execute(sql: """
                        CREATE TRIGGER stop_midway AFTER DELETE ON writing_sessions WHEN old.key = 'kbg'
                        BEGIN SELECT RAISE(ABORT, 'stopped'); END
                        """)
                }
                let before = try triggers(store)
                #expect(throws: DatabaseError.self) { try store.eraseWriting(bundleID: "com.apple.Notes") }
                #expect(throws: DatabaseError.self) { try store.eraseWriting(bundleID: nil) }
                #expect(throws: DatabaseError.self) { try store.purge(now: .now.addingTimeInterval(20 * day)) }
                #expect(before.count == 4)
                #expect(try triggers(store) == before)
                #expect(try keys(store) == rows)
                #expect(try keys(store, matching: "gone").count == 30)
                #expect(try secureDelete(store) == 1)
                try integrityCheck(store)
            }
            let reopened = try open(url)
            try integrityCheck(reopened)
            #expect(try keys(reopened, matching: "gone").count == 30)
            try reopened.writer.write { try $0.execute(sql: "DROP TRIGGER stop_midway") }
            try reopened.eraseWriting(bundleID: "com.apple.Notes")
            #expect(try keys(reopened).count == 30)
        }
    }

    @Test(arguments: [nil, "com.apple.Notes"])
    func erasedWordsAreInNoneOfTheFiles(bundleID: String?) throws {
        try withFile { url in
            let store = try open(url)
            try fill(store)
            #expect(try occurrences(of: marker, in: url) > 0)
            try store.eraseWriting(bundleID: bundleID)
            #expect(try occurrences(of: marker, in: url) == 0)
            #expect(try occurrences(of: "keptmarmalade", in: url) > 0 || bundleID == nil)
        }
    }

    @Test(arguments: [0.0, 1.0], [false, true])
    func expiredWordsAreInNoneOfTheFiles(rebuildShare: Double, reopens: Bool) throws {
        try withFile { url in
            let retention = MemoryStore.Retention(rebuildShare: rebuildShare)
            let later = Date.now.addingTimeInterval(20 * day)
            var store = try open(url, retention: retention)
            try fill(store)
            if reopens {
                try checkpoint(store)
                try store.writer.close()
                store = try open(url, retention: retention, now: later)
            } else {
                try store.purge(now: later)
            }
            #expect(try keys(store).count == 30)
            #expect(try occurrences(of: marker, in: url) == 0)
            #expect(try occurrences(of: "keptmarmalade", in: url) > 0)
            try integrityCheck(store)
        }
    }

    @Test func readsAndSavesDuringErasesStayConsistent() throws {
        try withFile { url in
            let store = try open(url, retention: rebuildsAlways)
            try fill(store)
            DispatchQueue.concurrentPerform(iterations: 90) { index in
                do {
                    switch index % 3 {
                    case 0: try store.upsertSession(session("live\(letters(index))", "\(topics[0]) \(letters(index))live stays"))
                    case 1:
                        let (stays, indexed) = try store.writer.read { db in
                            (
                                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM writing_sessions WHERE bundleID = 'com.apple.mail'"),
                                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM writing_sessions_ft WHERE writing_sessions_ft MATCH 'stays'")
                            )
                        }
                        #expect(stays == indexed)
                    default:
                        if index % 2 == 0 { try store.eraseWriting(bundleID: "com.apple.Notes") } else { try store.purge(now: .now) }
                    }
                } catch {
                    Issue.record(error)
                }
            }
            #expect(try keys(store).count == 60)
            #expect(try keys(store, matching: "stays").count == 60)
            #expect(try keys(store, matching: "gone").isEmpty)
            try integrityCheck(store)
        }
    }
}
