import GRDB

/// v42: the indexes the counts and the outbox read from, and triggers that do less on every write.
extension MailDatabase {
    static func indexCountsAndNarrowTriggers(_ db: Database) throws {
        // The unread threads alone, by key, for what counts them without going through a label: All Mail, the smart
        // mailboxes and the handled-alerts mark (`ThreadSelection.unread`). A label's mailbox counts from its own
        // rows.
        try db.execute(sql: "CREATE INDEX thread_unread ON thread(accountID, id) WHERE isUnread")
        try copyUnreadOntoLabels(db)

        try narrowSearchTrigger(
            of: "threadSearch", on: "thread", columns: ["subject", "senderName", "senderAddress", "snippet"], in: db)
        try narrowSearchTrigger(of: "messageSearch", on: "message", columns: ["bodyText"], in: db)

        // What an account has yet to send, oldest first, so the next one is the index's first row
        // (`nextPendingIntent`).
        try db.execute(sql: "CREATE INDEX outbox_pending ON outbox(accountID, sequence) WHERE sentAt IS NULL")
    }

    /// Recreates the trigger that keeps a full-text table in step with updates to the table it indexes, so it runs
    /// only when one of the indexed columns changes. GRDB's (`synchronize(withTable:)`) runs on every update, so
    /// marking a thread read, or noting that a body was opened, took its words out of the index and put the same
    /// words back.
    ///
    /// `UPDATE OF` leaves out the statements that set none of the columns; `WHEN` leaves out the rows an upsert
    /// writes back unchanged, since it sets every column. The trigger's name and body are GRDB's, so
    /// `dropFTS5SynchronizationTriggers` still finds it.
    private static func narrowSearchTrigger(
        of search: String, on content: String, columns: [String], in db: Database
    ) throws {
        let trigger = "__\(search)_au".quotedDatabaseIdentifier
        let table = search.quotedDatabaseIdentifier
        let changed = columns.map(\.quotedDatabaseIdentifier)
        let indexed = (["rowid"] + columns).map(\.quotedDatabaseIdentifier)
        let names = indexed.joined(separator: ", ")
        let old = indexed.map { "old.\($0)" }.joined(separator: ", ")
        let new = indexed.map { "new.\($0)" }.joined(separator: ", ")
        try db.execute(
            sql: """
                DROP TRIGGER \(trigger);
                CREATE TRIGGER \(trigger)
                AFTER UPDATE OF \(changed.joined(separator: ", ")) ON \(content.quotedDatabaseIdentifier)
                WHEN \(changed.map { "old.\($0) IS NOT new.\($0)" }.joined(separator: " OR "))
                BEGIN
                    INSERT INTO \(table)(\(table), \(names)) VALUES('delete', \(old));
                    INSERT INTO \(table)(\(names)) VALUES (\(new));
                END
                """)
    }
}
