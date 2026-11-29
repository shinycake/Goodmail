import Foundation
import MailCore
import Testing

@testable import MailUI

/// What Select mode's bars say about the pick, from the view model's rows and pick alone.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SelectionChromeTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func thread(
        _ name: String, account: String = "a", unread: Bool = false, labels: Set<String> = ["INBOX"]
    ) -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: AccountID(rawValue: account), threadID: name), subject: "s", snippet: "",
            sender: Contact(name: nil, address: "x@example.com"), date: Self.now, isUnread: unread, messageCount: 1,
            labelIDs: labels)
    }

    /// A list in Select mode over `threads`, and the stream that feeds it.
    private func selecting(
        _ threads: [ThreadSummary]
    ) async -> (MailboxViewModel, AsyncThrowingStream<[ThreadSummary], any Error>.Continuation) {
        let (stream, feed) = AsyncThrowingStream<[ThreadSummary], any Error>.makeStream()
        let list = MailboxViewModel(
            accounts: [], source: .flat(.whole { stream }), refresh: {}, now: { Self.now })
        Task { await list.observe() }
        await show(threads, in: list, through: feed)
        list.pick(only: [])
        return (list, feed)
    }

    private func show(
        _ threads: [ThreadSummary], in list: MailboxViewModel,
        through feed: AsyncThrowingStream<[ThreadSummary], any Error>.Continuation
    ) async {
        feed.yield(threads)
        for _ in 0..<10_000 where list.rows != threads.map(\.id) { await Task.yield() }
        #expect(list.rows == threads.map(\.id))
    }

    @Test func withNothingPickedTheToolbarOffersWhatTheWholeListAllows() async {
        let threads = [thread("1", unread: true), thread("2"), thread("3")]
        let (list, feed) = await selecting(threads)
        defer { feed.finish() }
        let chrome = list.selectionChrome
        #expect(chrome.isEmpty)
        #expect(!chrome.everyRowPicked)
        #expect(chrome.actions == [.markRead(true), .archive, .trash, .mute])
        #expect(chrome.away == [.archive, .trash])
    }

    @Test func theToolbarOffersWhatThePickedThreadsAllow() async {
        let threads = [thread("1", unread: true), thread("2"), thread("3", labels: ["Label_1"])]
        let (list, feed) = await selecting(threads)
        defer { feed.finish() }

        list.tapped(threads[1].id, picked: true)
        var chrome = list.selectionChrome
        #expect(chrome.count == 1)
        #expect(chrome.actions == [.markRead(false), .archive, .trash, .mute], "the picked one is read already")
        #expect(chrome.canSnooze)

        list.tapped(threads[2].id, picked: true)
        chrome = list.selectionChrome
        #expect(chrome.count == 2)
        #expect(chrome.actions == [.markRead(false), .trash, .mute], "one of them is archived already")
        #expect(!chrome.canSnooze, "only threads in the Inbox snooze")
        #expect(chrome.away == [.archive, .trash], "as the first picked thread has them")
    }

    @Test func everyRowPickedTurnsSelectAllIntoDeselectAll() async {
        let threads = [thread("1"), thread("2"), thread("3")]
        let (list, feed) = await selecting(threads)
        defer { feed.finish() }
        list.pick(only: [threads[0].id, threads[2].id])
        #expect(!list.selectionChrome.everyRowPicked)
        list.tapped(threads[1].id, picked: true)
        #expect(list.selectionChrome.everyRowPicked)
        #expect(list.selectionChrome.count == 3)
    }

    @Test func threadsOfTwoAccountsShareNoLabels() async {
        let threads = [thread("1"), thread("2"), thread("3", account: "b")]
        let (list, feed) = await selecting(threads)
        defer { feed.finish() }
        list.pick(only: [threads[0].id, threads[1].id])
        #expect(list.selectionChrome.oneAccount)
        list.tapped(threads[2].id, picked: true)
        #expect(!list.selectionChrome.oneAccount)
    }

    @Test func aPickedThreadThatLeavesTheListIsCountedNoLonger() async {
        let threads = [thread("1"), thread("2"), thread("3")]
        let (list, feed) = await selecting(threads)
        defer { feed.finish() }
        list.pick(only: threads.map(\.id))
        #expect(list.selectionChrome.count == 3)

        await show([threads[0], threads[2]], in: list, through: feed)
        #expect(list.selectionChrome.count == 2)
        #expect(list.selectionChrome.everyRowPicked)
    }

    @Test func aListThatShowsNoPinsOffersNeitherPinNorUnpin() async {
        let threads = [thread("1")]
        let (list, feed) = await selecting(threads)
        defer { feed.finish() }
        list.pick(only: threads.map(\.id))
        #expect(list.selectionChrome.pin == nil)
    }

    // MARK: What the buttons allow

    private func chrome(
        picking count: Int, oneAccount: Bool = true, canSnooze: Bool = true, pin: Bool? = nil, inTrash: Bool = false
    ) -> SelectionChrome {
        SelectionChrome(
            count: count, everyRowPicked: false, actions: [], away: [], oneAccount: oneAccount, canSnooze: canSnooze,
            pin: pin, inTrash: inTrash)
    }

    @Test func nothingPickedAllowsNoButton() {
        let chrome = chrome(picking: 0, pin: true)
        #expect(!chrome.allows(.archive))
        #expect(!chrome.allows(.deleteForever))
        #expect(chrome.organizers == [.labels, .move, .snooze, .pin(true)])
        #expect(chrome.organizers.allSatisfy { !chrome.allows($0) })
    }

    @Test func deleteForeverEmptiesTrashWhileNothingIsPicked() {
        let empty = chrome(picking: 0, inTrash: true)
        #expect(empty.emptiesTrash(with: .deleteForever))
        #expect(empty.allows(.deleteForever))
        #expect(!empty.emptiesTrash(with: .markRead(true)))
        #expect(!empty.allows(.markRead(true)))

        let picked = chrome(picking: 2, inTrash: true)
        #expect(!picked.emptiesTrash(with: .deleteForever), "it deletes the two picked")
        #expect(picked.allows(.deleteForever))
        #expect(!chrome(picking: 0).emptiesTrash(with: .deleteForever), "only Trash is emptied")
    }

    @Test func trashOffersOnlyMoveToOrganizeItsThreads() {
        let chrome = chrome(picking: 1, pin: true, inTrash: true)
        #expect(chrome.organizers == [.move])
        #expect(chrome.allows(.move))
    }

    @Test func labelsNeedOneAccountAndSnoozeThreadsThatCanSnooze() {
        let picked = chrome(picking: 2, pin: false)
        #expect(picked.organizers == [.labels, .move, .snooze, .pin(false)])
        #expect(picked.organizers.allSatisfy { picked.allows($0) })

        let twoAccounts = chrome(picking: 2, oneAccount: false)
        #expect(!twoAccounts.allows(.labels))
        #expect(twoAccounts.allows(.move))
        #expect(!chrome(picking: 2, canSnooze: false).allows(.snooze))
    }
}
