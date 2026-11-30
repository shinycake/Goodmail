import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// Open reply watches are kept until an answer or the reader ends them, and fall due against the stored conversation.
struct ReplyWatchStoreTests {
    private let database: MailDatabase
    private let account = Account(
        id: AccountID(rawValue: "a1"), email: "me@example.com", color: .teal, service: .gmail)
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

    private func store(
        _ threadID: String, from address: String = "me@example.com", at date: Date? = nil,
        labels: Set<String> = [SystemLabel.sent]
    ) throws {
        try database.upsert([
            ThreadSummary(
                id: id(threadID), subject: "Plans", snippet: "", sender: Contact(name: nil, address: address),
                date: date ?? sentAt, isUnread: false, messageCount: 1, labelIDs: labels)
        ])
    }

    private func waiting(_ threadID: String, dueIn hours: Double = 72) -> ReplyWatch {
        ReplyWatch(thread: id(threadID), sentAt: sentAt, state: .waiting(due: sentAt.addingTimeInterval(hours * 3600)))
    }

    private func due(_ threadID: String) -> ReplyWatch {
        ReplyWatch(thread: id(threadID), sentAt: sentAt, state: .due)
    }

    private func unanswered(in mailbox: Mailbox = .inbox) async throws -> [String]? {
        var stream = database.unansweredThreads(in: mailbox).makeAsyncIterator()
        return try await stream.next()?.map(\.id.threadID)
    }

    @Test func watchesComeBackSoonestDueFirstAndEndingOneTakesItAway() throws {
        try store("late")
        try store("soon")
        try database.startReplyWatches([waiting("late", dueIn: 96), waiting("soon")])
        #expect(try database.replyWatches() == [waiting("soon"), waiting("late", dueIn: 96)])
        #expect(try database.nextReplyDue() == sentAt.addingTimeInterval(72 * 3600))
        try database.endReplyWatches([id("soon")])
        #expect(try database.replyWatches() == [waiting("late", dueIn: 96)])
        try database.endAllReplyWatches()
        #expect(try database.replyWatches().isEmpty)
    }

    @Test func aWatchAlreadyPastDueDoesntAskForAWake() throws {
        try store("late")
        try database.startReplyWatches([waiting("late")])
        #expect(try database.nextReplyDue(after: sentAt.addingTimeInterval(100 * 3600)) == nil)
    }

    @Test func aWatchFallsDueOnceAndAnAnswerEndsIt() throws {
        try store("quiet")
        try store("answered", from: "dana@example.com", at: sentAt.addingTimeInterval(60))
        try database.startReplyWatches([waiting("quiet"), waiting("answered")])

        let later = sentAt.addingTimeInterval(80 * 3600)
        let fellDue = try database.updateReplyWatches(in: [account.id], now: later)
        #expect(fellDue == [due("quiet")])
        #expect(try database.replyWatches() == fellDue)
        #expect(try database.nextReplyDue() == nil)
        #expect(try database.updateReplyWatches(in: [account.id], now: later).isEmpty)
    }

    @Test func removingTheConversationTakesItsWatch() throws {
        try store("gone")
        try database.startReplyWatches([waiting("gone")])
        try database.write { db in try db.execute(sql: "DELETE FROM thread WHERE id = 'gone'") }
        #expect(try database.replyWatches().isEmpty)
        #expect(try database.nextReplyDue() == nil)
    }

    @Test(arguments: [SystemLabel.trash, SystemLabel.spam])
    func aConversationInTrashOrSpamLeavesTheInboxAndEndsItsWatch(label: String) async throws {
        try store("thrown", labels: [SystemLabel.sent, label])
        try database.startReplyWatches([due("thrown")])
        #expect(try await unanswered() == [])
        try database.updateReplyWatches(in: [account.id], now: sentAt)
        #expect(try database.replyWatches().isEmpty)
    }

    @Test func onlyTheSyncedAccountsWatchesMove() throws {
        try store("quiet")
        try database.startReplyWatches([waiting("quiet")])
        #expect(try database.updateReplyWatches(in: [], now: .distantFuture).isEmpty)
        #expect(try database.replyWatches() == [waiting("quiet")])
    }

    @Test func onlyDueWatchesOfTheMailboxsAccountsLeadTheInbox() async throws {
        try store("due")
        try store("waiting")
        try database.startReplyWatches([due("due"), waiting("waiting")])
        #expect(try await unanswered() == ["due"])
        #expect(
            try await unanswered(in: Mailbox(labelID: SystemLabel.inbox, accountID: AccountID(rawValue: "b"))) == [])
    }

    @Test func recentThreadsAreTheAccountsSinceThatTime() throws {
        try store("old", at: sentAt.addingTimeInterval(-3600))
        try store("new")
        #expect(try database.threads(of: account.id, since: sentAt.addingTimeInterval(-60)).map(\.id) == [id("new")])
    }
}
