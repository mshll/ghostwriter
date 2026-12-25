import Foundation
import GRDB
import GWCore
import Testing
@testable import CotypistImport
@testable import Memory

private let longText = "Thanks for sending the draft over. I read it twice and the structure works; the second section needs tighter wording."

private func plainDatabase(_ setUp: (Database) throws -> Void) throws -> Data {
    let url = URL.temporaryDirectory.appending(path: "cotypist-\(UUID().uuidString).db")
    defer {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            Issue.record("Removing the test database failed: \(error)")
        }
    }
    let queue = try DatabaseQueue(path: url.path(percentEncoded: false))
    try queue.write { db in
        try db.execute(sql: """
            CREATE TABLE user_inputs (
                id TEXT PRIMARY KEY NOT NULL, createdAt DATETIME NOT NULL, updatedAt DATETIME NOT NULL,
                appBundleIdentifier TEXT NOT NULL, appProperties TEXT NOT NULL, textFieldProperties TEXT NOT NULL,
                textUpToCursor TEXT NOT NULL, selectedText TEXT, textAfterCursor TEXT
            );
            CREATE TABLE app_overrides (id TEXT PRIMARY KEY NOT NULL, overrides TEXT NOT NULL, updatedAt DATETIME NOT NULL);
            """)
        try setUp(db)
    }
    try queue.close()
    return try Data(contentsOf: url)
}

private func insertInput(
    _ db: Database, id: String, app: String = "com.apple.mail", appProperties: String = "{}",
    field: String = "{}", before: String, selected: String? = nil, after: String? = nil,
    updatedAt: String = "2026-10-11 15:41:52.734"
) throws {
    try db.execute(
        sql: """
            INSERT INTO user_inputs
                (id, createdAt, updatedAt, appBundleIdentifier, appProperties, textFieldProperties,
                 textUpToCursor, selectedText, textAfterCursor)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
        arguments: [id, updatedAt, updatedAt, app, appProperties, field, before, selected, after]
    )
}

private func insertOverride(_ db: Database, id: String, _ json: String) throws {
    try db.execute(
        sql: "INSERT INTO app_overrides (id, overrides, updatedAt) VALUES (?, ?, '2026-10-11 15:39:44.849')",
        arguments: [id, json]
    )
}

@Suite struct CotypistDatabaseTests {
    @Test func mapsAWritingSession() throws {
        let plain = try plainDatabase { db in
            try insertInput(
                db, id: "A1", app: "com.google.Chrome",
                appProperties: #"{"url":"https://mail.example.com/inbox","name":"Chrome"}"#,
                field: #"{"description":"Message body","placeholderValue":"Write a reply"}"#,
                before: "Thanks for sending the draft over. ", selected: "I read it twice",
                after: " and the structure works; the second section needs tighter wording."
            )
        }
        let sessions = try CotypistDatabase.read(plain: plain).sessions
        let session = try #require(sessions.first)
        #expect(sessions.count == 1)
        #expect(session.key == "cotypist:A1")
        #expect(session.bundleID == "com.google.Chrome")
        #expect(session.domain == "mail.example.com")
        #expect(session.fieldLabel == "Write a reply")
        #expect(session.text == longText)
        #expect(session.updatedAt == Date(timeIntervalSince1970: 1_791_733_312.734))
    }

    @Test func skipsTextTooShortToLearnFrom() throws {
        let plain = try plainDatabase { db in
            try insertInput(db, id: "short", before: "See you soon.")
            try insertInput(db, id: "long", before: longText)
        }
        #expect(try CotypistDatabase.read(plain: plain).sessions.map(\.key) == ["cotypist:long"])
    }

    @Test func skipsRowsItCannotRead() throws {
        let plain = try plainDatabase { db in
            try insertInput(db, id: "bad-date", before: longText, updatedAt: "not a date")
            try insertInput(db, id: "good", before: longText)
        }
        #expect(try CotypistDatabase.read(plain: plain).sessions.map(\.key) == ["cotypist:good"])
    }

    @Test func fallsBackToTheFieldDescriptionForTheLabel() throws {
        let plain = try plainDatabase { db in
            try insertInput(db, id: "A1", field: #"{"description":"Message","placeholderValue":""}"#, before: longText)
        }
        #expect(try CotypistDatabase.read(plain: plain).sessions.first?.fieldLabel == "Message")
    }

    @Test func mapsPerAppSettings() throws {
        let plain = try plainDatabase { db in
            try insertOverride(db, id: "app:com.apple.TextEdit", #"{"trainingDataCollectionDisabled":true,"tabShortcutsDisabled":true}"#)
            try insertOverride(db, id: "app:com.apple.mail", #"{"completionsDisabled":false,"autocorrectDisabled":true,"midLineCompletionsDisabled":true,"customInstructions":"Formal tone."}"#)
        }
        let rules = try CotypistDatabase.read(plain: plain).rules.sorted { $0.bundleID < $1.bundleID }
        #expect(rules == [
            AppRule(bundleID: "com.apple.TextEdit", recordWriting: false, tabAcceptEnabled: false),
            AppRule(
                bundleID: "com.apple.mail", completionsEnabled: true, midLineEnabled: false,
                typoFixesEnabled: false, customInstructions: "Formal tone."
            ),
        ])
    }

    @Test func skipsSiteDefaultAndEmptySettings() throws {
        let plain = try plainDatabase { db in
            try insertOverride(db, id: "default:", #"{"completionsDisabled":true}"#)
            try insertOverride(db, id: "domain:example.com", #"{"completionsDisabled":true}"#)
            try insertOverride(db, id: "app:com.apple.Notes", #"{"smartQuotesDisabled":true,"customInstructions":""}"#)
        }
        #expect(try CotypistDatabase.read(plain: plain).rules.isEmpty)
    }
}

@Suite struct CotypistStoreTests {
    let day: TimeInterval = 24 * 3_600

    func store() throws -> (MemoryStore, DatabaseQueue) {
        let queue = try DatabaseQueue()
        return (try MemoryStore(writer: queue, retention: MemoryStore.Retention(maxSessions: 4)), queue)
    }

    func session(_ key: String, _ text: String = longText, age: TimeInterval) -> WritingSession {
        WritingSession(key: key, bundleID: "com.apple.mail", text: text, updatedAt: .now.addingTimeInterval(-age))
    }

    func stored(_ queue: DatabaseQueue) throws -> [String: String?] {
        try queue.read { db in
            try Dictionary(uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT key, language FROM writing_sessions").map {
                ($0["key"], $0["language"])
            })
        }
    }

    @Test func storesTheNewestTextsWithTheirLanguages() throws {
        let (memory, queue) = try store()
        let german = "Vielen Dank für die schnelle Antwort. Ich habe den Entwurf gelesen und schicke dir morgen meine Anmerkungen dazu."
        let numbers = String(repeating: "2026 4711 0815 ", count: 10)
        let sessions = [
            session("expired", age: 91 * day), session("over", age: 9 * day), session("german", german, age: 4 * day),
            session("english", age: 3 * day), session("numbers", numbers, age: 2 * day), session("newest", age: day),
        ]
        #expect(try Cotypist.store(sessions, in: memory) == 4)
        #expect(try stored(queue) == ["german": "de", "english": "en", "numbers": nil, "newest": "en"])
        #expect(try Cotypist.store(sessions, in: memory) == 0)
    }

    @Test func textsLeftOutByTheCallerTakeNoRoom() throws {
        let plain = try plainDatabase { db in
            for index in 1...9 {
                try insertInput(
                    db, id: "\(index)", app: index > 4 ? "com.apple.Terminal" : "com.apple.mail", before: longText,
                    updatedAt: (Date.now.addingTimeInterval(Double(index - 10) * day)).databaseValue.storage.value as? String ?? ""
                )
            }
        }
        let (memory, queue) = try store()
        let sessions = try CotypistDatabase.read(plain: plain).sessions
        #expect(sessions.count == 9)
        #expect(try Cotypist.store(sessions.filter { $0.bundleID == "com.apple.mail" }, in: memory) == 4)
        #expect(try stored(queue).keys.sorted() == ["cotypist:1", "cotypist:2", "cotypist:3", "cotypist:4"])
    }
}
