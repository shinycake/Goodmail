import Foundation
import MailCore
import Testing

@testable import MailUI

/// Threads' labels in memory, changed by the actions queued on them.
final class LabelStore: MailCommands.Store, @unchecked Sendable {
    var labels: [String: Set<String>]
    var queued: [OutboxIntent] = []

    init(_ labels: [String: Set<String>]) { self.labels = labels }

    func enqueue(_ intents: [OutboxIntent], account: AccountID) throws -> [String: Set<String>] {
        var before: [String: Set<String>] = [:]
        for intent in intents {
            guard let current = labels[intent.threadID] else { continue }
            before[intent.threadID] = before[intent.threadID] ?? current
            switch intent.action.outcome(for: current) {
            case .labeled(let after): labels[intent.threadID] = after
            case .deleted: labels[intent.threadID] = nil
            }
            queued.append(intent)
        }
        return before
    }

    func nextPendingIntent(for account: AccountID) throws -> OutboxIntent? { queued.first }
    func markSent(_ id: OutboxIntent.ID, at date: Date) throws {}
    func removeIntent(_ id: OutboxIntent.ID) throws {}
    func enqueue(_ message: OutgoingMessage) throws {}
    func cancel(_ id: Draft.ID) throws -> OutgoingMessage? { nil }
    func dueMessages(for account: AccountID, by date: Date) throws -> [OutgoingMessage] { [] }
    func uploadingMessages(for account: AccountID) throws -> [OutgoingMessage] { [] }
    func update(_ id: Draft.ID, from expected: OutgoingMessage.Delivery, to message: OutgoingMessage?) throws -> Bool {
        false
    }
    func requeue(_ id: Draft.ID, as purpose: OutgoingMessage.Purpose, at date: Date) throws -> OutgoingMessage? {
        nil
    }
    func remove(_ id: Draft.ID) throws {}
    func enqueueSave(_ message: OutgoingMessage) throws {}
    func finish(_ message: OutgoingMessage) throws -> Bool { false }
    func savedCopy(of draft: Draft.ID) throws -> Message.ID? { nil }
    func setSavedCopy(_ copy: Message.ID?, of draft: Draft.ID) throws {}
    func sender(for account: AccountID) throws -> Contact { Contact(name: nil, address: "") }
    func snoozes(of threads: [ThreadSummary.ID]) throws -> [ThreadSummary.ID: SnoozeState] { [:] }
    func setSnoozes(_ snoozes: [ThreadSummary.ID: SnoozeState?]) throws {}
    func dueSnoozes(by date: Date) throws -> [ThreadSummary.ID] { [] }
    func nextWakeDate() throws -> Date? { nil }
    func pruneSnoozes(at date: Date) throws {}
    func pins(among threads: [ThreadSummary.ID]) throws -> Set<ThreadSummary.ID> { [] }
    func setPins(_ pins: [ThreadSummary.ID: Bool]) throws {}
    func add(_ event: AddedEvent, to thread: ThreadSummary.ID, now: Date) throws {}
}

// They follow the store's streams, so one that never finishes fails the test instead of hanging the run.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MoveViewModelTests {
    private let work = AccountID(rawValue: "work")
    private let home = AccountID(rawValue: "home")
    private let labels = [
        MailLabel(id: "INBOX", name: "INBOX", kind: .system),
        MailLabel(id: "Label_1", name: "Clients", kind: .user, color: "#16a765"),
        MailLabel(id: "Label_2", name: "Receipts", kind: .user),
        MailLabel(id: "Label_3", name: "Old", kind: .user, isHidden: true),
    ]

    private func id(_ thread: String, in account: AccountID? = nil) -> ThreadSummary.ID {
        ThreadSummary.ID(accountID: account ?? work, threadID: thread)
    }

    private func model(
        _ threads: [ThreadSummary.ID], from mailbox: Mailbox, actions: MailActions? = nil
    ) -> MoveViewModel {
        MoveViewModel(threads: threads, from: mailbox, labels: labels, actions: actions)
    }

    @Test func placesComeFirstThenVisibleUserLabelsWithTheirColors() {
        let model = model([id("t")], from: .inbox)
        #expect(model.places.map(\.destination) == [.archive, .spam, .trash], "not the Inbox it is already in")
        #expect(model.labels.map(\.name) == ["Clients", "Receipts"])
        #expect(model.labels.first?.color == "#16a765")
    }

    @Test func theLabelBeingReadIsNotOffered() {
        let model = model([id("t")], from: Mailbox(labelID: "Label_1", accountID: work))
        #expect(model.places.map(\.destination) == [.inbox, .archive, .spam, .trash])
        #expect(model.labels.map(\.destination) == [.label("Label_2")])
        #expect(self.model([id("t")], from: .allMail).places.count == 4)
    }

    @Test func suggestionsAreOfferedLabelsInTheirOrderAndNothingElse() {
        let suggested = ["Label_2", "Label_3", "INBOX", "Gone", "Label_1"]
        let fromInbox = MoveViewModel(
            threads: [id("t")], from: .inbox, labels: labels, suggested: suggested, actions: nil)
        #expect(fromInbox.suggested.map(\.destination) == [.label("Label_2"), .label("Label_1")])
        let fromClients = MoveViewModel(
            threads: [id("t")], from: Mailbox(labelID: "Label_1", accountID: work), labels: labels,
            suggested: suggested, actions: nil)
        #expect(fromClients.suggested.map(\.destination) == [.label("Label_2")], "not the label being read")
    }

    @Test func threadsFromSeveralAccountsGetNoLabels() {
        let model = model([id("a", in: work), id("b", in: home)], from: .inbox)
        #expect(model.labels.isEmpty, "each account has its own labels")
        #expect(model.places.count == 3)
    }

    @Test func movingAppliesOneChangeWithAToastThatUndoesIt() async throws {
        let store = LabelStore(["t1": ["INBOX", "Label_2"], "t2": ["INBOX"]])
        let actions = MailActions(commands: MailCommands(store: store, replay: { _ in }), toastDuration: .seconds(60))
        let model = model([id("t1"), id("t2")], from: .inbox, actions: actions)

        model.move(to: try #require(model.labels.first))
        await actions.settled()
        #expect(store.labels == ["t1": ["Label_2", "Label_1"], "t2": ["Label_1"]])
        #expect(store.queued.map(\.action) == Array(repeating: .move(to: .label("Label_1"), from: .inbox), count: 2))
        #expect(actions.toast?.message == "2 threads moved to Clients")

        actions.undoLast()
        await actions.settled()
        #expect(store.labels == ["t1": ["INBOX", "Label_2"], "t2": ["INBOX"]])
        #expect(actions.toast == nil)
    }

    @Test func movingFromALabelTakesItAway() async throws {
        let store = LabelStore(["t": ["INBOX", "Label_1"]])
        let actions = MailActions(commands: MailCommands(store: store, replay: { _ in }), toastDuration: .seconds(60))
        let model = model([id("t")], from: Mailbox(labelID: "Label_1", accountID: work), actions: actions)

        model.move(to: try #require(model.places.first { $0.destination == .archive }))
        await actions.settled()
        #expect(store.labels["t"] == [])
        #expect(actions.toast?.message == "Moved to Archive")
    }

    @Test func listsAndTheReaderAskToMoveFromTheirMailbox() async {
        let label = Mailbox(labelID: "Label_1", accountID: work)
        var routes: [Route] = []
        let list = MailboxViewModel(
            mailbox: label, accounts: [], source: .flat(.whole { AsyncThrowingStream { $0.finish() } }), refresh: {},
            navigate: { routes.append($0) })
        list.open(id("t"))
        list.move([id("t")])
        #expect(routes == [.thread(id("t"), in: label), .move([id("t")], from: label)])
    }

    @Test func theReaderAsksToMoveFromWhereItIsRead() {
        let thread = ThreadSummary(
            id: id("t"), subject: "Plan", snippet: "", sender: Contact(name: nil, address: "a@example.com"),
            date: .now, isUnread: false, messageCount: 1, labelIDs: ["Label_1"])
        var routes: [Route] = []
        let model = ThreadViewModel(
            thread: thread, mailbox: Mailbox(labelID: "Label_1", accountID: work), accountEmail: "me@example.com",
            accountColor: .blue, messages: { AsyncThrowingStream { $0.finish() } }, load: {},
            attachmentData: { _, _ in Data() }, source: { _ in Data() }, navigate: { routes.append($0) })
        model.move()
        #expect(routes == [.move([id("t")], from: Mailbox(labelID: "Label_1", accountID: work))])
    }

    @Test(arguments: [(Mailbox.inbox, false), (Mailbox.trash, true)])
    func theReaderDeletesForeverOnlyWhenOpenedFromTrash(mailbox: Mailbox, deletesForever: Bool) {
        // A reply that came in to a trashed thread puts it in the Inbox, still carrying Trash for the rest.
        let thread = ThreadSummary(
            id: id("t"), subject: "Plan", snippet: "", sender: Contact(name: nil, address: "a@example.com"),
            date: .now, isUnread: false, messageCount: 2, labelIDs: ["INBOX", "TRASH"])
        let model = ThreadViewModel(
            thread: thread, mailbox: mailbox, accountEmail: "me@example.com", accountColor: .blue,
            messages: { AsyncThrowingStream { $0.finish() } }, load: {}, attachmentData: { _, _ in Data() },
            source: { _ in Data() })
        #expect(model.isInTrash == deletesForever)
    }
}
