public import Foundation
import GRDB
public import MailCore

/// What the Inbox's suggestions know of each conversation (`Triage`), kept for the date it was read at like a gist,
/// and the conversations the reader put aside from a suggestion, for the date they were put aside at (ADR-058).
extension MailDatabase {
    static func createInboxSuggestions(_ db: Database) throws {
        try db.create(table: "threadTriage") { table in
            table.column("accountID", .text).notNull()
            table.column("threadID", .text).notNull()
            table.column("threadDate", .datetime).notNull()
            table.column("origin", .text).notNull()
            table.column("hasCode", .boolean).notNull()
            table.column("bookingEnds", .datetime)
            table.column("readerWrote", .boolean).notNull()
            /// `pending`, `skipped`, `none` or `answered`, with `kind` and `standing` for an answer.
            table.column("reading", .text).notNull()
            table.column("kind", .text)
            table.column("standing", .text)
            table.primaryKey(["accountID", "threadID"])
            table.foreignKey(["accountID", "threadID"], references: "thread", onDelete: .cascade)
        }
        try db.create(table: "suggestionDismissal") { table in
            table.column("accountID", .text).notNull()
            table.column("threadID", .text).notNull()
            table.column("threadDate", .datetime).notNull()
            table.column("dismissedAt", .datetime).notNull()
            table.primaryKey(["accountID", "threadID"])
            table.foreignKey(["accountID", "threadID"], references: "thread", onDelete: .cascade)
        }
    }

    /// Adds what a sender's address and a subject tell (`Triage.Facts.isAutomated`, `subjectSays`), and forgets
    /// every reading, so each conversation is read again with them.
    static func addTriageSignals(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM threadTriage")
        try db.alter(table: "threadTriage") { table in
            table.add(column: "automated", .boolean).notNull().defaults(to: false)
            table.add(column: "subjectSays", .text)
        }
    }

    /// How long a conversation put aside stays out of the suggestions, while no new message comes.
    static let dismissalLasts: TimeInterval = 30 * 24 * 3600

    /// The newest `InboxSuggestions.reach` conversations of each account's Inbox, as `inbox`, joined to `thread`:
    /// each account's own, so a quiet account's Inbox is read as far as a busy one's. Each account's are read from
    /// the label's index in date order.
    static func newestInbox(_ db: Database) throws -> (sql: String, arguments: StatementArguments) {
        let accounts = try String.fetchAll(db, sql: "SELECT id FROM account ORDER BY id")
        let each =
            "SELECT * FROM (SELECT accountID, threadID FROM threadLabel WHERE labelID = ? AND accountID = ? "
            + "ORDER BY date DESC LIMIT ?)"
        let union =
            accounts.isEmpty
            ? "SELECT NULL AS accountID, NULL AS threadID WHERE 0"
            : accounts.map { _ in each }.joined(separator: " UNION ALL ")
        var arguments = StatementArguments()
        for account in accounts { arguments += [SystemLabel.inbox, account, InboxSuggestions.reach] }
        return (
            "(\(union)) AS inbox JOIN thread ON thread.accountID = inbox.accountID AND thread.id = inbox.threadID",
            arguments
        )
    }

    /// The latest message of `thread`, as stored content, and whether the whole conversation is stored.
    private static let latestStored = """
        (SELECT content FROM message
         WHERE message.accountID = thread.accountID AND message.threadID = thread.id
         ORDER BY message.date DESC LIMIT 1) AS latest
        """

    private static let wholeStored = """
        julianday((
            SELECT MAX(message.date) FROM message
            WHERE message.accountID = thread.accountID AND message.threadID = thread.id))
            >= julianday(thread.date) - 1.0 / 86400
        """

    /// Up to `limit` of each Inbox's newest conversations, newest first, whose latest message is stored and that the
    /// rules haven't read at their current date.
    public func triageCandidates(limit: Int) throws -> [Triage.Candidate] {
        try read { db in
            let decoder = JSONDecoder()
            let inbox = try Self.newestInbox(db)
            let rows = try Row.fetchCursor(
                db,
                sql: """
                    SELECT thread.accountID, thread.id, thread.date, \(Self.latestStored),
                        EXISTS (
                            SELECT 1 FROM threadLabel AS sent
                            WHERE sent.accountID = thread.accountID AND sent.threadID = thread.id
                            AND sent.labelID = ?) AS readerWrote
                    FROM \(inbox.sql)
                    WHERE NOT EXISTS (
                        SELECT 1 FROM threadTriage AS triage
                        WHERE triage.accountID = thread.accountID AND triage.threadID = thread.id
                        AND triage.threadDate = thread.date)
                    AND \(Self.wholeStored)
                    ORDER BY thread.date DESC
                    """,
                arguments: [SystemLabel.sent] + inbox.arguments)
            // A body this build can't read is passed over, rather than holding up the others: the read goes on until
            // `limit` are found.
            var found: [Triage.Candidate] = []
            while found.count < limit, let row = try rows.next() {
                guard let content: String = row["latest"],
                    let latest = try? decoder.decode(Message.self, from: Data(content.utf8))
                else { continue }
                found.append(
                    Triage.Candidate(
                        thread: ThreadSummary.ID(accountID: AccountID(rawValue: row["accountID"]), threadID: row["id"]),
                        date: row["date"], latest: latest, readerWrote: row["readerWrote"]))
            }
            return found
        }
    }

    /// Keeps what the rules made of each conversation, for the date it was read at, waiting for Apple's model when it
    /// has anything to add. One whose conversation has gone since is dropped. Readings of conversations out of reach,
    /// that left the Inbox or fell below its newest, go, as nothing suggests them.
    public func recordTriage(_ ruled: [Triage.Ruled]) throws {
        try write { db in
            for item in ruled {
                let (thread, facts) = (item.thread, item.facts)
                try db.execute(
                    sql: """
                        INSERT OR REPLACE INTO threadTriage
                            (accountID, threadID, threadDate, origin, hasCode, bookingEnds, readerWrote, automated,
                             subjectSays, reading)
                        SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
                        WHERE EXISTS (SELECT 1 FROM thread WHERE accountID = ? AND id = ?)
                        """,
                    arguments: [
                        thread.accountID.rawValue, thread.threadID, item.date, facts.origin.stored, facts.hasCode,
                        facts.bookingEnds, facts.readerWrote, facts.isAutomated, facts.subjectSays?.rawValue,
                        facts.wantsReading ? "pending" : "skipped",
                        thread.accountID.rawValue, thread.threadID,
                    ])
            }
            let inbox = try Self.newestInbox(db)
            try db.execute(
                sql: """
                    DELETE FROM threadTriage WHERE (accountID, threadID) NOT IN (
                        SELECT thread.accountID, thread.id FROM \(inbox.sql))
                    """, arguments: inbox.arguments)
        }
    }

    /// Up to `limit` of the Inbox's newest conversations waiting for Apple's model at their current date, newest
    /// first, with their latest message.
    public func pendingTriage(limit: Int) throws -> [Triage.Pending] {
        try read { db in
            let decoder = JSONDecoder()
            let inbox = try Self.newestInbox(db)
            return try Row.fetchAll(
                db,
                sql: """
                    SELECT thread.accountID, thread.id, thread.date, \(Self.latestStored)
                    FROM \(inbox.sql)
                    JOIN threadTriage AS triage
                        ON triage.accountID = thread.accountID AND triage.threadID = thread.id
                        AND triage.threadDate = thread.date
                    WHERE triage.reading = 'pending'
                    ORDER BY thread.date DESC LIMIT ?
                    """,
                arguments: inbox.arguments + [limit]
            )
            .compactMap { row in
                guard let content: String = row["latest"],
                    let latest = try? decoder.decode(Message.self, from: Data(content.utf8))
                else { return nil }
                return Triage.Pending(
                    thread: ThreadSummary.ID(accountID: AccountID(rawValue: row["accountID"]), threadID: row["id"]),
                    date: row["date"], latest: latest)
            }
        }
    }

    /// Keeps what Apple's model made of each conversation, while it's still at the date it was read at. One that's
    /// `later` stays waiting.
    public func recordTriageReadings(_ reads: [Triage.Read]) throws {
        try write { db in
            for read in reads {
                let (reading, kind, standing): (String, String?, String?)
                switch read.outcome {
                case .answered(let answeredKind, let answeredStanding):
                    (reading, kind, standing) = ("answered", answeredKind.rawValue, answeredStanding.rawValue)
                case .none: (reading, kind, standing) = ("none", nil, nil)
                case .later: continue
                }
                try db.execute(
                    sql: """
                        UPDATE threadTriage SET reading = ?, kind = ?, standing = ?
                        WHERE accountID = ? AND threadID = ? AND threadDate = ? AND reading = 'pending'
                        """,
                    arguments: [
                        reading, kind, standing, read.thread.accountID.rawValue, read.thread.threadID, read.date,
                    ])
            }
        }
    }

    /// Forgets what Apple's model said of every conversation, as when Apple Intelligence is turned off, so no
    /// suggestion is marked as its choice and turning it on again reads mail afresh. The rules' facts stay.
    public func forgetTriageReadings() throws {
        try write { db in
            try db.execute(
                sql: """
                    UPDATE threadTriage SET reading = 'pending', kind = NULL, standing = NULL
                    WHERE reading IN ('answered', 'none')
                    """)
        }
    }

    /// Forgets everything the suggestions kept, as when the reader turns them off.
    public func forgetInboxSuggestions() throws {
        try write { db in
            try db.execute(sql: "DELETE FROM threadTriage")
            try db.execute(sql: "DELETE FROM suggestionDismissal")
        }
    }

    /// Keeps the conversations out of the suggestions while they stay at `threads`' dates, for `dismissalLasts`, and
    /// drops what was put aside longer ago than that.
    public func dismissSuggestions(_ threads: [ThreadSummary], now: Date) throws {
        try write { db in
            for thread in threads {
                try db.execute(
                    sql: """
                        INSERT OR REPLACE INTO suggestionDismissal (accountID, threadID, threadDate, dismissedAt)
                        SELECT ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM thread WHERE accountID = ? AND id = ?)
                        """,
                    arguments: [
                        thread.id.accountID.rawValue, thread.id.threadID, thread.date, now,
                        thread.id.accountID.rawValue, thread.id.threadID,
                    ])
            }
            try db.execute(
                sql: "DELETE FROM suggestionDismissal WHERE dismissedAt < ?",
                arguments: [now.addingTimeInterval(-Self.dismissalLasts)])
        }
    }
}

extension MessageOrigin {
    /// How the store writes it.
    var stored: String {
        switch self {
        case .personal: "personal"
        case .booking: "booking"
        case .bulk: "bulk"
        }
    }

    init?(stored: String) {
        switch stored {
        case "personal": self = .personal
        case "booking": self = .booking
        case "bulk": self = .bulk
        default: return nil
        }
    }
}
