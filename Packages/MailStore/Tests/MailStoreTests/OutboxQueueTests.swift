import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// The outbox as a queue: the next intent to send is read alone (`outbox_pending`, v41), and the sent intents of
/// threads that are gone don't stay for ever.
struct OutboxQueueTests {
    private let database: MailDatabase
    private let url = FileManager.default.temporaryDirectory
        .appending(path: "OutboxQueueTests-\(UUID().uuidString)")
        .appending(path: "mail.sqlite")
    private let server = FakeMailServer()
    private let account = AccountID(rawValue: "a1")
    private let other = AccountID(rawValue: "a2")
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let clock = TickingClock(start: Self.now)

    init() throws {
        database = try MailDatabase(url: url)
        for (id, email) in [(account, "one@example.com"), (other, "two@example.com")] {
            try database.save(Account(id: id, email: email, color: .teal, service: .gmail))
        }
    }

    private func thread(_ id: String, in account: AccountID? = nil, labels: Set<String> = [SystemLabel.inbox])
        -> ThreadSummary
    {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account ?? self.account, threadID: id), subject: "Subject \(id)",
            snippet: "", sender: Contact(name: nil, address: "a@example.com"), date: Self.now, isUnread: true,
            messageCount: 1, labelIDs: labels)
    }

    /// Queues `action` on a stored thread of `account` and returns the intent.
    @discardableResult
    private func queue(_ action: ThreadAction, on thread: String, in account: AccountID? = nil) throws -> OutboxIntent {
        let intent = OutboxIntent(threadID: thread, action: action, createdAt: clock.next())
        _ = try database.enqueue([intent], account: account ?? self.account)
        return intent
    }

    private func storedIntents() throws -> Int {
        try database.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM outbox") ?? 0 }
    }

    @Test func theNextPendingIntentIsTheAccountsOldestUnsent() throws {
        try database.upsert([thread("t1"), thread("t2"), thread("t3"), thread("o1", in: other)])
        #expect(try database.nextPendingIntent(for: account) == nil)

        try queue(.archive, on: "o1", in: other)
        let first = try queue(.archive, on: "t1")
        let second = try queue(.star(true), on: "t2")
        try queue(.archive, on: "t3")
        #expect(try database.nextPendingIntent(for: account) == first)
        #expect(try database.nextPendingIntent(for: account) == database.pendingIntents(for: account).first)

        try database.markSent(first.id, at: clock.next())
        #expect(try database.nextPendingIntent(for: account) == second)
    }

    @Test func theNextPendingIntentIsTheFirstRowOfItsIndex() throws {
        let plans = try database.read { db in
            try QueryPlan.plans(db) {
                _ = try Row.fetchOne(db, sql: MailDatabase.nextPending, arguments: [account.rawValue])
            }
        }
        #expect(plans.count == 1)
        for plan in plans {
            #expect(plan.reads("outbox", through: "outbox_pending") && !plan.sorts && plan.steps.count == 1, "\(plan)")
        }
    }

    @Test func aLongQueueGoesOutOnceEachInTheOrderItWasQueued() async throws {
        let threads = (0..<300).map { thread("t\($0)") }
        for thread in threads { server.set(thread.id.threadID, thread) }
        try database.upsert(threads)
        for thread in threads { try queue(.archive, on: thread.id.threadID) }

        try await Outbox(accountID: account, provider: server, store: database, now: clock.next).flush()

        #expect(server.performed.map(\.threadID) == threads.map(\.id.threadID))
        #expect(try database.nextPendingIntent(for: account) == nil)
    }

    @Test func theSentIntentOfAThreadDeletedForGoodIsForgottenOnceNoFetchCanBringTheThreadBack() throws {
        try database.upsert([thread("gone", labels: [SystemLabel.trash]), thread("kept"), thread("waiting")])
        let deleted = try queue(.deleteForever, on: "gone")
        let starred = try queue(.star(true), on: "kept")
        try queue(.deleteForever, on: "waiting")
        let sent = clock.next()
        try database.markSent(deleted.id, at: sent)
        try database.markSent(starred.id, at: sent)
        #expect(try database.thread(thread("gone").id) == nil)

        // A fetch that began before the send may still land, and the intent is what deletes the thread again.
        try database.forgetSentIntentsOfGoneThreads(sentBefore: sent)
        #expect(try storedIntents() == 3)

        try database.forgetSentIntentsOfGoneThreads(sentBefore: sent.addingTimeInterval(1))
        #expect(try storedIntents() == 2, "a stored thread's sent intent waits for its fetch, an unsent one to be sent")
        #expect(try database.pendingIntents(for: account).map(\.threadID) == ["waiting"])
    }

    @Test func openingTheDatabaseForgetsTheSentIntentsOfThreadsLongGone() throws {
        try database.upsert([thread("old", labels: [SystemLabel.trash]), thread("new", labels: [SystemLabel.trash])])
        let old = try queue(.deleteForever, on: "old")
        let new = try queue(.deleteForever, on: "new")
        try database.markSent(old.id, at: Date(timeIntervalSinceNow: -2 * MailDatabase.goneThreadGrace))
        try database.markSent(new.id, at: .now)

        let reopened = try MailDatabase(url: url)

        let left = try reopened.read { db in try String.fetchAll(db, sql: "SELECT threadID FROM outbox") }
        #expect(left == ["new"])
    }

    /// The sweep is housekeeping the next open does as well. While another process holds the write lock for longer
    /// than this one waits, five seconds, it can't run, and the database still has to open: the Notification
    /// Service Extension opens it for every alert, whatever the app is in the middle of.
    @Test func theDatabaseOpensWhileAnotherProcessKeepsTheSweepFromRunning() throws {
        try database.upsert([thread("old", labels: [SystemLabel.trash])])
        let old = try queue(.deleteForever, on: "old")
        try database.markSent(old.id, at: Date(timeIntervalSinceNow: -2 * MailDatabase.goneThreadGrace))

        try database.writeUnannounced { db in
            // A write, so this transaction holds the lock from here to its end.
            try db.execute(sql: "UPDATE outbox SET origin = origin")
            _ = try MailDatabase(url: url)
        }

        #expect(try storedIntents() == 1, "left for the next open")
        _ = try MailDatabase(url: url)
        #expect(try storedIntents() == 0)
    }
}
