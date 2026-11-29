import GRDB

/// A label's mailbox counts its unread threads from its own rows. Whether a thread is unread lives on `thread`, so
/// each label row keeps a copy of it, as it keeps the thread's date (v39): then one index holds the unread threads of
/// each label, and a count reads those and no others, however many threads the mailbox holds and however many are
/// unread elsewhere.
extension MailDatabase {
    /// Part of v41: copies each thread's unread flag onto its label rows and indexes the unread ones by label.
    ///
    /// The column is added to the table where it stands, which writes no row, and then only the unread threads' rows
    /// are written. The first v41 rebuilt the table, as v39 did, to have the column without a default; that took
    /// seconds on a long-kept mailbox, and a process that opens the store while another migrates it waits that long
    /// (`migrateToCurrent`). The default is no guard lost: every label row is written in `replaceLabels`, and the
    /// tests hold each one to its thread (`UnreadCopyTests`).
    static func copyUnreadOntoLabels(_ db: Database) throws {
        try db.execute(
            sql: """
                ALTER TABLE threadLabel ADD COLUMN isUnread BOOLEAN NOT NULL DEFAULT 0;
                UPDATE threadLabel SET isUnread = 1
                WHERE (accountID, threadID) IN (SELECT accountID, id FROM thread WHERE isUnread)
                """)
        // A label's unread threads, in every account or in one. The label comes first because every count names
        // one, and the account second because only some do. The thread's ID follows so each is found in `thread`
        // without reading the label row, and the flag itself ends it, though it is always true here: SQLite reads
        // the row for any column an index doesn't hold, even one the index's own condition settles.
        try db.execute(
            sql: "CREATE INDEX threadLabel_unread ON threadLabel(labelID, accountID, threadID, isUnread) WHERE isUnread"
        )
        // Any write that marks a thread without rewriting its labels. A trigger of its own beside the date's (v39),
        // so that marking a thread read, the commonest write there is, leaves the indexes on the date alone.
        try db.execute(
            sql: """
                CREATE TRIGGER threadLabel_followsThreadUnread AFTER UPDATE OF isUnread ON thread
                WHEN NEW.isUnread IS NOT OLD.isUnread
                BEGIN
                    UPDATE threadLabel SET isUnread = NEW.isUnread
                    WHERE accountID = NEW.accountID AND threadID = NEW.id;
                END
                """)
    }
}
