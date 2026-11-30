import Foundation
import Testing

@testable import MailCore

/// A sent question is watched until someone answers, and comes back once its wait is over.
struct ReplyWatchTests {
    let account = AccountID(rawValue: "a")
    let own: Set<String> = ["me@example.com"]
    let sentAt = Date(timeIntervalSince1970: 1_800_000_000)

    func message(_ id: String, from: String, to: [String] = ["dana@example.com"], at: Date) -> Message {
        Message(
            id: Message.ID(accountID: account, messageID: id), threadID: "t", from: Contact(name: nil, address: from),
            to: to.map { Contact(name: nil, address: $0) }, subject: "Plans", date: at, body: MessageBody(plain: "?"))
    }

    var watch: ReplyWatch {
        ReplyWatch.started(
            by: message("m1", from: "me@example.com", at: sentAt), expectation: .expected, own: own,
            wait: ReplyWatch.defaultWait)!
    }

    @Test func aQuestionIsWatchedForThreeDays() {
        #expect(watch.state == .waiting(due: sentAt.addingTimeInterval(3 * 24 * 3600)))
        #expect(watch.thread == ThreadSummary.ID(accountID: account, threadID: "t"))
    }

    @Test(arguments: [
        (ReplyExpectation.unclear, ["dana@example.com"]),
        (.notExpected, ["dana@example.com"]),
        (.expected, ["me@example.com"]),
        (.expected, ["no-reply@shop.example", "do_not_reply@bank.example"]),
    ])
    func whatNobodyWillAnswerIsntWatched(expectation: ReplyExpectation, to: [String]) {
        let sent = message("m1", from: "me@example.com", to: to, at: sentAt)
        #expect(ReplyWatch.started(by: sent, expectation: expectation, own: own, wait: .seconds(60)) == nil)
    }

    @Test func itFallsDueOnceTheWaitIsOver() {
        let before = watch.updated(conversation: [], own: own, now: sentAt.addingTimeInterval(3600))
        #expect(before == watch)
        let after = watch.updated(conversation: [], own: own, now: sentAt.addingTimeInterval(4 * 24 * 3600))
        #expect(after.state == .due)
    }

    @Test func anAnswerFromSomeoneElseEndsIt() {
        let reply = message("m2", from: "Dana@Example.com", at: sentAt.addingTimeInterval(60))
        let mine = message("m3", from: "me@example.com", at: sentAt.addingTimeInterval(120))
        #expect(watch.updated(conversation: [mine], own: own, now: sentAt).state == watch.state)
        let due = watch.updated(conversation: [], own: own, now: sentAt.addingTimeInterval(9 * 24 * 3600))
        #expect(due.updated(conversation: [reply], own: own, now: .distantFuture).state == .answered)
    }

    @Test func aDismissedWatchStaysDismissed() {
        let reply = message("m2", from: "dana@example.com", at: sentAt.addingTimeInterval(60))
        #expect(watch.dismissed.updated(conversation: [reply], own: own, now: .distantFuture).state == .dismissed)
    }
}
