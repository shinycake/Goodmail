import Foundation
import Testing

@testable import MailCore

/// A sent question is watched until someone answers, and comes back once its wait is over.
struct ReplyWatchTests {
    let account = AccountID(rawValue: "a")
    let own: Set<String> = ["me@example.com"]
    let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
    var thread: ThreadSummary.ID { ThreadSummary.ID(accountID: account, threadID: "t") }

    func draft(to: [String] = ["dana@example.com"], subject: String = "Plans", threadID: String? = nil) -> Draft {
        Draft(
            accountID: account, to: to.map { Contact(name: nil, address: $0) }, subject: subject,
            body: MessageBody(plain: "Free on Friday?"), threadID: threadID)
    }

    func latest(_ id: String = "t", from: String, at: Date, subject: String = "Re: Plans") -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account, threadID: id), subject: subject, snippet: "",
            sender: Contact(name: nil, address: from), date: at, isUnread: false, messageCount: 2, labelIDs: [])
    }

    var watch: ReplyWatch {
        ReplyWatch.started(
            by: draft(), in: thread, at: sentAt, expectation: .expected, own: own, wait: .seconds(3 * 24 * 3600))!
    }

    @Test func aQuestionIsWatchedForThreeDays() {
        #expect(watch.state == .waiting(due: sentAt.addingTimeInterval(3 * 24 * 3600)))
        #expect(watch.thread == thread)
    }

    @Test(arguments: [
        (ReplyExpectation.unclear, ["dana@example.com"]),
        (.notExpected, ["dana@example.com"]),
        (.expected, ["Me@Example.com"]),
        (.expected, ["no-reply@shop.example", "do_not_reply@bank.example"]),
    ])
    func whatNobodyWillAnswerIsntWatched(expectation: ReplyExpectation, to: [String]) {
        let started = ReplyWatch.started(
            by: draft(to: to), in: thread, at: sentAt, expectation: expectation, own: own, wait: .seconds(60))
        #expect(started == nil)
    }

    @Test func itFallsDueOnceTheWaitIsOver() {
        let mine = latest(from: "me@example.com", at: sentAt)
        #expect(watch.updated(latest: mine, own: own, now: sentAt.addingTimeInterval(3600)) == watch)
        let after = watch.updated(latest: mine, own: own, now: sentAt.addingTimeInterval(4 * 24 * 3600))
        #expect(after.state == .due)
    }

    @Test func anAnswerFromSomeoneElseEndsItEvenOnceDue() {
        let due = watch.updated(
            latest: latest(from: "me@example.com", at: sentAt), own: own, now: sentAt.addingTimeInterval(9 * 24 * 3600))
        let reply = latest(from: "Dana@Example.com", at: sentAt.addingTimeInterval(60))
        #expect(due.updated(latest: reply, own: own, now: .distantFuture).state == .answered)
    }

    @Test func theReaderWritingAgainFromAnywhereReplacesIt() {
        let mine = latest(from: "me@example.com", at: sentAt.addingTimeInterval(600))
        #expect(watch.updated(latest: mine, own: own, now: sentAt).state == .replaced)
    }

    @Test func aDismissedWatchStaysDismissed() {
        let reply = latest(from: "dana@example.com", at: sentAt.addingTimeInterval(60))
        #expect(watch.dismissed.updated(latest: reply, own: own, now: .distantFuture).state == .dismissed)
    }

    @Test func aReplyLandsInItsOwnConversation() {
        let recent = [latest("t", from: "me@example.com", at: sentAt), latest("u", from: "me@example.com", at: sentAt)]
        #expect(ReplyWatch.thread(of: draft(threadID: "t"), among: recent, own: own)?.id == thread)
    }

    @Test func aNewMessageLandsInTheNewestConversationTheReaderWroteLastUnderItsSubject() {
        let recent = [
            latest("old", from: "me@example.com", at: sentAt.addingTimeInterval(-60), subject: "plans"),
            latest("new", from: "me@example.com", at: sentAt, subject: "Plans"),
            latest("theirs", from: "dana@example.com", at: sentAt.addingTimeInterval(60), subject: "Plans"),
            latest("other", from: "me@example.com", at: sentAt.addingTimeInterval(60), subject: "Lunch"),
        ]
        #expect(ReplyWatch.thread(of: draft(), among: recent, own: own)?.id.threadID == "new")
    }

    @Test func ownAddressesIncludeAliasesInLowercase() {
        let account = Account(
            id: account, email: "Me@Example.com", color: .blue, service: .gmail,
            aliases: [Contact(name: nil, address: "Work@Example.com")])
        #expect(ReplyWatch.ownAddresses([account]) == ["me@example.com", "work@example.com"])
    }
}
