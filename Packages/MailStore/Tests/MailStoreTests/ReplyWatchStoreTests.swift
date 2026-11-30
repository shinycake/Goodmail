import Foundation
import MailCore
import Testing

@testable import MailStore

/// Open reply watches are kept until an answer or the reader ends them, and fall due against the stored conversation.
struct ReplyWatchStoreTests {
    private let database: MailDatabase
    private let account = Account(
        id: AccountID(rawValue: "a1"), email: "me@example.com", color: .teal, service: .gmail)
    private let own: Set<String> = ["me@example.com"]
    private let sentAt = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ReplyWatchStoreTests-\(UUID().uuidString)")
            .appending(path: "mail.sqlite")
        database = try MailDatabase(url: url)
        try database.save(account)
    }

    private func id(_ threadID: String) -> ThreadSummary.ID {
        ThreadSummary.ID(accountID: account.id, threadID: threadID)
    }

    private func store(_ threadID: String, from address: String, at date: Date) throws {
        try database.upsert([
            ThreadSummary(
                id: id(threadID), subject: "Plans", snippet: "", sender: Contact(name: nil, address: address),
                date: date, isUnread: false, messageCount: 1, labelIDs: ["SENT"])
        ])
    }

    private func waiting(_ threadID: String, dueIn hours: Double = 72) -> ReplyWatch {
        ReplyWatch(thread: id(threadID), sentAt: sentAt, state: .waiting(due: sentAt.addingTimeInterval(hours * 3600)))
    }

    @Test func watchesComeBackSoonestDueFirstAndANilEndsOne() throws {
        try database.setReplyWatches([id("late"): waiting("late", dueIn: 96), id("soon"): waiting("soon")])
        #expect(try database.replyWatches() == [waiting("soon"), waiting("late", dueIn: 96)])
        #expect(try database.nextReplyDue() == sentAt.addingTimeInterval(72 * 3600))
        try database.setReplyWatches([id("soon"): nil])
        #expect(try database.replyWatches() == [waiting("late", dueIn: 96)])
    }

    @Test func aWatchFallsDueOnceAndAnAnswerEndsIt() throws {
        try store("quiet", from: "me@example.com", at: sentAt)
        try store("answered", from: "dana@example.com", at: sentAt.addingTimeInterval(60))
        try database.setReplyWatches([id("quiet"): waiting("quiet"), id("answered"): waiting("answered")])

        let later = sentAt.addingTimeInterval(80 * 3600)
        let fellDue = try database.updateReplyWatches(in: [account.id], own: own, now: later)
        #expect(fellDue == [ReplyWatch(thread: id("quiet"), sentAt: sentAt, state: .due)])
        #expect(try database.replyWatches() == fellDue)
        #expect(try database.nextReplyDue() == nil)
        #expect(try database.updateReplyWatches(in: [account.id], own: own, now: later).isEmpty)
    }

    @Test func aWatchWhoseConversationIsntStoredStaysAsItIs() throws {
        try database.setReplyWatches([id("gone"): waiting("gone")])
        #expect(try database.updateReplyWatches(in: [account.id], own: own, now: .distantFuture).isEmpty)
        #expect(try database.replyWatches() == [waiting("gone")])
    }

    @Test func onlyTheSyncedAccountsWatchesMove() throws {
        try store("quiet", from: "me@example.com", at: sentAt)
        try database.setReplyWatches([id("quiet"): waiting("quiet")])
        #expect(try database.updateReplyWatches(in: [], own: own, now: .distantFuture).isEmpty)
        #expect(try database.replyWatches() == [waiting("quiet")])
    }

    @Test func answeredOrDismissedWatchesArentKept() throws {
        try database.setReplyWatches([id("t"): waiting("t").dismissed])
        #expect(try database.replyWatches().isEmpty)
    }

    @Test func onlyDueWatchesLeadTheInbox() async throws {
        try store("due", from: "me@example.com", at: sentAt)
        try store("waiting", from: "me@example.com", at: sentAt)
        try database.setReplyWatches([
            id("due"): ReplyWatch(thread: id("due"), sentAt: sentAt, state: .due), id("waiting"): waiting("waiting"),
        ])
        var stream = database.unansweredThreads(in: .inbox).makeAsyncIterator()
        #expect(try await stream.next()?.map(\.id) == [id("due")])
        var other = database.unansweredThreads(
            in: Mailbox(labelID: SystemLabel.inbox, accountID: AccountID(rawValue: "b"))
        )
        .makeAsyncIterator()
        #expect(try await other.next()?.isEmpty == true)
    }

    @Test func recentThreadsAreTheAccountsSinceThatTime() throws {
        try store("old", from: "me@example.com", at: sentAt.addingTimeInterval(-3600))
        try store("new", from: "me@example.com", at: sentAt)
        #expect(try database.threads(of: account.id, since: sentAt.addingTimeInterval(-60)).map(\.id) == [id("new")])
    }
}
