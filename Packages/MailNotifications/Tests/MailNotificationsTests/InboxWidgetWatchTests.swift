import Foundation
import MailCore
import MailStore
import Testing

@testable import MailNotifications

/// The Inbox widget is asked to read the store again only when a push's catch-up changed what it shows: each reload
/// asked for from the background comes out of the few iOS gives a widget in a day.
struct InboxWidgetWatchTests {
    private let database: MailDatabase
    private let account = Account(id: AccountID(rawValue: "a1"), email: "me@example.com", color: .teal, service: .gmail)
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let target = NewMailFetch.Target.address("me@example.com")

    init() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "InboxWidgetWatchTests-\(UUID().uuidString)").appending(path: "mail.sqlite")
        database = try MailDatabase(url: url)
        try database.save(account)
        try database.apply(StoreChanges(accountID: account.id, progress: .current(cursor: "1")))
    }

    /// A fetch whose catch-up brings `threads`.
    private func fetch(_ threads: [ThreadSummary]) -> NewMailFetch {
        NewMailFetch(database: database, provider: { _ in ChangedThreads(threads) }, now: { [start] in start })
    }

    /// The thread `minutes` after the start, in the Inbox unless `labels` says otherwise.
    private func thread(
        _ id: String, at minutes: Double = 0, unread: Bool = true, snippet: String = "",
        labels: Set<String> = [SystemLabel.inbox]
    ) -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account.id, threadID: id), subject: id, snippet: snippet,
            sender: Contact(name: nil, address: "dana@example.com"), date: start.addingTimeInterval(minutes * 60),
            isUnread: unread, messageCount: 1, labelIDs: labels)
    }

    /// Whether a catch-up that brings `threads` gives the widget anything else to show.
    private func hasNews(afterCatchingUp threads: [ThreadSummary]) async throws -> Bool {
        let fetch = fetch(threads)
        let watch = await fetch.inboxWidgetWatch()
        _ = try await fetch.run(target)
        return await watch.hasNews()
    }

    @Test func newMailInTheInboxIsNews() async throws {
        #expect(try await hasNews(afterCatchingUp: [thread("t1")]))
    }

    @Test func aPushThatChangedNothingIsNot() async throws {
        _ = try await fetch([thread("t1")]).run(target)
        #expect(try await hasNews(afterCatchingUp: [thread("t1")]) == false)
        #expect(try await hasNews(afterCatchingUp: []) == false)
    }

    @Test func aConversationReadElsewhereIsNews() async throws {
        _ = try await fetch([thread("t1")]).run(target)
        #expect(try await hasNews(afterCatchingUp: [thread("t1", unread: false)]), "its unread dot goes")
    }

    @Test func aConversationArchivedElsewhereIsNews() async throws {
        _ = try await fetch([thread("t1")]).run(target)
        #expect(try await hasNews(afterCatchingUp: [thread("t1", labels: [])]), "it leaves the widget")
    }

    @Test func mailThatNeverReachesTheInboxIsNot() async throws {
        #expect(try await hasNews(afterCatchingUp: [thread("t1", labels: ["Label_1"])]) == false)
    }

    @Test func whatTheWidgetDoesNotDrawIsNot() async throws {
        _ = try await fetch([thread("t1")]).run(target)
        #expect(try await hasNews(afterCatchingUp: [thread("t1", snippet: "Tomorrow at one")]) == false)
    }

    @Test func aChangeBelowTheRowsTheWidgetShowsIsNot() async throws {
        let shown = (1...InboxWidgetFeed.limit).map { thread("new\($0)", at: Double($0)) }
        _ = try await fetch(shown + [thread("old", at: -1)]).run(target)
        #expect(try await hasNews(afterCatchingUp: [thread("old", at: -1, unread: false)]) == false)
    }
}
