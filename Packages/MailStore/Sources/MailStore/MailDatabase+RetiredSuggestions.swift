import GRDB

/// The Inbox's batch suggestions came and went (ADR-058, removed 2026-12-12). Their migrations keep their names, as
/// databases that ran them list them, but a new database makes nothing for them, and the tables they made are dropped.
extension MailDatabase {
    /// Made `threadTriage` and `suggestionDismissal`, which `dropInboxSuggestions` takes away again.
    static func retiredInboxSuggestions(_ db: Database) throws {}

    /// Added sender and subject signals to `threadTriage`.
    static func retiredTriageSignals(_ db: Database) throws {}

    static func dropInboxSuggestions(_ db: Database) throws {
        try db.execute(sql: "DROP TABLE IF EXISTS threadTriage")
        try db.execute(sql: "DROP TABLE IF EXISTS suggestionDismissal")
    }
}
