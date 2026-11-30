import Foundation
import GRDB
import MailCore
import Synchronization
import Testing

@testable import MailStore

/// How a followed query is read (ADR-048), and the audit that holds a stream to the tables it names.
///
/// No test here waits for a value that may never come: whether a write reached a stream is known as the write
/// returns (`StreamAudit.writesHeard`), and a value is waited for only once it is known to be on its way.
struct FollowedStoreTests {
    private let database: MailDatabase
    private let account = AccountID(rawValue: "a1")

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "FollowedStoreTests-\(UUID().uuidString)")
            .appending(path: "mail.sqlite")
        database = try MailDatabase(url: url)
        try database.save(Account(id: account, email: "reader@example.com", color: .teal, service: .gmail))
    }

    private func pin(_ thread: String) throws {
        try database.setPins([ThreadSummary.ID(accountID: account, threadID: thread): true])
    }

    private static func count(_ table: String, _ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
    }

    /// Whether each fetch ran on one of the pool's reader connections, in the order they ran.
    private final class Connections: Sendable {
        private let readers = Mutex<[Bool]>([])

        func note(_ db: Database) { readers.withLock { $0.append(db.configuration.readonly) } }
        var lastWasAReader: Bool? { readers.withLock(\.last) }
    }

    /// Follows `fetch` as a stream started under `audit` is.
    private func audited(
        by audit: StreamAudit, reading tables: Set<StoredTable>, _ fetch: @escaping @Sendable (Database) throws -> Int
    ) -> AsyncThrowingStream<Int, any Error>.Iterator {
        StreamAudit.$current.withValue(audit) { database.followed.observe(reading: tables, fetch) }.makeAsyncIterator()
    }

    /// The writer's queue is where every write in the app waits its turn. A write made before the stream follows
    /// its tables is still read there, as the observation starts; every one after that must not be.
    @Test func aWriteIsReadAgainOnAReaderConnectionNotOnTheWritersQueue() async throws {
        let connections = Connections()
        let audit = StreamAudit()
        var pins = audited(by: audit, reading: [.pin]) { db in
            connections.note(db)
            return try Self.count("pin", db)
        }
        #expect(try await pins.next() == 0)
        for await _ in audit.following { break }
        let heard = audit.writesHeard

        try pin("t1")

        try #require(audit.writesHeard == heard + 1)
        #expect(try await pins.next() == 1)
        #expect(connections.lastWasAReader == true)
    }

    @Test func aWriteToATableTheStreamDidNotNameNeverReachesIt() async throws {
        let audit = StreamAudit()
        var pins = audited(by: audit, reading: [.pin]) { db in try Self.count("pin", db) }
        #expect(try await pins.next() == 0)
        for await _ in audit.following { break }
        let heard = audit.writesHeard

        try database.upsert([
            ThreadSummary(
                id: ThreadSummary.ID(accountID: account, threadID: "t1"), subject: "s", snippet: "",
                sender: Contact(name: nil, address: "a@example.com"), date: .now, isUnread: true, messageCount: 1,
                labelIDs: ["INBOX"])
        ])

        #expect(audit.writesHeard == heard)
    }

    @Test func anAuditReportsAStreamThatReadsATableItDidNotName() async throws {
        let audit = StreamAudit()
        var counts = audited(by: audit, reading: [.pin]) { db in try Self.count("pin", db) + Self.count("vip", db) }
        #expect(try await counts.next() == 0)
        #expect(audit.violations() == [.readUndeclared(declared: [.pin], read: "pin(*),vip(*)")])
    }

    @Test func anAuditReportsATableReadOnlyOnceTheDataLeadsThere() async throws {
        let audit = StreamAudit()
        var counts = audited(by: audit, reading: [.pin]) { db in
            let pins = try Self.count("pin", db)
            return pins == 0 ? 0 : try pins + Self.count("vip", db)
        }
        #expect(try await counts.next() == 0)
        #expect(audit.violations().isEmpty)
        try pin("t1")
        #expect(audit.violations().count == 1)
    }

    @Test func anAuditPassesAStreamThatReadsWithinTheTablesItNames() async throws {
        let audit = StreamAudit()
        var counts = audited(by: audit, reading: [.pin, .vip, .thread]) { db in
            try Self.count("pin", db) + Self.count("vip", db)
        }
        #expect(try await counts.next() == 0)
        try pin("t1")
        #expect(audit.violations().isEmpty)
    }
}
