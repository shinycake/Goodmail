import Foundation
import MailCore
import MailStore
import Testing
import UserNotifications

@testable import MailNotifications

struct NewMailAlertTests {
    private let account = Account(id: AccountID(rawValue: "a1"), email: "me@example.com", color: .teal, service: .gmail)

    private func thread(subject: String = "Lunch?") -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account.id, threadID: "t1"), subject: subject, snippet: "Tomorrow at one",
            sender: Contact(name: "Dana Levi", address: "dana@example.com"), date: .now, isUnread: true,
            messageCount: 1, labelIDs: [SystemLabel.inbox])
    }

    @Test func theAlertShowsTheSenderSubjectAndPreviewStackedByAccount() {
        let content = NewMailAlert.content(for: thread(), in: account)
        #expect(content.title == "Dana Levi")
        #expect(content.subtitle == "Lunch?")
        #expect(content.body == "Tomorrow at one")
        #expect(content.threadIdentifier == "a1")
        #expect(content.categoryIdentifier == NewMailAlert.categoryID)
    }

    private func push() -> UNNotificationContent {
        let push = UNMutableNotificationContent()
        push.body = "New mail"
        push.sound = .default
        return push
    }

    @Test func withoutTheFilteringEntitlementAPlaceholderKeepsThePushTextButMakesNoSoundAndStacksApart() {
        let placeholder = NewMailSilence.quiet.content(for: push())
        #expect(placeholder.body == "New mail")
        #expect(placeholder.sound == nil)
        #expect(placeholder.interruptionLevel == .passive)
        #expect(placeholder.threadIdentifier != NewMailAlert.content(for: thread(), in: account).threadIdentifier)
        #expect(NewMailAlert.thread(in: placeholder.userInfo) == nil)
    }

    @Test func withTheFilteringEntitlementNothingShows() {
        let silence = NewMailSilence.filtered.content(for: push())
        #expect(silence.title.isEmpty && silence.subtitle.isEmpty && silence.body.isEmpty)
        #expect(silence.sound == nil)
    }

    @Test(arguments: [(true, NewMailSilence.filtered), (false, .quiet), (nil, .quiet)] as [(Bool?, NewMailSilence)])
    func theExtensionFiltersOnlyWhenItsInfoPlistSaysItWasSignedToFilter(signed: Bool?, silence: NewMailSilence) {
        let info: [String: Any] = signed.map { [NewMailSilence.infoKey: $0] } ?? [:]
        #expect(NewMailSilence(info: info) == silence)
        #expect(NewMailSilence(info: nil) == .quiet)
    }

    @Test func aCodePastTheSnippetPreviewsInItsPlace() throws {
        let code = try #require(OneTimeCode(in: "Use this code to sign in: 482913"))
        #expect(NewMailAlert.content(for: NewMail(thread: thread(), code: code), in: account).body == code.passage)
        #expect(NewMailAlert.content(for: NewMail(thread: thread()), in: account).body == "Tomorrow at one")
    }

    /// The Mac's AutoFill doesn't read codes from alerts, so an alert with a code offers to copy it.
    @Test func anAlertWithACodeOffersToCopyIt() throws {
        let code = try #require(OneTimeCode(in: "Use this code to sign in: 482913"))
        let alert = NewMailAlert.content(for: NewMail(thread: thread(), code: code), in: account)
        #expect(alert.categoryIdentifier == NewMailAlert.codeCategoryID)
        #expect(NewMailAlert.code(in: alert.userInfo) == "482913")
        #expect(NewMailAlert.thread(in: alert.userInfo) == thread().id)

        let plain = NewMailAlert.content(for: NewMail(thread: thread()), in: account)
        #expect(plain.categoryIdentifier == NewMailAlert.categoryID)
        #expect(NewMailAlert.code(in: plain.userInfo) == nil)
    }

    /// Known without reading the body, so even the alert handed over before any lookup ends offers it.
    @Test(arguments: [
        ("Acme", "Hi Idan, your code is 482913. It expires soon."),
        ("482913 is your Acme code", "Hi Idan, someone asked to sign in."),
    ])
    func aCodeTheSubjectOrSnippetShowsIsOfferedWithTheSnippet(subject: String, snippet: String) {
        let mail = ThreadSummary(
            id: thread().id, subject: subject, snippet: snippet, sender: thread().sender, date: .now,
            isUnread: true, messageCount: 1, labelIDs: [SystemLabel.inbox])
        let alert = NewMailAlert.content(for: mail, in: account)
        #expect(alert.body == snippet)
        #expect(alert.categoryIdentifier == NewMailAlert.codeCategoryID)
        #expect(NewMailAlert.code(in: alert.userInfo) == "482913")
    }

    @Test func copyComesFirstAmongACodeAlertsActions() throws {
        let categories = Dictionary(uniqueKeysWithValues: NewMailAlert.categories.map { ($0.identifier, $0) })
        let withCode = try #require(categories[NewMailAlert.codeCategoryID])
        let plain = try #require(categories[NewMailAlert.categoryID])
        #expect(withCode.actions.map(\.identifier) == ["copyCode"] + plain.actions.map(\.identifier))
    }

    /// An alert that takes the place of the plain one its thread already shows must not announce the mail twice.
    @Test func anAlertThatReplacesItsThreadsPlainOneIsQuiet() {
        let plain = NewMailAlert.content(for: thread(), in: account)
        let quiet = NewMailAlert.replacement(plain)
        #expect(quiet.sound == nil)
        #expect(quiet.interruptionLevel == .passive)
        #expect(quiet.title == plain.title)
        #expect(quiet.body == plain.body)
        #expect(quiet.threadIdentifier == plain.threadIdentifier)
        #expect(NewMailAlert.thread(in: quiet.userInfo) == thread().id)
        #expect(plain.sound != nil, "the first one still announces it")
    }

    @Test func mailWithoutASubjectSaysSo() {
        #expect(NewMailAlert.content(for: thread(subject: ""), in: account).subtitle == "No Subject")
    }

    @Test func aTapNamesTheThreadItAlertedFor() {
        let content = NewMailAlert.content(for: thread(), in: account)
        #expect(NewMailAlert.thread(in: content.userInfo) == ThreadSummary.ID(accountID: account.id, threadID: "t1"))
        #expect(NewMailAlert.thread(in: ["account": "me@example.com", "historyId": "9"]) == nil)
    }

    @Test func theActionsPutTrashLastAsDestructive() {
        let actions = NewMailAlert.category.actions
        #expect(actions.map(\.identifier) == NewMailAlert.Action.allCases.filter { $0 != .copyCode }.map(\.rawValue))
        #expect(actions.last?.options.contains(.destructive) == true)
    }
}

struct NewMailFetchTests {
    private let database: MailDatabase
    private let account = Account(id: AccountID(rawValue: "a1"), email: "Me@Example.com", color: .teal, service: .gmail)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "NewMailFetchTests-\(UUID().uuidString)").appending(path: "mail.sqlite")
        database = try MailDatabase(url: url)
        try database.save(account)
        try database.apply(StoreChanges(accountID: account.id, progress: .current(cursor: "1")))
    }

    private func fetch(_ provider: ChangedThreads) -> NewMailFetch {
        NewMailFetch(database: database, provider: { _ in provider }, now: { [now] in now })
    }

    private func thread(_ id: String, unread: Bool = true, subject: String? = nil, snippet: String = "")
        -> ThreadSummary
    {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account.id, threadID: id), subject: subject ?? id, snippet: snippet,
            sender: Contact(name: nil, address: "dana@example.com"), date: now, isUnread: unread, messageCount: 1,
            labelIDs: [SystemLabel.inbox])
    }

    /// The threads a fetch claimed, newest first: none when nothing alerts.
    private func claimed(_ outcome: NewMailFetch.Outcome) -> [ThreadSummary] {
        switch outcome {
        case .alerts(let claim): [claim.newest] + claim.others
        case .nothingNew: []
        }
    }

    @Test func newMailAlertsOnceAndIsStored() async throws {
        let provider = ChangedThreads([thread("t1")])
        let first = try await fetch(provider).run(.address("me@example.com"))
        #expect(claimed(first) == [thread("t1")])
        #expect(claimed(try await fetch(provider).run(.address("me@example.com"))).isEmpty)
    }

    @Test func theClaimNamesTheNewestThreadAndTheOthersAfterIt() async throws {
        var older = thread("t1")
        older.date = now.addingTimeInterval(-60)
        let outcome = try await fetch(ChangedThreads([older, thread("t2")])).run(.address(account.email))
        guard case .alerts(let claim) = outcome else {
            Issue.record("Expected both threads to alert")
            return
        }
        #expect(claim.newest == thread("t2"))
        #expect(claim.others == [older])
        #expect(claim.account == account)
    }

    /// The fetch ends with the claim: the code is read from the body afterwards, by whoever delivers the alert.
    @Test func aCodeTheSubjectNamesButTheSnippetCutsOffIsReadFromTheBody() async throws {
        let signIn = thread("t1", subject: "Your Acme sign-in code", snippet: "Hi Idan, someone asked to sign in. Use")
        let provider = ChangedThreads([signIn], body: "Hi Idan, someone asked to sign in. Use this code: 482913")
        let claim = try #require(NewMailFetch.Claim(threads: [signIn], account: account, provider: provider))
        #expect(await claim.code(in: signIn) == OneTimeCode(in: "Use this code: 482913"))
    }

    @Test(arguments: [
        // The snippet already gives the code, so iOS reads it from there.
        ("Your Acme sign-in code", "Your code is 482913"),
        // Nothing names a code.
        ("Lunch?", "Tomorrow at one"),
    ])
    func otherMailAlertsWithItsSnippet(subject: String, snippet: String) async throws {
        let mail = thread("t1", subject: subject, snippet: snippet)
        let provider = ChangedThreads([mail], body: "Your code is 777111")
        let claim = try #require(NewMailFetch.Claim(threads: [mail], account: account, provider: provider))
        #expect(await claim.code(in: mail) == nil)
    }

    @Test func mailTheAppStoredBeforeItsPushCameStillAlerts() async throws {
        try database.apply(StoreChanges(accountID: account.id, upserts: [thread("t1")]))

        let outcome = try await fetch(ChangedThreads([])).run(.address(account.email))
        #expect(claimed(outcome) == [thread("t1")])
    }

    @Test func aReadChangeAlertsForNothing() async throws {
        let outcome = try await fetch(ChangedThreads([thread("t1", unread: false)])).run(.address(account.email))
        #expect(claimed(outcome).isEmpty)
    }

    @Test func turningAlertsOffSilencesThem() async throws {
        try database.setNotificationLevel(.off, for: account.id, now: now)
        #expect(claimed(try await fetch(ChangedThreads([thread("t1")])).run(.address(account.email))).isEmpty)
    }

    @Test func anOutlookPushNamesTheAccountByID() async throws {
        #expect(NewMailFetch.target(in: ["accountID": "a1"]) == .account(AccountID(rawValue: "a1")))
        #expect(NewMailFetch.target(in: ["account": "me@example.com"]) == .address("me@example.com"))
        #expect(NewMailFetch.target(in: ["aps": [:]]) == nil)
        let first = try await fetch(ChangedThreads([thread("t1")])).run(.account(account.id))
        #expect(claimed(first) == [thread("t1")])
    }

    @Test func anAddressNotOnTheDeviceIsAnError() async throws {
        await #expect(throws: NewMailFetch.Failure.unknownAccount) {
            try await fetch(ChangedThreads([])).run(.address("someone@example.com"))
        }
    }
}

/// A provider whose every change set holds `threads`, each with one message whose body is `body`.
struct ChangedThreads: MailProvider, DirectSending {
    let threads: [ThreadSummary]
    let body: String

    init(_ threads: [ThreadSummary], body: String = "") {
        self.threads = threads
        self.body = body
    }

    func changes(since cursor: String) async throws -> ChangeSet {
        ChangeSet(threadIDs: Set(threads.map(\.id.threadID)), cursor: "2")
    }
    func threads(withIDs ids: [String]) async throws -> ThreadFetch { ThreadFetch(found: threads, missing: []) }

    func labels() async throws -> [MailLabel] { [] }
    func currentCursor() async throws -> String { "2" }
    func threads(matching query: ThreadQuery, pageToken: String?) async throws -> ThreadPage {
        ThreadPage(threads: [], nextPageToken: nil)
    }
    func messages(inThread threadID: String) async throws -> [Message] {
        let id = Message.ID(accountID: AccountID(rawValue: "a1"), messageID: threadID)
        return [
            Message(
                id: id, threadID: threadID, from: Contact(name: nil, address: "dana@example.com"), subject: "",
                date: .now, body: MessageBody(plain: body))
        ]
    }
    func data(for attachment: MailCore.Attachment, in message: Message.ID) async throws -> Data { Data() }
    func source(of message: Message.ID) async throws -> Data { Data() }
    func perform(_ action: ThreadAction, onThread threadID: String) async throws {}
    var sending: Sending { .direct(self) }
    func send(_ raw: Data, inThread threadID: String?) async throws {}
    func saveDraft(_ raw: Data, inThread threadID: String?, replacing: Message.ID?) async throws -> Message.ID? { nil }
    func deleteDraft(_ message: Message.ID) async throws {}
    func contacts() async throws -> [Contact] { [] }
    func createLabel(named name: String) async throws -> MailLabel { MailLabel(id: name, name: name, kind: .user) }
    func renameLabel(_ id: String, to name: String) async throws {}
    func deleteLabel(_ id: String) async throws {}
}
