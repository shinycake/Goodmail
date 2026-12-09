import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// IMAP snippets stored as a mail's title and style sheet, as App Store Connect's plain part made them, are repaired
/// the first time the database opens, from the newest cached message when there is one, without a resync.
struct StyleSheetSnippetRepairTests {
    private let url = FileManager.default.temporaryDirectory
        .appending(path: "StyleSheetSnippetRepairTests-\(UUID().uuidString)")
        .appending(path: "mail.sqlite")
    private static let styleSheet =
        "Pending Verification Email 96 @media only screen{a:hover{color:#08c;text-decoration:underline!important}}"

    private static let latest = Date(timeIntervalSince1970: 1_796_779_460)

    @Test func storedStyleSheetSnippetsTakeTheNewestCachedMessagesWordsOrNone() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path)
        try MailDatabase.migrator.migrate(pool, upTo: "v45-added-events")
        // Each cached message is the newest when it's the last listed and `newestCached` says so.
        let threads:
            [(
                account: String, service: MailService, thread: String, snippet: String, cached: [String],
                newestCached: Bool
            )] = [
                ("icloud", .icloud, "cached", Self.styleSheet, ["Older words", "Hello Dana, thank you."], true),
                ("icloud", .icloud, "olderCached", Self.styleSheet, ["Older words"], false),
                ("icloud", .icloud, "uncached", Self.styleSheet, [], false),
                ("icloud", .icloud, "braces", "Use {name} in the template", [], false),
                ("gmail", .gmail, "gmail", Self.styleSheet, [], false),
            ]
        let cursor = String(decoding: try JSONEncoder().encode(SyncState.current(cursor: "c1")), as: UTF8.self)
        try pool.write { db in
            for (id, service) in [("icloud", MailService.icloud), ("gmail", .gmail)] {
                try db.execute(
                    sql: "INSERT INTO account (id, email, color, createdAt, service) VALUES (?, ?, 'teal', ?, ?)",
                    arguments: [id, "\(id)@example.com", Date.now, service.rawValue])
                try db.execute(sql: "INSERT INTO syncState (accountID, state) VALUES (?, ?)", arguments: [id, cursor])
            }
            for entry in threads {
                let accountID = AccountID(rawValue: entry.account)
                try MailDatabase.upsert(
                    ThreadSummary(
                        id: .init(accountID: accountID, threadID: entry.thread), subject: "Verification",
                        snippet: entry.snippet, sender: Contact(name: nil, address: "noreply@example.com"),
                        date: Self.latest, isUnread: true, messageCount: entry.cached.count, labelIDs: []),
                    in: db)
                for (index, words) in entry.cached.enumerated() {
                    let isNewest = entry.newestCached && index == entry.cached.count - 1
                    let message = Message(
                        id: .init(accountID: accountID, messageID: "\(entry.thread)-\(index)"), threadID: entry.thread,
                        from: Contact(name: nil, address: "noreply@example.com"), subject: "Verification",
                        date: isNewest ? Self.latest : Self.latest.addingTimeInterval(-3600), snippet: words,
                        body: MessageBody(plain: words))
                    let content = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
                    try db.execute(
                        sql: """
                            INSERT INTO message (accountID, id, threadID, date, content, fetchedAt, bodyText, size, accessedAt)
                            VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?)
                            """,
                        arguments: [
                            entry.account, message.id.messageID, entry.thread, message.date, content, Date.now, words,
                            Date.now,
                        ])
                }
            }
        }
        try pool.close()

        let database = try MailDatabase(url: url)

        let stored = try database.threads(
            threads.map { .init(accountID: AccountID(rawValue: $0.account), threadID: $0.thread) })
        let snippets = Dictionary(uniqueKeysWithValues: stored.map { ($0.id.threadID, $0.snippet) })
        // Gmail makes its own snippets from the HTML, so only IMAP ones can hold the style sheet.
        #expect(
            snippets == [
                "cached": "Hello Dana, thank you.", "olderCached": "", "uncached": "",
                "braces": "Use {name} in the template",
                "gmail": Self.styleSheet,
            ])
        #expect(try database.syncState(for: AccountID(rawValue: "icloud")) == .current(cursor: "c1"))
    }
}
