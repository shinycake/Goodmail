public import Foundation
import GRDB
public import MailCore

extension MailDatabase {
    /// The user labels Move suggests for `threads`, from where the newest earlier conversations from the same senders,
    /// or from their company's domain, were filed in the last year (`FilingSuggestions`). The reader's `own`
    /// addresses and their domains say nothing about a conversation, since the reader may have written last in any of
    /// them. Only the labels in `offered` are suggested. Nothing for threads from several accounts, whose labels
    /// differ.
    public func filingSuggestions(
        for threads: [ThreadSummary.ID], offered: [String], own: Set<String>, now: Date = .now
    ) throws -> [String] {
        let accounts = Set(threads.map(\.accountID))
        // A big selection, as Select All, has no habit to read, and would take a query too long to ask.
        guard threads.count <= Self.mostSuggestedFor, accounts.count == 1, let account = accounts.first else {
            return []
        }
        return try read { db in
            let ids = threads.map(\.threadID)
            let marks = databaseQuestionMarks(count: ids.count)
            let arguments = StatementArguments([account.rawValue] + ids)
            let senders = try Set(
                String.fetchAll(
                    db, sql: "SELECT senderAddress FROM thread WHERE accountID = ? AND id IN (\(marks))",
                    arguments: arguments)
            ).filter { !$0.isEmpty && !own.contains($0.lowercased()) }
            guard !senders.isEmpty else { return [] }
            // The labels the threads already have aren't suggested again.
            let excluded = try Set(
                String.fetchAll(
                    db, sql: "SELECT labelID FROM threadLabel WHERE accountID = ? AND threadID IN (\(marks))",
                    arguments: arguments))
            let filed = try Self.filed(
                from: senders, account: account, excluding: ids, own: own, since: now.addingTimeInterval(-365 * 86_400),
                in: db)
            return FilingSuggestions.suggest(from: filed, senders: senders, offered: offered, excluded: excluded)
        }
    }

    static let mostSuggestedFor = 50

    /// The newest filings since `since` of conversations from `senders`, or from anyone at their shared domains other
    /// than the reader's own: each user label such a conversation carries. Bounded in time, so a sender seldom seen
    /// doesn't walk the whole account.
    private static func filed(
        from senders: Set<String>, account: AccountID, excluding threads: [String], own: Set<String>, since: Date,
        in db: Database
    ) throws -> [FilingSuggestions.Filed] {
        let addresses = senders.map { $0.lowercased() }
        let ownDomains = Set(own.compactMap(FilingSuggestions.sharedDomain))
        let domains = Set(addresses.compactMap(FilingSuggestions.sharedDomain)).subtracting(ownDomains)
            .map { "%@" + $0.replacing("\\", with: "\\\\").replacing("%", with: "\\%").replacing("_", with: "\\_") }
        let matches =
            ["lower(t.senderAddress) IN (\(databaseQuestionMarks(count: addresses.count)))"]
            + domains.map { _ in #"lower(t.senderAddress) LIKE ? ESCAPE '\'"# }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT t.senderAddress, tl.labelID FROM thread t
                JOIN threadLabel tl ON tl.accountID = t.accountID AND tl.threadID = t.id
                JOIN label l ON l.accountID = tl.accountID AND l.id = tl.labelID AND l.kind = 'user'
                WHERE t.accountID = ? AND t.date >= ? AND (\(matches.joined(separator: " OR ")))
                AND t.id NOT IN (\(databaseQuestionMarks(count: threads.count)))
                ORDER BY t.date DESC LIMIT ?
                """,
            arguments: [account.rawValue, since] + StatementArguments(addresses + domains + threads)
                + [FilingSuggestions.history])
        return rows.map { FilingSuggestions.Filed(senderAddress: $0["senderAddress"], labelID: $0["labelID"]) }
    }
}
