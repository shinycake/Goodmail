public import Foundation
import GRDB
public import MailCore

/// The sent messages watched for an answer (`ReplyWatch`). A row is a watch still open, waiting or due; one that
/// ends goes, since only a new message the reader sends starts another.
extension MailDatabase {
    static func createReplyWatches(_ db: Database) throws {
        try db.create(table: "replyWatch") { table in
            table.column("accountID", .text).notNull()
            table.column("threadID", .text).notNull()
            table.column("sentAt", .datetime).notNull()
            // When it falls due while waiting; none once it's due.
            table.column("dueAt", .datetime)
            table.primaryKey(["accountID", "threadID"])
            // A conversation removed from the store takes its watch with it.
            table.foreignKey(["accountID", "threadID"], references: "thread", onDelete: .cascade)
        }
    }

    /// Starts each watch, replacing what its conversation watched before: the reader wrote there again.
    public func startReplyWatches(_ watches: [ReplyWatch]) throws {
        try write { db in
            for watch in watches { try Self.store(watch, in: db) }
        }
    }

    /// Ends the conversations' watches: the reader dismissed them, or wrote again without asking anything.
    public func endReplyWatches(_ threads: [ThreadSummary.ID]) throws {
        try write { db in
            for thread in threads {
                try db.execute(
                    sql: "DELETE FROM replyWatch WHERE accountID = ? AND threadID = ?",
                    arguments: [thread.accountID.rawValue, thread.threadID])
            }
        }
    }

    /// Ends every watch, as when the reader turns reminders off.
    public func endAllReplyWatches() throws {
        try write { db in try db.execute(sql: "DELETE FROM replyWatch") }
    }

    /// The open watches, soonest due first, then those already due.
    public func replyWatches() throws -> [ReplyWatch] {
        try read { db in try Self.openWatches(in: db) }
    }

    /// Brings the open watches of `accounts`, just synced, up to `now` against their conversations as stored: ended
    /// by anyone's newer message, or once the conversation is in Trash or Spam; due once their time comes. Returns
    /// the ones that fell due just now.
    @discardableResult
    public func updateReplyWatches(in accounts: Set<AccountID>, now: Date) throws -> [ReplyWatch] {
        try write { db in
            let watches = try Self.openWatches(in: db).filter { accounts.contains($0.thread.accountID) }
            let latest = Dictionary(
                uniqueKeysWithValues: try Self.fetchThreads(
                    db, sql: Self.watchedThreads.sortedListing, arguments: Self.watchedThreads.arguments
                ).map { ($0.id, $0) })
            var fellDue: [ReplyWatch] = []
            for watch in watches {
                switch watch.updated(latest: latest[watch.thread], now: now) {
                case .unchanged:
                    continue
                case .fellDue(let due):
                    try Self.store(due, in: db)
                    fellDue.append(due)
                case .ended:
                    try db.execute(
                        sql: "DELETE FROM replyWatch WHERE accountID = ? AND threadID = ?",
                        arguments: [watch.thread.accountID.rawValue, watch.thread.threadID])
                }
            }
            return fellDue
        }
    }

    /// When the next waiting watch falls due after `now`, for waking to remind the reader. One already past waits
    /// for its account's next sync, rather than asking for a refresh at once again and again while that fails.
    public func nextReplyDue(after now: Date = .now) throws -> Date? {
        try read { db in
            try Date.fetchOne(db, sql: "SELECT MIN(dueAt) FROM replyWatch WHERE dueAt > ?", arguments: [now])
        }
    }

    /// The account's threads whose latest message is from `since` on, where a message the reader just sent landed.
    public func threads(of account: AccountID, since: Date) throws -> [ThreadSummary] {
        let query = ThreadSelection(
            sql: "FROM thread WHERE thread.accountID = ? AND thread.date >= ?", arguments: [account.rawValue, since],
            order: .thread)
        return try read { db in try Self.fetchThreads(db, query: query) }
    }

    /// The watched conversations still stored and outside Trash and Spam.
    private static let watchedThreads = ThreadSelection(
        sql: """
            FROM thread WHERE (thread.accountID, thread.id) IN (SELECT accountID, threadID FROM replyWatch)
            AND \(outsideTrashAndSpam)
            """,
        arguments: [SystemLabel.trash, SystemLabel.spam], order: .thread)

    /// A condition on `thread`, with the Trash and Spam labels as its arguments.
    static let outsideTrashAndSpam = """
        NOT EXISTS (
            SELECT 1 FROM threadLabel AS removed
            WHERE removed.accountID = thread.accountID AND removed.threadID = thread.id AND removed.labelID IN (?, ?))
        """

    private static func store(_ watch: ReplyWatch, in db: Database) throws {
        let dueAt: Date? =
            switch watch.state {
            case .waiting(let due): due
            case .due: nil
            }
        try db.execute(
            sql: "INSERT OR REPLACE INTO replyWatch (accountID, threadID, sentAt, dueAt) VALUES (?, ?, ?, ?)",
            arguments: [watch.thread.accountID.rawValue, watch.thread.threadID, watch.sentAt, dueAt])
    }

    private static func openWatches(in db: Database) throws -> [ReplyWatch] {
        try Row.fetchAll(
            db,
            sql: "SELECT accountID, threadID, sentAt, dueAt FROM replyWatch ORDER BY dueAt IS NULL, dueAt, sentAt"
        )
        .map { row in
            let dueAt: Date? = row["dueAt"]
            return ReplyWatch(
                thread: ThreadSummary.ID(accountID: AccountID(rawValue: row["accountID"]), threadID: row["threadID"]),
                sentAt: row["sentAt"], state: dueAt.map { .waiting(due: $0) } ?? .due)
        }
    }
}

extension MailFollowing {
    /// The conversations whose watch fell due with no answer, newest first, that `mailbox`'s accounts hold outside
    /// Trash and Spam: they lead its Inbox, wherever else their messages are. Emits now and after every change.
    public func unansweredThreads(in mailbox: Mailbox) -> AsyncThrowingStream<[ThreadSummary], any Error> {
        let due = ThreadSelection(
            sql: """
                FROM thread WHERE (thread.accountID, thread.id) IN (
                    SELECT accountID, threadID FROM replyWatch WHERE dueAt IS NULL)
                AND \(MailDatabase.outsideTrashAndSpam)
                """,
            arguments: [SystemLabel.trash, SystemLabel.spam], order: .thread)
        let selection =
            if let account = mailbox.accountID {
                // The plus keeps SQLite from walking the account's threads in date order to find a few watched ones.
                due.filtered("+thread.accountID = ?", [account.rawValue])
            } else {
                due.filtered("thread.accountID IN (SELECT id FROM account WHERE inFocus)")
            }
        return followed.observe { db in
            try MailDatabase.fetchThreads(db, sql: selection.sortedListing, arguments: selection.arguments)
        }
    }
}
