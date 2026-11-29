import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// The triggers that keep the full-text tables in step with the tables they index, as v41 leaves them: an update
/// that changes none of the indexed words leaves the index alone.
struct SearchTriggerTests {
    /// A full-text table, the table it indexes, and the columns it indexes of it.
    struct Indexed: Sendable, CustomTestStringConvertible {
        let search: String
        let content: String
        let columns: [String]

        var testDescription: String { search }

        static let all = [
            Indexed(
                search: "threadSearch", content: "thread",
                columns: ["subject", "senderName", "senderAddress", "snippet"]),
            Indexed(search: "messageSearch", content: "message", columns: ["bodyText"]),
        ]
    }

    private let url = FileManager.default.temporaryDirectory
        .appending(path: "SearchTriggerTests-\(UUID().uuidString)")
        .appending(path: "mail.sqlite")
    private let account = AccountID(rawValue: "a1")
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// A database as it was before v41, with GRDB's own triggers.
    private func before() throws -> DatabasePool {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path)
        try MailDatabase.migrator.migrate(pool, upTo: "v40-accounts-revision")
        return pool
    }

    /// Each trigger's SQL by name, with its white space evened out.
    private static func triggers(_ db: Database) throws -> [String: String] {
        let rows = try Row.fetchAll(db, sql: "SELECT name, sql FROM sqlite_master WHERE type = 'trigger'")
        return Dictionary(
            uniqueKeysWithValues: rows.map { row in
                (
                    row["name"] as String,
                    (row["sql"] as String).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                )
            })
    }

    private var id: ThreadSummary.ID { ThreadSummary.ID(accountID: account, threadID: "t1") }

    private func thread(subject: String, unread: Bool = true) -> ThreadSummary {
        ThreadSummary(
            id: id, subject: subject, snippet: "", sender: Contact(name: "Dana", address: "dana@example.com"),
            date: Self.now, isUnread: unread, messageCount: 1, labelIDs: [SystemLabel.inbox])
    }

    private func message(_ body: String) -> Message {
        Message(
            id: Message.ID(accountID: account, messageID: "m1"), threadID: "t1",
            from: Contact(name: "Dana", address: "dana@example.com"), subject: "Subject", date: Self.now,
            labelIDs: [SystemLabel.inbox], body: MessageBody(html: nil, plain: body))
    }

    @Test(arguments: Indexed.all)
    func theUpdateTriggerIsGRDBsOwnHeldToTheIndexedColumns(_ indexed: Indexed) throws {
        let pool = try before()
        let grdb = try pool.read(Self.triggers)
        try MailDatabase.migrator.migrate(pool)
        let narrowed = try pool.read(Self.triggers)

        let columns = indexed.columns.map { "\"\($0)\"" }
        let whenChanged = columns.map { "old.\($0) IS NOT new.\($0)" }.joined(separator: " OR ")
        let update = "__\(indexed.search)_au"
        let expected = try #require(grdb[update]).replacingOccurrences(
            of: "AFTER UPDATE ON \"\(indexed.content)\" BEGIN",
            with:
                "AFTER UPDATE OF \(columns.joined(separator: ", ")) ON \"\(indexed.content)\" WHEN \(whenChanged) BEGIN"
        )
        #expect(expected != grdb[update])
        #expect(narrowed[update] == expected)
        for other in ["__\(indexed.search)_ai", "__\(indexed.search)_ad"] {
            #expect(narrowed[other] != nil)
            #expect(narrowed[other] == grdb[other])
        }
    }

    @Test func aDatabaseWithMailFromBeforeEndsWithANewOnesTriggersAndItsSearchFollowsNewWords() throws {
        let pool = try before()
        try pool.write { db in
            try db.execute(
                sql: "INSERT INTO account (id, email, color, createdAt) VALUES (?, 'me@example.com', 'teal', ?)",
                arguments: [account.rawValue, Self.now])
        }
        try pool.close()
        let database = try MailDatabase(url: url)
        try database.upsert([thread(subject: "Lunch")])
        try database.save([message("The agenda.")], inThread: id)

        let fresh = try MailDatabase(url: url.deletingLastPathComponent().appending(path: "fresh.sqlite"))
        #expect(try database.read(Self.triggers) == fresh.read(Self.triggers))

        try database.upsert([thread(subject: "Dinner")])
        #expect(try database.threads(matching: "dinner", limit: 10).map(\.id) == [id])
        #expect(try database.threads(matching: "lunch", limit: 10).isEmpty)

        try database.write { db in
            try db.execute(sql: "UPDATE message SET bodyText = 'The minutes.' WHERE id = 'm1'")
        }
        #expect(try database.threads(matching: "minutes", limit: 10).map(\.id) == [id])
        #expect(try database.threads(matching: "agenda", limit: 10).isEmpty)
    }

    /// How many rows a write changed, the index's own among them.
    private func changes(_ database: MailDatabase, by write: (Database) throws -> Void) throws -> Int {
        try database.write { db in
            let before = db.totalChangesCount
            try write(db)
            return db.totalChangesCount - before
        }
    }

    @Test func aWriteThatChangesNoIndexedWordLeavesTheIndexAlone() throws {
        let database = try MailDatabase(url: url)
        try database.save(Account(id: account, email: "me@example.com", color: .teal, service: .gmail))
        try database.upsert([thread(subject: "Lunch")])
        try database.save([message("The agenda.")], inThread: id)

        // Marking a thread changes its row and the copy of the mark on its one label row (v41), and no index row.
        let read = thread(subject: "Lunch", unread: false)
        #expect(try changes(database) { db in try ThreadRecord(read).upsert(db) } == 2, "the same words, stored again")
        #expect(try changes(database) { db in try db.execute(sql: "UPDATE thread SET isUnread = 1") } == 2)
        #expect(try changes(database) { db in try ThreadRecord(thread(subject: "Lunch")).upsert(db) } == 1)
        #expect(try changes(database) { db in try db.execute(sql: "UPDATE message SET accessedAt = fetchedAt") } == 1)
        #expect(
            try changes(database) { db in try ThreadRecord(thread(subject: "Dinner")).upsert(db) } > 1,
            "new words reach the index")
        #expect(try changes(database) { db in try db.execute(sql: "UPDATE message SET bodyText = 'New.'") } > 1)
    }
}
