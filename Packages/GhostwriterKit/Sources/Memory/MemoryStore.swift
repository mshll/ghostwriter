import Foundation
import GRDB
import GWCore
import os
import Synchronization

public final class MemoryStore: Sendable {
    struct Retention: Sendable {
        var maxAge: TimeInterval = 90 * 24 * 3_600
        var maxSessions = 5_000
        var maxEventAge: TimeInterval = 400 * 24 * 3_600
        var interval: TimeInterval = 3_600
        /// A purge of more than this share of the writing rebuilds the full-text index.
        var rebuildShare = 0.005
    }

    struct State {
        var lastPurge = Date.distantPast
        var followersGeneration = 0
        var followers: [FollowersKey: [String: [String: Double]]] = [:]
        var sessionWords: [String: [String?]] = [:]
        var savedSinceRefresh = false
        /// The app of each erase, nil for all apps.
        var erasures: [String?] = []

        mutating func forgetFollowers() {
            followersGeneration += 1
            followers = [:]
            sessionWords = [:]
        }

        func wasErased(_ bundleID: String, since count: Int) -> Bool {
            erasures.dropFirst(count).contains { $0 == nil || $0 == bundleID }
        }
    }

    static let log = Logger.gw("memory")

    let writer: any DatabaseWriter
    let retention: Retention
    let calendar: Calendar
    let state = Mutex(State())
    /// Held while tables are built, so each is built once. Taken before `state` and the database.
    let followersBuilding = Mutex(())

    /// Opens the database at `url`, encrypted with a key from `keys`.
    public convenience init(url: URL, keys: any DatabaseKeyStore) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try self.init(writer: DatabaseFile.open(url, keys: keys))
    }

    init(
        writer: any DatabaseWriter, retention: Retention = Retention(), calendar: Calendar = .autoupdatingCurrent
    ) throws {
        self.writer = writer
        self.retention = retention
        self.calendar = calendar
        try Schema.migrator.migrate(writer)
    }

    public static func inMemory() throws -> MemoryStore {
        try inMemory(retention: Retention())
    }

    static func inMemory(retention: Retention, calendar: Calendar = .autoupdatingCurrent) throws -> MemoryStore {
        let store = try MemoryStore(writer: DatabaseQueue(configuration: configuration(key: nil)), retention: retention, calendar: calendar)
        try store.purge(now: .now)
        return store
    }

    /// Deleted rows are overwritten with zeros, so erased writing does not linger in free pages.
    static func configuration(key: Data?) -> Configuration {
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            if let key { try db.usePassphrase(DatabaseFile.passphrase(key)) }
            try db.execute(sql: "PRAGMA secure_delete = ON")
        }
        return configuration
    }

    /// How many erases ran. Writing captured while it was `count` is dropped by an erase after that.
    public var erasureCount: Int { state.withLock { $0.erasures.count } }

    public func wasErased(_ bundleID: String, since count: Int) -> Bool {
        state.withLock { $0.wasErased(bundleID, since: count) }
    }

    /// Skips `session` when its app's writing was erased after `erasureCount` was `count`. With `refreshesFollowers`
    /// off, the caller calls `refreshFollowers` after it, so the next save does not wait for that.
    public func upsertSession(
        _ session: WritingSession, unlessErasedSince count: Int? = nil, refreshesFollowers: Bool = true
    ) throws {
        let saved = try writer.write { db in
            if let count, state.withLock({ $0.wasErased(session.bundleID, since: count) }) { return false }
            try db.execute(
                sql: """
                    INSERT INTO writing_sessions
                        (key, bundleID, domain, fieldLabel, text, bigrams, language, updatedAt, createdAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(key) DO UPDATE SET
                        bundleID = excluded.bundleID, domain = excluded.domain, fieldLabel = excluded.fieldLabel,
                        text = excluded.text, bigrams = excluded.bigrams, language = excluded.language,
                        updatedAt = excluded.updatedAt
                    """,
                arguments: [
                    session.key, session.bundleID, session.domain, session.fieldLabel, session.text,
                    Words.indexedBigrams(in: session.text), session.language, session.updatedAt, session.updatedAt,
                ]
            )
            return true
        }
        guard saved else {
            Self.log.info("Skipped saving writing that was erased")
            return
        }
        // WARNING: Mark the save after the purge. A refresh in between would take the mark and keep what the purge deletes.
        defer {
            state.withLock { $0.savedSinceRefresh = true }
            if refreshesFollowers { refreshFollowers() }
        }
        let now = Date.now
        let purgeDue = state.withLock { now.timeIntervalSince($0.lastPurge) >= retention.interval }
        if purgeDue { try purge(now: now) }
    }

    /// The sessions retention leaves room for, newest first. `importSessions` adds only these.
    public func importable(_ sessions: [WritingSession]) -> [WritingSession] {
        importable(sessions, now: .now)
    }

    private func importable(_ sessions: [WritingSession], now: Date) -> [WritingSession] {
        let cutoff = now.addingTimeInterval(-retention.maxAge)
        return Array(
            sessions
                .filter { $0.updatedAt >= cutoff }
                .sorted { $0.updatedAt > $1.updatedAt }
                .prefix(retention.maxSessions)
        )
    }

    /// Adds sessions whose keys are new and leaves existing ones untouched. Skips those of an app whose writing was
    /// erased after `erasureCount` was `count`. Returns how many are still stored after retention runs.
    @discardableResult
    public func importSessions(_ sessions: [WritingSession], unlessErasedSince count: Int? = nil) throws -> Int {
        let now = Date.now
        let recent = importable(sessions, now: now)
        let added = try writer.write { db in
            var added: [String] = []
            for session in recent {
                if let count, state.withLock({ $0.wasErased(session.bundleID, since: count) }) { continue }
                try db.execute(
                    sql: """
                        INSERT INTO writing_sessions
                            (key, bundleID, domain, fieldLabel, text, bigrams, language, updatedAt, createdAt)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                        ON CONFLICT(key) DO NOTHING
                        """,
                    arguments: [
                        session.key, session.bundleID, session.domain, session.fieldLabel, session.text,
                        Words.indexedBigrams(in: session.text), session.language, session.updatedAt, session.updatedAt,
                    ]
                )
                if db.changesCount > 0 { added.append(session.key) }
            }
            return added
        }
        guard !added.isEmpty else { return 0 }
        defer {
            state.withLock { $0.savedSinceRefresh = true }
            refreshFollowers()
        }
        try purge(now: now)
        return try writer.read { db in
            try stride(from: 0, to: added.count, by: 500).reduce(0) { total, start in
                let keys = added[start..<min(start + 500, added.count)]
                let placeholders = Array(repeating: "?", count: keys.count).joined(separator: ", ")
                let kept = try Int.fetchOne(
                    db, sql: "SELECT COUNT(*) FROM writing_sessions WHERE key IN (\(placeholders))",
                    arguments: StatementArguments(Array(keys))
                ) ?? 0
                return total + kept
            }
        }
    }

    /// Deletes the writing and rebuilds the full-text index, then compacts the file and empties the
    /// write-ahead log, so no erased words remain in the database files.
    public func eraseWriting(bundleID: String?) throws {
        let removed = try writer.write { db in
            let removed = try WritingIndex.rebuild(db) {
                if let bundleID {
                    try db.execute(sql: "DELETE FROM writing_sessions WHERE bundleID = ?", arguments: [bundleID])
                } else {
                    try db.execute(sql: "DELETE FROM writing_sessions")
                }
                return db.changesCount
            }
            state.withLock { $0.erasures.append(bundleID) }
            return removed
        }
        state.withLock { $0.forgetFollowers() }
        try writer.vacuum()
        try emptyLog()
        Self.log.info("Erased \(removed) writing sessions")
    }

    public func writingCount(bundleID: String?) throws -> Int {
        try writer.read { db in
            if let bundleID {
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM writing_sessions WHERE bundleID = ?", arguments: [bundleID]) ?? 0
            } else {
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM writing_sessions") ?? 0
            }
        }
    }

    /// Call it once after opening the store. Until a purge succeeds, reads leave out what it would delete.
    @discardableResult
    public func purgeInBackground() -> Task<Void, Never> {
        Task.detached(priority: .utility) { [self] in
            do {
                try purge(now: .now)
            } catch {
                Self.log.error("Purging writing failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func purge(now: Date) throws {
        let removed = try writer.write { db in
            try db.execute(
                sql: "DELETE FROM acceptance_events WHERE date < ?",
                arguments: [now.addingTimeInterval(-retention.maxEventAge)]
            )
            try db.execute(
                sql: "DELETE FROM suggestion_counts WHERE day < ?",
                arguments: [dayKey(now.addingTimeInterval(-retention.maxEventAge))]
            )
            let expired = try expiredWriting(db, now: now)
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM writing_sessions") ?? 0
            let delete = { try db.execute(sql: "DELETE FROM writing_sessions WHERE id IN (\(Self.list(expired)))") }
            if Double(expired.count) > Double(total) * retention.rebuildShare {
                try WritingIndex.rebuild(db, after: delete)
            } else {
                try delete()
            }
            return expired.count
        }
        state.withLock { $0.lastPurge = now }
        guard removed > 0 else { return }
        Self.log.info("Purged \(removed) writing sessions")
        do {
            try emptyLog()
        } catch {
            Self.log.error("Emptying the write-ahead log after a purge failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func expiredWriting(_ db: Database, now: Date) throws -> Set<Int64> {
        let passwordManagers = PasswordManagers.bundleIDs
        return try Int64.fetchSet(
            db,
            sql: """
                SELECT id FROM writing_sessions WHERE updatedAt < ?
                UNION ALL
                SELECT id FROM (SELECT id FROM writing_sessions ORDER BY updatedAt DESC, id DESC LIMIT -1 OFFSET ?)
                UNION ALL
                SELECT id FROM writing_sessions WHERE bundleID IN (\(databaseQuestionMarks(count: passwordManagers.count)))
                """,
            arguments: [now.addingTimeInterval(-retention.maxAge), retention.maxSessions] + StatementArguments(passwordManagers)
        )
    }

    /// Every read of saved text goes through here and leaves out the ids in `hidden`, an SQL list. It holds what the
    /// first purge has yet to delete.
    func readWriting<T>(_ body: (_ db: Database, _ hidden: String) throws -> T) throws -> T {
        // WARNING: Look before the read starts. The purge may end after it, and the read would still see the old rows.
        let isPurged = state.withLock { $0.lastPurge != .distantPast }
        return try writer.read { db in
            try body(db, isPurged ? "" : Self.list(expiredWriting(db, now: .now)))
        }
    }

    private static func list(_ ids: Set<Int64>) -> String {
        ids.map(String.init).joined(separator: ", ")
    }

    /// Copies the write-ahead log into the database file, which overwrites deleted writing there, and empties the log.
    private func emptyLog() throws {
        try writer.barrierWriteWithoutTransaction { db in
            _ = try db.checkpoint(.truncate)
        }
    }

    public func recordAcceptance(_ event: AcceptanceEvent) throws {
        let day = dayKey(event.date)
        try writer.write { db in
            try db.execute(
                sql: "INSERT INTO acceptance_events (kind, bundleID, words, characters, date, day) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: [event.kind.rawValue, event.bundleID, event.words, event.characters, event.date, day]
            )
        }
    }

    public func recordSuggestion(_ outcome: SuggestionOutcome, bundleID: String, date: Date = .now) throws {
        let column = switch outcome {
        case .shown: "shown"
        case .used: "used"
        }
        try writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO suggestion_counts (day, bundleID, \(column)) VALUES (?, ?, 1)
                    ON CONFLICT (day, bundleID) DO UPDATE SET \(column) = \(column) + 1
                    """,
                arguments: [dayKey(date), bundleID]
            )
        }
    }

    public func appStats(days: Int, now: Date = .now) throws -> [AppStat] {
        guard let first = firstDayKey(days: days, now: now) else { return [] }
        let (accepted, counted) = try writer.read { db in
            (
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT bundleID, SUM(words) AS words, COUNT(*) AS acceptances
                        FROM acceptance_events WHERE day >= ? GROUP BY bundleID
                        """,
                    arguments: [first]
                ),
                try Row.fetchAll(
                    db,
                    sql: "SELECT bundleID, SUM(shown) AS shown, SUM(used) AS used FROM suggestion_counts WHERE day >= ? GROUP BY bundleID",
                    arguments: [first]
                )
            )
        }
        var stats: [String: AppStat] = [:]
        func stat(_ bundleID: String) -> AppStat {
            stats[bundleID] ?? AppStat(bundleID: bundleID, wordsAccepted: 0, acceptances: 0, suggestionsShown: 0, suggestionsUsed: 0)
        }
        for row in accepted {
            var entry = stat(row["bundleID"])
            entry.wordsAccepted = row["words"]
            entry.acceptances = row["acceptances"]
            stats[entry.bundleID] = entry
        }
        for row in counted {
            var entry = stat(row["bundleID"])
            entry.suggestionsShown = row["shown"]
            entry.suggestionsUsed = row["used"]
            stats[entry.bundleID] = entry
        }
        return stats.values.sorted {
            ($1.wordsAccepted, $1.suggestionsShown, $0.bundleID) < ($0.wordsAccepted, $0.suggestionsShown, $1.bundleID)
        }
    }

    public func kindStats(days: Int, now: Date = .now) throws -> [KindStat] {
        guard let first = firstDayKey(days: days, now: now) else { return [] }
        let rows = try writer.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT kind, SUM(words) AS words, COUNT(*) AS acceptances
                    FROM acceptance_events WHERE day >= ? GROUP BY kind
                    """,
                arguments: [first]
            )
        }
        return rows
            .compactMap { row in
                AcceptanceEvent.Kind(rawValue: row["kind"]).map {
                    KindStat(kind: $0, wordsAccepted: row["words"], acceptances: row["acceptances"])
                }
            }
            .sorted { ($1.wordsAccepted, $1.acceptances) < ($0.wordsAccepted, $0.acceptances) }
    }

    private func firstDayKey(days: Int, now: Date) -> String? {
        guard days > 0,
              let first = calendar.date(byAdding: .day, value: -(days - 1), to: calendar.startOfDay(for: now))
        else { return nil }
        return dayKey(first)
    }

    public func dailyStats(days: Int, now: Date = .now) throws -> [DailyStat] {
        guard days > 0 else { return [] }
        let today = calendar.startOfDay(for: now)
        let dates = (0..<days).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        guard let first = dates.first else { return [] }
        let rows = try writer.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT day, SUM(words) AS words, SUM(characters) AS characters, COUNT(*) AS acceptances
                    FROM acceptance_events WHERE day >= ? GROUP BY day
                    """,
                arguments: [dayKey(first)]
            )
        }
        let totals = Dictionary(rows.map { ($0["day"] as String, $0) }) { first, _ in first }
        return dates.map { date in
            let row = totals[dayKey(date)]
            return DailyStat(
                day: date,
                wordsAccepted: row?["words"] ?? 0,
                charactersAccepted: row?["characters"] ?? 0,
                acceptances: row?["acceptances"] ?? 0
            )
        }
    }

    public func wordsAcceptedToday() throws -> Int {
        try wordsAccepted(on: .now)
    }

    func wordsAccepted(on date: Date) throws -> Int {
        let day = dayKey(date)
        return try writer.read { db in
            try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(words), 0) FROM acceptance_events WHERE day = ?", arguments: [day]) ?? 0
        }
    }

    func dayKey(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        func twoDigits(_ value: Int?) -> String {
            let value = value ?? 0
            return value < 10 ? "0\(value)" : "\(value)"
        }
        return "\(parts.year ?? 0)-\(twoDigits(parts.month))-\(twoDigits(parts.day))"
    }

    public func snippets() throws -> [Snippet] {
        let rows = try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT id, triggerText, body, isEnabled FROM snippets ORDER BY triggerText, id")
        }
        return rows.compactMap { row in
            guard let id = UUID(uuidString: row["id"] as String) else {
                Self.log.error("Skipped a snippet with an unreadable id")
                return nil
            }
            return Snippet(id: id, trigger: row["triggerText"], body: row["body"], isEnabled: row["isEnabled"])
        }
    }

    public func save(_ snippet: Snippet) throws {
        try writer.write { db in
            let taken = try Bool.fetchOne(
                db,
                sql: "SELECT EXISTS (SELECT 1 FROM snippets WHERE triggerText = ? AND id <> ?)",
                arguments: [snippet.trigger, snippet.id.uuidString]
            ) ?? false
            if taken { throw MemoryError.duplicateSnippetTrigger(snippet.trigger) }
            try db.execute(
                sql: """
                    INSERT INTO snippets (id, triggerText, body, isEnabled) VALUES (?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        triggerText = excluded.triggerText, body = excluded.body, isEnabled = excluded.isEnabled
                    """,
                arguments: [snippet.id.uuidString, snippet.trigger, snippet.body, snippet.isEnabled]
            )
        }
    }

    public func deleteSnippet(id: UUID) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM snippets WHERE id = ?", arguments: [id.uuidString])
        }
    }


    public func appRules() throws -> [AppRule] {
        let rows = try writer.read { db in
            try Row.fetchAll(db, sql: "SELECT bundleID, rule FROM app_rules ORDER BY bundleID")
        }
        let decoder = JSONDecoder()
        return rows.compactMap { row in
            let bundleID: String = row["bundleID"]
            let json: String = row["rule"]
            do {
                return try decoder.decode(AppRule.self, from: Data(json.utf8))
            } catch {
                Self.log.error("Skipped the unreadable rule for \(bundleID, privacy: .public): \(error, privacy: .private)")
                return nil
            }
        }
    }

    public func save(_ rule: AppRule) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(rule), as: UTF8.self)
        try writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO app_rules (bundleID, rule, updatedAt) VALUES (?, ?, ?)
                    ON CONFLICT(bundleID) DO UPDATE SET rule = excluded.rule, updatedAt = excluded.updatedAt
                    """,
                arguments: [rule.bundleID, json, Date.now]
            )
        }
    }

    public func deleteRule(bundleID: String) throws {
        try writer.write { db in
            try db.execute(sql: "DELETE FROM app_rules WHERE bundleID = ?", arguments: [bundleID])
        }
    }
}
