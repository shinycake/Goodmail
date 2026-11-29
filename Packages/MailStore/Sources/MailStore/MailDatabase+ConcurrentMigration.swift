import GRDB

#if canImport(os)
    import os
#endif

extension MailDatabase {
    /// Brings the database to the current schema, when another process may be doing the same.
    ///
    /// The app and its extensions open the store each for itself, so after an update two of them can find it at the
    /// old schema at once. GRDB reads which migrations are applied before it takes the write lock for the first that
    /// isn't. The process that comes second therefore waits for the lock while the first migrates, and then runs the
    /// same migration over a database that already has it: it fails on the first thing it finds made, as "index
    /// thread_unread already exists", or, kept waiting past its five seconds, with `SQLITE_BUSY`. For the app that
    /// was the screen that says the store wouldn't open, for the Notification Service Extension a mail not fetched.
    ///
    /// So a failure is answered, here and nowhere else, by migrating once more. The second attempt reads the applied
    /// migrations afresh: it finds the other process's work done and has nothing to do, or waits its turn again. A
    /// migration that fails by itself fails the second time too, and that error is the one thrown.
    static func migrateToCurrent(_ pool: DatabasePool) throws {
        do {
            try migrator.migrate(pool)
        } catch {
            // The error names the statement and SQLite's reason, and holds no mail.
            #if canImport(os)
                Logger(subsystem: "com.idanbirman.goodmail", category: "storage")
                    .info("Migrating failed and is tried once more: \(error, privacy: .public)")
            #endif
            try migrator.migrate(pool)
        }
    }
}
