import Foundation
import MailCore
import Testing

@testable import MailUI

/// Sent questions nobody answered lead the Inbox, under the pins and the threads back from snooze, wherever their
/// messages are, until the reader dismisses them.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NoReplyRemindersTests {
    private let account = Account(id: AccountID(rawValue: "a"), email: "me@example.com", color: .teal, service: .gmail)
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()
    /// Wednesday, 21 October 2026, 15:00 UTC.
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 15))! }

    private func thread(_ id: String, hoursAgo: Double, labels: Set<String> = [SystemLabel.inbox]) -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account.id, threadID: id), subject: "", snippet: "",
            sender: Contact(name: nil, address: "me@example.com"), date: now.addingTimeInterval(-hoursAgo * 3600),
            isUnread: false, messageCount: 1, labelIDs: labels)
    }

    private func once<Value: Sendable>(_ value: Value) -> () -> AsyncThrowingStream<Value, any Error> {
        {
            AsyncThrowingStream {
                $0.yield(value)
                $0.finish()
            }
        }
    }

    private func inbox(
        listing: [ThreadSummary], unanswered: [ThreadSummary], pins: Set<ThreadSummary.ID> = [],
        dismiss: @escaping ([ThreadSummary.ID]) -> Void = { _ in }
    ) -> MailboxViewModel {
        MailboxViewModel(
            accounts: [account], source: .flat(.whole(once(listing))), pins: once(pins),
            noReply: NoReplyReminders(threads: once(unanswered), dismiss: dismiss), refresh: {},
            now: { [now] in now }, calendar: calendar)
    }

    @Test func theyLeadTheInboxEvenWhenItDoesntListThem() async {
        let listed = thread("listed", hoursAgo: 6)
        let asked = thread("asked", hoursAgo: 80)
        let sentOnly = thread("sent", hoursAgo: 90, labels: [SystemLabel.sent])
        let viewModel = inbox(listing: [listed, asked], unanswered: [asked, sentOnly])
        await viewModel.observe()

        #expect(viewModel.sections.map(\.id) == [.noReplyYet, .time(.thisMorning)])
        #expect(viewModel.sections.map { $0.threads.map(\.id.threadID) } == [["asked", "sent"], ["listed"]])
        #expect(viewModel.awaitsReply(sentOnly.id))
        #expect(!viewModel.awaitsReply(listed.id))
    }

    @Test func aPinnedOneStaysPinned() async {
        let asked = thread("asked", hoursAgo: 80, labels: [SystemLabel.sent])
        let viewModel = inbox(listing: [], unanswered: [asked], pins: [asked.id])
        await viewModel.observe()

        #expect(viewModel.sections.map(\.id) == [.pinned])
        #expect(viewModel.sections.first?.threads == [asked])
    }

    @Test func dismissingHandsTheThreadsOn() {
        var dismissed: [ThreadSummary.ID] = []
        let viewModel = inbox(listing: [], unanswered: []) { dismissed += $0 }
        let id = thread("asked", hoursAgo: 80).id
        viewModel.dismissReminders([id])
        #expect(dismissed == [id])
    }

    @Test func theMenuOffersDismissOnlyForAReminder() {
        let asked = thread("asked", hoursAgo: 80, labels: [SystemLabel.sent])
        let reminded = ThreadMenu(
            thread: asked, in: .inbox, reach: .actions(pinned: false), opensWindows: false, awaitsReply: true)
        let plain = ThreadMenu(thread: asked, in: .inbox, reach: .actions(pinned: false), opensWindows: false)
        #expect(reminded.sections.joined().contains(.dismissReminder))
        #expect(!plain.sections.joined().contains(.dismissReminder))
    }
}
