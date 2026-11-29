public import Foundation
import GRDB
public import MailCore

extension MailDatabase: OutboxStore {
    public func enqueue(_ intents: [OutboxIntent], account: AccountID) throws -> [String: Set<String>] {
        try write { db in
            var before: [String: Set<String>] = [:]
            for intent in intents {
                guard
                    let labels = try Self.apply(
                        intent.action, account: account.rawValue, thread: intent.threadID, in: db)
                else { continue }
                before[intent.threadID] = before[intent.threadID] ?? labels
                guard let queued = try Self.deviceMuting(intent, from: labels, account: account.rawValue, in: db)
                else { continue }
                try Self.queue(queued, account: account.rawValue, in: db)
            }
            return before
        }
    }

    /// Adds the intent to the end of the account's outbox.
    static func queue(_ intent: OutboxIntent, account: String, in db: Database) throws {
        try db.execute(
            sql: "INSERT INTO outbox (id, accountID, threadID, intent, origin) VALUES (?, ?, ?, ?, ?)",
            arguments: [
                intent.id.uuidString, account, intent.threadID,
                String(decoding: try JSONEncoder().encode(intent), as: UTF8.self), intent.origin?.uuidString,
            ]
        )
    }

    /// Every intent not yet sent, oldest first, for whatever looks at the whole queue. Sending takes them one at a
    /// time (`nextPendingIntent`).
    public func pendingIntents(for account: AccountID) throws -> [OutboxIntent] {
        try read { db in
            try Self.intents(account: account.rawValue, unsentOnly: true, threadIDs: nil, in: db)
        }
    }

    public func nextPendingIntent(for account: AccountID) throws -> OutboxIntent? {
        try read { db in
            try Row.fetchOne(db, sql: Self.nextPending, arguments: [account.rawValue]).map(Self.intent)
        }
    }

    /// The first row of the index `outbox_pending` (v42) for the account.
    static let nextPending =
        "SELECT intent, origin FROM outbox WHERE accountID = ? AND sentAt IS NULL ORDER BY sequence LIMIT 1"

    public func markSent(_ id: OutboxIntent.ID, at date: Date) throws {
        try write { db in
            try db.execute(sql: "UPDATE outbox SET sentAt = ? WHERE id = ?", arguments: [date, id.uuidString])
        }
    }

    public func removeIntent(_ id: OutboxIntent.ID) throws {
        try write { db in
            try db.execute(sql: "DELETE FROM outbox WHERE id = ?", arguments: [id.uuidString])
        }
    }

    /// After a fetch rewrote these threads, re-applies the intents it can't show yet: unsent ones, and ones sent
    /// after it began. Intents sent before it began are in what it fetched, so they're done with. Without
    /// `fetchedAt`, every intent is re-applied. Then the threads muted on the device are shown muted again.
    static func reapplyPending(account: String, threadIDs: [String], fetchedAt: Date?, in db: Database) throws {
        guard !threadIDs.isEmpty else { return }
        if let fetchedAt {
            try db.execute(
                sql: """
                    DELETE FROM outbox WHERE accountID = ? AND sentAt <= ?
                    AND threadID IN (\(BoundList.values))
                    """,
                arguments: [account, fetchedAt, try BoundList.argument(threadIDs)])
        }
        for intent in try intents(account: account, unsentOnly: false, threadIDs: threadIDs, in: db) {
            _ = try apply(intent.action, account: account, thread: intent.threadID, in: db)
        }
        try reapplyDeviceMutes(account: account, threadIDs: threadIDs, in: db)
    }

    private static func intents(account: String, unsentOnly: Bool, threadIDs: [String]?, in db: Database) throws
        -> [OutboxIntent]
    {
        var sql = "SELECT intent, origin FROM outbox WHERE accountID = ?"
        var arguments: StatementArguments = [account]
        if unsentOnly { sql += " AND sentAt IS NULL" }
        if let threadIDs {
            sql += " AND threadID IN (\(BoundList.values))"
            arguments += [try BoundList.argument(threadIDs)]
        }
        return try Row.fetchAll(db, sql: sql + " ORDER BY sequence", arguments: arguments).map(intent)
    }

    /// The intent a row of `outbox` holds, from its `intent` and `origin`.
    private static func intent(_ row: Row) throws -> OutboxIntent {
        var intent = try JSONDecoder().decode(OutboxIntent.self, from: Data((row["intent"] as String).utf8))
        intent.origin = (row["origin"] as String?).flatMap(UUID.init(uuidString:))
        return intent
    }

    /// Applies `action` to a stored thread's labels and its cached messages, or deletes the thread and its messages
    /// when the action deletes it. Returns the thread's labels from before, or `nil` when the thread isn't stored.
    static func apply(_ action: ThreadAction, account: String, thread: String, in db: Database) throws
        -> Set<String>?
    {
        // Summaries keep unread as a flag, not a label; actions see it as Gmail's UNREAD label.
        guard
            let isUnread = try Bool.fetchOne(
                db, sql: "SELECT isUnread FROM thread WHERE accountID = ? AND id = ?", arguments: [account, thread])
        else { return nil }
        var before = Set(
            try String.fetchAll(
                db, sql: "SELECT labelID FROM threadLabel WHERE accountID = ? AND threadID = ?",
                arguments: [account, thread]))
        if isUnread { before.insert(SystemLabel.unread) }
        switch action.outcome(for: before) {
        case .deleted:
            try db.execute(sql: "DELETE FROM thread WHERE accountID = ? AND id = ?", arguments: [account, thread])
            return before
        case .labeled(let after) where after != before:
            try replaceLabels(
                of: ThreadSummary.ID(accountID: AccountID(rawValue: account), threadID: thread),
                with: after.subtracting([SystemLabel.unread]), in: db)
            try db.execute(
                sql: "UPDATE thread SET isUnread = ? WHERE accountID = ? AND id = ?",
                arguments: [after.contains(SystemLabel.unread), account, thread])
        case .labeled:
            break
        }
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let rows = try Row.fetchAll(
            db, sql: "SELECT id, content FROM message WHERE accountID = ? AND threadID = ?",
            arguments: [account, thread])
        for row in rows {
            let content: String = row["content"]
            var message = try decoder.decode(Message.self, from: Data(content.utf8))
            guard case .labeled(let labels) = action.outcome(for: message.labelIDs), labels != message.labelIDs
            else { continue }
            message.labelIDs = labels
            try db.execute(
                sql: "UPDATE message SET content = ? WHERE accountID = ? AND id = ?",
                arguments: [String(decoding: try encoder.encode(message), as: UTF8.self), account, row["id"] as String])
        }
        return before
    }
}
