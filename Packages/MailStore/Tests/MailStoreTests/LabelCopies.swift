import GRDB

@testable import MailStore

extension MailDatabase {
    /// How many label rows are out of step with their thread: each keeps a copy of the thread's date (v39) and of
    /// its unread flag (v41), which the mailboxes' order and their unread counts read in the thread's place. A row
    /// of no thread counts too.
    func labelRowsOutOfStep() throws -> Int {
        try read { db in
            try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*) FROM threadLabel
                    LEFT JOIN thread ON thread.accountID = threadLabel.accountID AND thread.id = threadLabel.threadID
                    WHERE threadLabel.date IS NOT thread.date OR threadLabel.isUnread IS NOT thread.isUnread
                    """) ?? 0
        }
    }
}
