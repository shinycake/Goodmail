public import Foundation
import GRDB
public import MailCore

/// Each conversation's gist (`ThreadSummary.gist`), kept for the latest message it was read from: a row describes the
/// conversation while its date is the one it was read at, so a new message leaves it behind until it's read again. A
/// row with no line says it was read and wants none, so it isn't read again.
extension MailDatabase {
    static func createThreadGists(_ db: Database) throws {
        try db.create(table: "threadGist") { table in
            table.column("accountID", .text).notNull()
            table.column("threadID", .text).notNull()
            table.column("threadDate", .datetime).notNull()
            table.column("line", .text)
            table.primaryKey(["accountID", "threadID"])
            // A gist comes from its mail's words, so it goes with its conversation.
            table.foreignKey(["accountID", "threadID"], references: "thread", onDelete: .cascade)
        }
    }

    /// Up to `limit` conversations from `since` on, newest first, outside Trash and Spam, whose latest message is
    /// stored (its date is the conversation's, to the second the store keeps) and hasn't been read for a gist.
    public func gistCandidates(since: Date, limit: Int) throws -> [Gist.Candidate] {
        try read { db in
            let decoder = JSONDecoder()
            return try Row.fetchAll(
                db,
                sql: """
                    SELECT thread.accountID, thread.id, thread.date, thread.messageCount,
                        (SELECT content FROM message
                         WHERE message.accountID = thread.accountID AND message.threadID = thread.id
                         ORDER BY message.date DESC LIMIT 1) AS latest
                    FROM thread
                    WHERE thread.date >= ?
                    AND NOT EXISTS (
                        SELECT 1 FROM threadGist AS gist
                        WHERE gist.accountID = thread.accountID AND gist.threadID = thread.id
                        AND gist.threadDate = thread.date)
                    AND julianday((
                        SELECT MAX(message.date) FROM message
                        WHERE message.accountID = thread.accountID AND message.threadID = thread.id))
                        >= julianday(thread.date) - 1.0 / 86400
                    AND \(Self.outsideTrashAndSpam)
                    ORDER BY thread.date DESC LIMIT ?
                    """,
                arguments: [since, SystemLabel.trash, SystemLabel.spam, limit]
            )
            .compactMap { row in
                // A body this build can't read is passed over, rather than holding up the others.
                guard let content: String = row["latest"],
                    let latest = try? decoder.decode(Message.self, from: Data(content.utf8))
                else { return nil }
                return Gist.Candidate(
                    thread: ThreadSummary.ID(accountID: AccountID(rawValue: row["accountID"]), threadID: row["id"]),
                    date: row["date"], messageCount: row["messageCount"], latest: latest)
            }
        }
    }

    /// Keeps what reading each conversation came to, for the date it was read at. One that's `later` isn't kept, so
    /// it's read again; one whose conversation has gone since is dropped.
    public func recordGists(_ outcomes: [Gist.Read]) throws {
        try write { db in
            for read in outcomes {
                let (thread, date) = (read.thread, read.date)
                let line: String?
                switch read.outcome {
                case .line(let text): line = text
                case .none: line = nil
                case .later: continue
                }
                try db.execute(
                    sql: """
                        INSERT OR REPLACE INTO threadGist (accountID, threadID, threadDate, line)
                        SELECT ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM thread WHERE accountID = ? AND id = ?)
                        """,
                    arguments: [
                        thread.accountID.rawValue, thread.threadID, date, line, thread.accountID.rawValue,
                        thread.threadID,
                    ])
            }
        }
    }

    /// Forgets every gist, as when the reader turns them off, so turning them on again reads mail afresh.
    public func forgetGists() throws {
        try write { db in try db.execute(sql: "DELETE FROM threadGist") }
    }
}
