public import Foundation
import GRDB
public import MailCore

/// The sent messages watched for an answer (`ReplyWatch`). A row is a watch still open, waiting or due; one that's
/// answered, replaced or dismissed has nothing left to do and goes, since only a new message the reader sends starts another.
extension MailDatabase {
    static func createReplyWatches(_ db: Database) throws {
        try db.create(table: "replyWatch") { table in
            table.column("accountID", .text).notNull().references("account", onDelete: .cascade)
            table.column("threadID", .text).notNull()
            table.column("sentAt", .datetime).notNull()
            // When it falls due while waiting; none once it's due.
            table.column("dueAt", .datetime)
            table.primaryKey(["accountID", "threadID"])
        }
    }

    /// Starts each watch, or ends the thread's open one for `nil`: a newer message the reader sent there replaces
    /// what was watched before it.
    public func setReplyWatches(_ watches: [ThreadSummary.ID: ReplyWatch?]) throws {
        try write { db in
            for (thread, watch) in watches { try Self.store(watch, for: thread, in: db) }
        }
    }

    /// The open watches, soonest due first, then those already due.
    public func replyWatches() throws -> [ReplyWatch] {
        try read { db in try Self.openWatches(in: db) }
    }

    /// Brings the open watches of `accounts`, just synced, up to `now` against their conversations as stored:
    /// answered by someone else's newer message, due once their time comes. A watch whose conversation isn't stored
    /// stays as it is. Returns the ones that fell due just now.
    @discardableResult
    public func updateReplyWatches(in accounts: Set<AccountID>, own: Set<String>, now: Date) throws -> [ReplyWatch] {
        try write { db in
            let watches = try Self.openWatches(in: db).filter { accounts.contains($0.thread.accountID) }
            let latest = Dictionary(
                uniqueKeysWithValues: try Self.fetchThreads(db, query: Self.watchedThreads).map { ($0.id, $0) })
            var fellDue: [ReplyWatch] = []
            for watch in watches {
                guard let summary = latest[watch.thread] else { continue }
                let updated = watch.updated(latest: summary, own: own, now: now)
                guard updated != watch else { continue }
                try Self.store(updated, for: watch.thread, in: db)
                if updated.state == .due { fellDue.append(updated) }
            }
            return fellDue
        }
    }

    /// When the next waiting watch falls due, for waking to remind the reader.
    public func nextReplyDue() throws -> Date? {
        try read { db in try Date.fetchOne(db, sql: "SELECT MIN(dueAt) FROM replyWatch") }
    }

    /// The account's threads whose latest message is from `since` on, where a message the reader just sent landed.
    public func threads(of account: AccountID, since: Date) throws -> [ThreadSummary] {
        let query = ThreadSelection(
            sql: "FROM thread WHERE thread.accountID = ? AND thread.date >= ?", arguments: [account.rawValue, since],
            order: .thread)
        return try read { db in try Self.fetchThreads(db, query: query) }
    }

    private static let watchedThreads = ThreadSelection(
        sql: "FROM thread WHERE (thread.accountID, thread.id) IN (SELECT accountID, threadID FROM replyWatch)",
        arguments: [], order: .thread)

    private static func store(_ watch: ReplyWatch?, for thread: ThreadSummary.ID, in db: Database) throws {
        let key: StatementArguments = [thread.accountID.rawValue, thread.threadID]
        let dueAt: Date?
        switch watch?.state {
        case .waiting(let due)?: dueAt = due
        case .due?: dueAt = nil
        case .answered?, .replaced?, .dismissed?, nil:
            try db.execute(sql: "DELETE FROM replyWatch WHERE accountID = ? AND threadID = ?", arguments: key)
            return
        }
        try db.execute(
            sql: "INSERT OR REPLACE INTO replyWatch (accountID, threadID, sentAt, dueAt) VALUES (?, ?, ?, ?)",
            arguments: key + [watch?.sentAt, dueAt])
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
    /// The conversations whose watch fell due with no answer, newest first, that `mailbox`'s accounts hold: they lead
    /// its Inbox, wherever their messages are. Emits now and after every change.
    public func unansweredThreads(in mailbox: Mailbox) -> AsyncThrowingStream<[ThreadSummary], any Error> {
        let due = ThreadSelection(
            sql: """
                FROM thread WHERE (thread.accountID, thread.id) IN (
                    SELECT accountID, threadID FROM replyWatch WHERE dueAt IS NULL)
                """,
            arguments: [], order: .thread)
        let selection =
            if let account = mailbox.accountID {
                due.filtered("thread.accountID = ?", [account.rawValue])
            } else {
                due.filtered("thread.accountID IN (SELECT id FROM account WHERE inFocus)")
            }
        return followed.observe { db in try MailDatabase.fetchThreads(db, query: selection) }
    }
}
