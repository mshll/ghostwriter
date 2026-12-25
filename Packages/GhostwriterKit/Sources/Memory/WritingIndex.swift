import GRDB

/// The full-text index of `writing_sessions`. Its `secure-delete` option rewrites the index for every word of a deleted
/// row, so above some number of rows it costs less to delete without the index and build it again from what is left.
enum WritingIndex {
    static let table = "writing_sessions_ft"

    /// Runs `change` with the triggers that sync the index removed, then restores them and rebuilds the index.
    /// Call it in a transaction, so a failure leaves the rows, the triggers and the index as they were.
    static func rebuild<T>(_ db: Database, after change: () throws -> T) throws -> T {
        let triggers = try String.fetchAll(
            db, sql: "SELECT sql FROM sqlite_schema WHERE type = 'trigger' AND name IN (?, ?, ?)",
            arguments: ["__\(table)_ai", "__\(table)_ad", "__\(table)_au"]
        )
        try db.dropFTS5SynchronizationTriggers(forTable: table)
        let result = try change()
        for trigger in triggers { try db.execute(sql: trigger) }
        try db.execute(sql: "INSERT INTO \(table)(\(table)) VALUES('rebuild')")
        return result
    }
}
