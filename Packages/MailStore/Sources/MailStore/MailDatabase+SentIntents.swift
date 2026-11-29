import Foundation
import GRDB

#if canImport(os)
    import os
#endif

/// A sent intent stays in the outbox until a fetch of its thread that began after it was sent clears it
/// (`reapplyPending`). A thread that is gone, as one deleted for good, is never fetched again, so its sent intents
/// would stay for ever.
extension MailDatabase {
    /// How long the sent intent of a thread that is gone is still kept. A fetch that began before the intent was
    /// sent can still bring the thread back as it was, and the intent is what deletes it again; an hour is long past
    /// any such fetch.
    static let goneThreadGrace: TimeInterval = 60 * 60

    /// `forgetSentIntentsOfGoneThreads()` as the database opens, which is often enough for rows this small. It is
    /// housekeeping, and the next open does it as well, so it never fails the open: when it can't run, as while
    /// another process holds the write lock for longer than this one waits, that is logged and the rows stay.
    func forgetSentIntentsOfGoneThreadsIfFree() {
        do {
            try forgetSentIntentsOfGoneThreads()
        } catch {
            // The error names the statement and SQLite's reason, and holds no mail.
            #if canImport(os)
                Logger(subsystem: "com.idanbirman.goodmail", category: "outbox")
                    .error("Sent actions of deleted threads were left for the next open: \(error, privacy: .public)")
            #endif
        }
    }

    /// Forgets the intents sent before `date` whose threads the store no longer holds. Reads first, so an open with
    /// nothing to forget, the usual case, takes no write lock from the other process; and changes no mail, so
    /// nobody is told.
    func forgetSentIntentsOfGoneThreads(sentBefore date: Date = Date(timeIntervalSinceNow: -goneThreadGrace)) throws {
        let ofGoneThreads = """
            FROM outbox WHERE sentAt < ? AND NOT EXISTS (
                SELECT 1 FROM thread WHERE thread.accountID = outbox.accountID AND thread.id = outbox.threadID)
            """
        let any = try read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 \(ofGoneThreads))", arguments: [date]) ?? false
        }
        guard any else { return }
        try writeUnannounced { db in try db.execute(sql: "DELETE \(ofGoneThreads)", arguments: [date]) }
    }
}
