import Foundation
import MailCore
import Testing

@testable import MailUI

/// A long conversation opens with a card on what came since the reader last read it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CatchUpCardTests {
    private let account = AccountID(rawValue: "a")

    struct Reader: CatchUpReader {
        let points: [CatchUp.Point]?
        func points(for new: CatchUp.NewMessages, in messages: [Message]) async -> [CatchUp.Point]? { points }
    }

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func message(_ id: String, from name: String, unread: Bool = true) -> Message {
        Message(
            id: Message.ID(accountID: account, messageID: id), threadID: "t",
            from: Contact(name: name, address: "\(name.lowercased())@example.com"), subject: "Review",
            date: start.addingTimeInterval((Double(id) ?? 0) * 60),
            labelIDs: unread ? ["UNREAD"] : [], body: MessageBody(plain: "Hi"))
    }

    private func model(
        _ messages: [Message], stored: [[Message]]? = nil, reader: (any CatchUpReader)?
    ) -> ThreadViewModel {
        ThreadViewModel(
            thread: ThreadSummary(
                id: .init(accountID: account, threadID: "t"), subject: "Review", snippet: "",
                sender: messages[0].from, date: messages.last?.date ?? .now, isUnread: true,
                messageCount: messages.count, labelIDs: []),
            mailbox: .inbox, accountEmail: "me@example.com", accountColor: .blue,
            messages: {
                AsyncThrowingStream { continuation in
                    for emission in stored ?? [messages] { continuation.yield(emission) }
                    continuation.finish()
                }
            }, load: {}, attachmentData: { _, _ in Data() }, source: { _ in Data() }, catchUpReader: reader)
    }

    private var messages: [Message] {
        [
            message("1", from: "Dana", unread: false), message("2", from: "Dana"), message("3", from: "Avi"),
            message("4", from: "Dana"),
        ]
    }

    @Test func whatTheModelSaysShowsAboveTheFirstNewMessage() async {
        let points = [CatchUp.Point(who: "Dana", said: "Moved the review to Tuesday.")]
        let model = model(messages, reader: Reader(points: points))
        await model.observe()
        guard case .summarized(let new, let shown) = model.catchUp else {
            Issue.record("no summary: \(model.catchUp)")
            return
        }
        #expect(new.first.messageID == "2")
        #expect(shown == points)
    }

    @Test func storedMessagesThatStopShortWaitForTheRest() async {
        let points = [CatchUp.Point(who: "Dana", said: "Moved the review to Tuesday.")]
        let model = model(messages, stored: [Array(messages.prefix(1)), messages], reader: Reader(points: points))
        await model.observe()
        #expect(model.catchUp.newMessages?.count == 3)
    }

    @Test func withoutAModelItSaysWhoWrote() async {
        let model = model(messages, reader: Reader(points: nil))
        await model.observe()
        #expect(model.catchUp.newMessages?.senders == ["Dana", "Avi"])
        if case .counted = model.catchUp {} else { Issue.record("not counted: \(model.catchUp)") }
        #expect(CatchUpText.senders(["Dana", "Avi"]) == "From Dana and Avi")
    }

    @Test func offOrClosedThereIsNoCard() async {
        let off = model(messages, reader: nil)
        await off.observe()
        #expect(off.catchUp == .hidden)
        let closed = model(messages, reader: Reader(points: nil))
        await closed.observe()
        closed.dismissCatchUp()
        #expect(closed.catchUp == .hidden)
    }
}
