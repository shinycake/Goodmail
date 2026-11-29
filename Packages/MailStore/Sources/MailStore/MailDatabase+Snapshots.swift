import Foundation
import GRDB
public import MailCore

/// One-shot reads for App Intents, Spotlight and widgets, which answer once instead of following the store.
extension MailDatabase {
    /// The newest `limit` threads in `mailbox`.
    public func threads(in mailbox: Mailbox, limit: Int) throws -> [ThreadSummary] {
        try read { db in try Self.fetchThreads(db, query: Self.threadSelection(in: mailbox), limit: limit) }
    }

    /// The stored threads among `ids`, newest first, whatever mailbox they are in.
    public func threads(_ ids: [ThreadSummary.ID]) throws -> [ThreadSummary] {
        guard !ids.isEmpty else { return [] }
        return try read { db in try Self.threads(ids, in: db) }
    }

    /// Looked up by key and then sorted: read in order, every thread there is would be walked to find these.
    static func threads(_ ids: [ThreadSummary.ID], in db: Database) throws -> [ThreadSummary] {
        let query = ThreadSelection(
            condition: "(thread.accountID, thread.id) IN (\(BoundList.threadKeys))",
            arguments: [try BoundList.argument(ids)], order: .thread)
        return try fetchThreads(db, sql: query.sortedListing, arguments: query.arguments)
    }

    /// The newest `limit` threads that search finds for `text` here, as the search screen's local matches.
    public func threads(matching text: String, limit: Int) throws -> [ThreadSummary] {
        guard let query = try Self.searchQuery(text, including: []) else { return [] }
        return try read { db in try Self.fetchThreads(db, query: query, limit: limit) }
    }

    /// The thread's cached messages, oldest first; empty when none are.
    public func cachedMessages(inThread thread: ThreadSummary.ID) throws -> [Message] {
        let decoder = JSONDecoder()
        return try read { db in
            try String.fetchAll(
                db,
                sql: Self.messagesOfThread,
                arguments: [thread.accountID.rawValue, thread.threadID]
            )
            .map { try decoder.decode(Message.self, from: Data($0.utf8)) }
        }
    }
}
