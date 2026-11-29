import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// Lists longer than SQLite takes arguments (32,766) reach it as one argument each (`BoundList`): a sync's threads,
/// the threads and keys a provider asks the message index about, and the threads a prefetch asks about.
struct LongListTests {
    private let database: MailDatabase
    private let account = Account(id: AccountID(rawValue: "a1"), email: "me@example.com", color: .teal, service: .imap)
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let count = 40_000

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "LongListTests-\(UUID().uuidString)")
            .appending(path: "mail.sqlite")
        database = try MailDatabase(url: url)
        try database.save(account)
    }

    private func id(_ index: Int) -> ThreadSummary.ID {
        ThreadSummary.ID(accountID: account.id, threadID: "t\(index)")
    }

    private func thread(_ index: Int) -> ThreadSummary {
        ThreadSummary(
            id: id(index), subject: "Subject", snippet: "", sender: Contact(name: nil, address: "a@example.com"),
            date: Self.now - Double(index), isUnread: false, messageCount: 1, labelIDs: [SystemLabel.inbox])
    }

    /// What a change does with its threads beyond storing each. The same statements whatever their number, so no
    /// number of them is too many: the builds of SQLite the app runs on take more arguments than SQLite's own
    /// 32,766, and would have hidden a list that grew.
    @Test func reapplyingWhatIsQueuedRunsTheSameStatementsForAnyNumberOfThreads() throws {
        func statements(threads count: Int) throws -> Set<String> {
            try database.write { db in
                Set(
                    try QueryPlan.texts(db) {
                        try MailDatabase.reapplyPending(
                            account: account.id.rawValue, threadIDs: (0..<count).map { "t\($0)" }, fetchedAt: Self.now,
                            in: db)
                    })
            }
        }
        let few = try statements(threads: 2)
        #expect(!few.isEmpty)
        #expect(try statements(threads: 200) == few)
    }

    /// What `apply` does with a change's threads once each is stored, for a change of 40,000 of them: storing that
    /// many is the same statement 40,000 times, and slow. The account mutes on the device, so each thread is also
    /// looked up among the muted ones.
    private func storeAndReapply(fetchedAt: Date) throws {
        try database.write { db in
            for index in [7, 8, 9] { try MailDatabase.upsert(thread(index), in: db) }
            try MailDatabase.reapplyPending(
                account: account.id.rawValue, threadIDs: (0..<Self.count).map { id($0).threadID }, fetchedAt: fetchedAt,
                in: db)
        }
    }

    @Test func aChangeOfFortyThousandThreadsKeepsWhatIsQueuedOnThem() throws {
        try database.upsert([thread(7), thread(8), thread(9)])
        let sent = OutboxIntent(threadID: "t7", action: .star(true), createdAt: Self.now)
        _ = try database.enqueue(
            [sent, OutboxIntent(threadID: "t8", action: .mute, createdAt: Self.now)], account: account.id)
        try database.markSent(sent.id, at: Self.now)

        // Fetched before the star was sent, so it doesn't show it yet.
        try storeAndReapply(fetchedAt: Self.now - 60)
        #expect(try database.thread(id(7))?.labelIDs == [SystemLabel.inbox, SystemLabel.starred])
        #expect(try database.thread(id(8))?.labelIDs == [SystemLabel.muted])
        #expect(try database.thread(id(9))?.labelIDs == [SystemLabel.inbox])

        // Fetched after it: the fetch would show the star itself, and the sent intent is done with.
        try storeAndReapply(fetchedAt: Self.now + 60)
        let sentLeft = try database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM outbox WHERE sentAt IS NOT NULL")
        }
        #expect(sentLeft == 0)
        #expect(try database.thread(id(7))?.labelIDs == [SystemLabel.inbox])
        #expect(try database.thread(id(8))?.labelIDs == [SystemLabel.muted], "still muted on the device")
    }

    @Test func theMessageIndexAnswersForFortyThousandKeysAndThreads() throws {
        let asked = (0..<Self.count).map {
            MessageIndexEntry(key: "k\($0)", threadID: "t\($0)", internetMessageID: "<\($0)@example.com>")
        }
        let stored = [asked[0], asked[1], asked[Self.count - 1]]
        try database.record(stored, account: account.id)
        try database.record([MessageIndexEntry(key: "other", threadID: "elsewhere")], account: account.id)

        #expect(try database.indexEntries(withKeys: asked.map(\.key), account: account.id) == stored)
        #expect(try database.indexEntries(inThreads: asked.map(\.threadID), account: account.id) == stored)
        #expect(
            try database.indexEntries(
                withInternetMessageIDs: asked.compactMap(\.internetMessageID), account: account.id) == stored)

        try database.forgetIndexEntries(withKeys: asked.dropFirst().map(\.key), account: account.id)
        #expect(
            try database.indexEntries(withKeys: asked.map(\.key) + ["other"], account: account.id).map(\.key) == [
                "k0", "other",
            ])
    }

    @Test func fortyThousandThreadsAreAskedAboutTheirBodiesAtOnce() throws {
        try database.upsert([thread(1), thread(2)])
        let message = Message(
            id: Message.ID(accountID: account.id, messageID: "m1"), threadID: "t1",
            from: Contact(name: nil, address: "a@example.com"), subject: "Subject", date: thread(1).date,
            body: MessageBody(html: nil, plain: "Hello."))
        try database.save([message], inThread: id(1))

        #expect(try database.threadsMissingBodies(among: (0..<Self.count).map(id)) == [id(2)])
    }
}
