import Foundation
import GRDB
import MailCore

/// A selection of threads: the condition they meet, with the `thread` table named `thread`, and the order that lists
/// them newest first, which also says what the condition can read.
struct ThreadSelection {
    /// What follows `WHERE`.
    var condition: String
    var arguments: StatementArguments
    var order: Order

    /// `FROM … WHERE …`.
    var sql: String { "FROM \(order.source) WHERE \(condition)" }

    /// Newest first; threads of the same date newest row first, a place that rewriting a thread's labels leaves alone
    /// (`replaceLabels`). The date comes from the table that drives the query,
    /// so SQLite walks an index in order instead of sorting every match before it can return the first (v39).
    enum Order {
        /// By `thread.date`: All Mail, and every selection that doesn't go through a label.
        case thread
        /// By `threadLabel.date`, the thread's date kept beside each of its labels: a label's mailbox.
        case label

        /// The table whose date and index set the order.
        var table: String {
            switch self {
            case .thread: "thread"
            case .label: "threadLabel"
            }
        }

        /// What a selection in this order reads: the threads, and for a label's mailbox each thread's row for the
        /// label, named `threadLabel`.
        var source: String {
            switch self {
            case .thread: "thread"
            case .label:
                "thread JOIN threadLabel ON threadLabel.accountID = thread.accountID AND threadLabel.threadID = thread.id"
            }
        }

        var sql: String { "ORDER BY \(table).date DESC, \(table).rowid DESC" }

        /// The same order, sorted rather than read from the index, for a few threads found another way: offered the
        /// index, SQLite would rather walk the whole mailbox in order than sort a handful.
        var sortingSQL: String { "ORDER BY +\(table).date DESC, +\(table).rowid DESC" }
    }

    /// The threads it selects that also meet `condition`, an SQL expression.
    func filtered(_ condition: String, _ arguments: StatementArguments = []) -> ThreadSelection {
        ThreadSelection(
            condition: self.condition + " AND " + condition, arguments: self.arguments + arguments, order: order)
    }

    /// Its unread threads. Whether a thread is unread is read, like its date, from the table that drives the query:
    /// a label's mailbox reads the copy on its own rows, whose index `threadLabel_unread` holds the label's unread
    /// threads and nothing else, and All Mail reads `thread_unread` (v42). So a count costs what is unread in that
    /// mailbox: not what the mailbox holds, and not what is unread in the others.
    var unread: ThreadSelection { filtered("\(order.table).isUnread") }

    /// How many of its threads are unread.
    func unreadCount(in db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) " + unread.sql, arguments: arguments) ?? 0
    }

    /// The statement that reads its threads as list rows, in order, only the first `limit` when there is one.
    func listing(limit: Int?) -> String {
        Self.rows(sql, order.sql) + (limit.map { " LIMIT \($0)" } ?? "")
    }

    /// The statement that reads its threads as list rows, in order, sorting them: for a selection narrowed to a few
    /// threads by key, as the held ones (`MailDatabase.held(in:)`).
    var sortedListing: String { Self.rows(sql, order.sortingSQL) }

    /// The statement that reads its unread threads as list rows, in order: found from the unread ones (`unread`)
    /// and sorted, where read in order every thread of the mailbox would be looked at for the few that are unread.
    var unreadListing: String { unread.sortedListing }

    /// List rows of the threads `selection` (`FROM … WHERE …`) selects.
    private static func rows(_ selection: String, _ orderBy: String) -> String {
        """
        SELECT thread.*,
            (SELECT group_concat(labelID, char(31)) FROM threadLabel AS all_labels
             WHERE all_labels.accountID = thread.accountID AND all_labels.threadID = thread.id) AS labelIDs,
            (SELECT line FROM threadGist AS gist
             WHERE gist.accountID = thread.accountID AND gist.threadID = thread.id AND gist.threadDate = thread.date)
                AS gist
        \(selection)
        \(orderBy)
        """
    }
}

extension MailDatabase {
    /// The threads in `mailbox`.
    static func threadSelection(in mailbox: Mailbox) -> ThreadSelection {
        var query: ThreadSelection
        if let label = mailbox.labelID {
            query = ThreadSelection(condition: "threadLabel.labelID = ?", arguments: [label], order: .label)
        } else {
            query = ThreadSelection(
                condition: """
                    NOT EXISTS (
                        SELECT 1 FROM threadLabel AS excluded
                        WHERE excluded.accountID = thread.accountID AND excluded.threadID = thread.id
                        AND excluded.labelID IN (?, ?))
                    """,
                arguments: [SystemLabel.spam, SystemLabel.trash], order: .thread)
        }
        if let account = mailbox.accountID {
            // On the table that sets the order, whose index then reads only the account's threads, in order.
            return query.filtered("\(query.order.table).accountID = ?", [account.rawValue])
        }
        // The unary plus keeps SQLite from reading the Focus's accounts one by one from an index, which would leave
        // their threads to sort afterwards: the Focus only filters what the ordered walk finds.
        return query.filtered("+thread.accountID IN (SELECT id FROM account WHERE inFocus)")
    }

    static func fetchThreads(_ db: Database, query: ThreadSelection, limit: Int? = nil) throws -> [ThreadSummary] {
        try fetchThreads(db, sql: query.listing(limit: limit), arguments: query.arguments)
    }

    static func fetchThreads(_ db: Database, sql: String, arguments: StatementArguments) throws -> [ThreadSummary] {
        let rows = try Row.fetchCursor(db, sql: sql, arguments: arguments)
        return try Array(
            rows.map { row in
                let labels: String = row["labelIDs"] ?? ""
                var summary = try ThreadRecord(row: row).summary(
                    labelIDs: Set(labels.split(separator: "\u{1F}").map(String.init)))
                summary.gist = row["gist"]
                return summary
            }
        )
    }
}

extension Set<StoredTable> {
    /// What reading a mailbox's threads reads (`MailDatabase.threadSelection(in:)` and `fetchThreads`): the threads,
    /// their labels and gists, and the accounts the Focus shows.
    static let mailbox: Set<StoredTable> = [.account, .thread, .threadGist, .threadLabel]
}
