import Foundation
import MailCore
import Synchronization
import Testing
import UserNotifications

@testable import MailNotifications

/// The alert with its picture takes the plain alert's place only while the plain one is still what its thread shows.
struct PlainAlertTests {
    private let account = Account(id: AccountID(rawValue: "a1"), email: "me@example.com", color: .teal, service: .gmail)
    private let thread = ThreadSummary(
        id: ThreadSummary.ID(accountID: AccountID(rawValue: "a1"), threadID: "t1"), subject: "Lunch?",
        snippet: "Tomorrow at one", sender: Contact(name: "Dana", address: "dana@example.com"),
        date: Date(timeIntervalSince1970: 1_800_000_000), isUnread: true, messageCount: 1,
        labelIDs: [SystemLabel.inbox])

    private func plain(postedBy token: String) -> UNMutableNotificationContent {
        let alert = NewMailAlert.content(for: thread, in: account)
        PlainAlert.mark(alert, postedBy: token)
        return alert
    }

    @Test func aPlainAlertIsKnownToTheDeliveryThatPostedIt() {
        #expect(PlainAlert.shown(plain(postedBy: "this push"), postedBy: "this push") == .plain)
        #expect(NewMailAlert.thread(in: plain(postedBy: "this push").userInfo) == thread.id, "a tap still opens it")
    }

    @Test func anotherPushsAlertForTheThreadIsNotThisOnes() {
        #expect(PlainAlert.shown(plain(postedBy: "a later push"), postedBy: "this push") == .another)
        #expect(PlainAlert.shown(NewMailAlert.content(for: thread, in: account), postedBy: "this push") == .another)
    }

    @Test func theAlertThatTakesItsPlaceIsNoLongerPlain() {
        let replaced = NewMailAlert.replacement(NewMailAlert.content(for: NewMail(thread: thread), in: account))
        #expect(PlainAlert.shown(replaced, postedBy: "this push") == .another)
    }

    @Test func noAlertIsNothing() {
        #expect(PlainAlert.shown(nil, postedBy: "this push") == .nothing)
    }

    /// What each look finds, in turn, and how often the check paused.
    private final class Looks: Sendable {
        private let state: Mutex<(found: [PlainAlert.Shown], pauses: Int)>

        init(_ found: [PlainAlert.Shown]) { state = Mutex((found, 0)) }

        var pauses: Int { state.withLock { $0.pauses } }
        var left: Int { state.withLock { $0.found.count } }
        func look() -> PlainAlert.Shown { state.withLock { $0.found.removeFirst() } }
        func pause() { state.withLock { $0.pauses += 1 } }
    }

    private func isStillShown(_ looks: Looks) async -> Bool {
        await PlainAlert.isStillShown(look: { looks.look() }, pause: { looks.pause() })
    }

    @Test(arguments: [(PlainAlert.Shown.plain, true), (.another, false)])
    func anAlertThatIsListedIsLookedAtOnce(shown: PlainAlert.Shown, still: Bool) async {
        let looks = Looks([shown])
        #expect(await isStillShown(looks) == still)
        #expect(looks.pauses == 0)
    }

    /// iOS lists an alert a moment after it is posted, and a picture kept on the device is found sooner.
    @Test func anAlertNotListedYetIsLookedForOnceMore() async {
        let looks = Looks([.nothing, .plain])
        #expect(await isStillShown(looks))
        #expect(looks.pauses == 1)
    }

    @Test(arguments: [PlainAlert.Shown.nothing, .another])
    func anAlertTheReaderDismissedStaysGone(second: PlainAlert.Shown) async {
        let looks = Looks([.nothing, second])
        #expect(await isStillShown(looks) == false)
        #expect(looks.pauses == 1)
        #expect(looks.left == 0)
    }
}
