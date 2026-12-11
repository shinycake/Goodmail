import Foundation
import MailCore
import Testing

@testable import MailUI

/// Doing a suggestion from its review: the action goes to the conversations the reader kept checked, all of them are
/// put aside, and Unsubscribe leaves the list the way a conversation's own Unsubscribe does.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct InboxSuggestionActTests {
    private let account = Account(id: AccountID(rawValue: "a1"), email: "me@example.com", color: .teal, service: .gmail)
    private let day = Date(timeIntervalSince1970: 1_800_000_000)

    private final class Calls {
        var putAside: [[ThreadSummary.ID]] = []
        var asked: [Unsubscribe] = []
        var opened: [URL] = []
    }

    private func thread(_ id: String, daysAgo: Double) -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account.id, threadID: id), subject: "News", snippet: "",
            sender: Contact(name: "News", address: "news@list.example"),
            date: day.addingTimeInterval(-daysAgo * 86400), isUnread: false, messageCount: 1,
            labelIDs: [SystemLabel.inbox])
    }

    private func message(in thread: String, from address: String, leave: String) -> Message {
        Message(
            id: Message.ID(accountID: account.id, messageID: "m-\(thread)-\(address)"), threadID: thread,
            from: Contact(name: "News", address: address), subject: "News", date: day,
            body: MessageBody(plain: "Hello"), unsubscribe: .page(URL(string: "https://list.example/\(leave)")!))
    }

    private func inbox(
        _ calls: Calls, outcome: Result<ListUnsubscriber.Outcome, any Error>, messages: [String: [Message]]
    ) -> (MailboxViewModel, MailActions) {
        let store = LabelStore(["a": [SystemLabel.inbox], "b": [SystemLabel.inbox]])
        let actions = MailActions(commands: MailCommands(store: store, replay: { _ in }), toastDuration: .seconds(60))
        let lists = UnsubscribedLists(
            defaults: UserDefaults(suiteName: "InboxSuggestionActTests-\(UUID().uuidString)")!)
        let feed = InboxSuggestionsFeed(
            suggestions: { AsyncThrowingStream { $0.finish() } },
            putAside: { calls.putAside.append($0.map(\.id)) },
            messages: { messages[$0.threadID] ?? [] },
            unsubscribe: { unsubscribe, _ in
                calls.asked.append(unsubscribe)
                return try outcome.get()
            },
            openURL: { calls.opened.append($0) }, lists: lists)
        let viewModel = MailboxViewModel(
            accounts: [account], source: .flat(.whole({ AsyncThrowingStream { $0.finish() } })), suggestions: feed,
            refresh: {}, actions: actions)
        return (viewModel, actions)
    }

    private func pile(_ threads: [ThreadSummary]) -> InboxSuggestion {
        InboxSuggestion(
            kind: .sender("news@list.example"), members: threads, chooser: .rules, canUnsubscribe: true)
    }

    @Test func unsubscribingAsksTheNewestListTheReaderDidntSend() async {
        let calls = Calls()
        let older = thread("a", daysAgo: 3)
        let newer = thread("b", daysAgo: 1)
        let (viewModel, _) = inbox(
            calls, outcome: .success(.openPage(URL(string: "https://list.example/finish")!)),
            messages: [
                "a": [message(in: "a", from: "news@list.example", leave: "older")],
                "b": [
                    message(in: "b", from: "news@list.example", leave: "newer"),
                    message(in: "b", from: "me@example.com", leave: "mine"),
                ],
            ])
        viewModel.act(.unsubscribeAndArchive, on: pile([older, newer]), including: [older.id, newer.id])
        await viewModel.leavingList?.value

        #expect(calls.asked == [.page(URL(string: "https://list.example/newer")!)])
        #expect(calls.opened == [URL(string: "https://list.example/finish")!])
        #expect(calls.putAside == [[older.id, newer.id]])
    }

    @Test func aFailedUnsubscribeSaysSo() async {
        struct Refused: Error {}
        let calls = Calls()
        let only = thread("a", daysAgo: 2)
        let (viewModel, actions) = inbox(
            calls, outcome: .failure(Refused()),
            messages: ["a": [message(in: "a", from: "news@list.example", leave: "leave")]])
        viewModel.act(.unsubscribeAndArchive, on: pile([only]), including: [only.id])
        await viewModel.leavingList?.value
        await actions.settled()

        // The notice waits behind the archive's Undo, or shows on its own once that went.
        let notice: String? =
            switch actions.toast?.kind {
            case .confirmation(_, let after): after
            case .notice: actions.toast?.message
            case nil: nil
            }
        #expect(notice == "Couldn’t unsubscribe from News.")
    }

    @Test func onlyTheCheckedAreTakenButAllArePutAside() async {
        let calls = Calls()
        let kept = thread("a", daysAgo: 2)
        let taken = thread("b", daysAgo: 2)
        let (viewModel, actions) = inbox(calls, outcome: .success(.done), messages: [:])
        viewModel.act(.archive, on: pile([kept, taken]), including: [taken.id])
        await actions.settled()

        #expect(calls.asked.isEmpty)
        #expect(calls.putAside == [[kept.id, taken.id]])
        #expect(actions.toast != nil)
    }

    @Test func theShelfSaysThereIsNothingToClearOnceTheStoreAnswersNone() async {
        let listed = thread("a", daysAgo: 0)
        let viewModel = MailboxViewModel(
            accounts: [account],
            source: .flat(
                .whole({
                    AsyncThrowingStream {
                        $0.yield([listed])
                        $0.finish()
                    }
                })),
            suggestions: InboxSuggestionsFeed(
                suggestions: {
                    AsyncThrowingStream {
                        $0.yield([])
                        $0.finish()
                    }
                }, putAside: { _ in }, messages: { _ in [] }, unsubscribe: { _, _ in .done }, openURL: { _ in }),
            refresh: {})
        #expect(viewModel.shelf == .hidden, "nothing shows before the store answers")
        await viewModel.observe()
        #expect(viewModel.shelf == .clear)
    }
}
