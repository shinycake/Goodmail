import MailClients
import MailCore
import MailNotifications
import MailStore
import OSLog
import Synchronization
import UserNotifications
import WidgetKit
import os

/// Turns the relay's new-mail push into alerts for the mail it announced: catches the account up, alerts for each new
/// thread with the sender's picture and a preview, and stores what it fetched for the app (ADR-002). The relay only
/// sends a push it has read the email for, with its sender and subject (PushWorker/README.md), so a push whose mail
/// can't be fetched in time shows as the relay sent it. One whose mail the app doesn't alert for here (already
/// alerted, muted, or out of Focus) shows quietly (`NewMailSilence`). Once the mail is claimed, `NewMailDelivery`
/// gives every thread but the newest its alert before anything slower, so iOS's deadline loses one only if it falls
/// in the moment between the claim and those posts, and after them it shows the newest thread's own alert.
final class NotificationService: UNNotificationServiceExtension {
    private let delivery = Mutex<Delivery?>(nil)

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let silence = NewMailSilence(info: Bundle.main.infoDictionary)
        let delivery = Delivery(push: request.content, silence: silence, handler: contentHandler)
        self.delivery.withLock { $0 = delivery }
        let userInfo = request.content.userInfo
        let target = NewMailFetch.target(in: userInfo)
        let receipt = AlertReceipt.id(in: userInfo)
        // A bridge from iOS's callback, which nothing awaits: iOS keeps the extension running until `delivery` hands
        // over the alert, which it does exactly once, from here or from `serviceExtensionTimeWillExpire`, and the
        // task's failures end in `delivery` and the log. Whatever the task does after the deadline goes nowhere.
        Task { @concurrent in
            // Beside the fetch, which can take most of the 8 seconds before the relay alerts the watch instead.
            async let confirmed: Void = Self.confirm(receipt)
            if let target { await Self.alert(target, through: delivery) } else { delivery.silence() }
            await confirmed
        }
    }

    /// Catches the account up and hands iOS the alert for the mail `target` announced.
    @concurrent private static func alert(_ target: NewMailFetch.Target, through delivery: Delivery) async {
        do {
            let (fetch, pictures) = try Self.fetch()
            let widget = await fetch.inboxWidgetWatch()
            switch try await fetch.run(target) {
            case .alerts(let claim):
                let account = claim.account
                // Names the plain alerts as this push's, so only they are replaced (`PlainAlert`).
                let push = UUID().uuidString
                // From here on the deadline shows the newest thread's own alert, not the push as it came.
                delivery.claimed(claim.newest, in: account)
                await NewMailDelivery(
                    post: { thread in
                        let plain = NewMailAlert.content(for: thread, in: account)
                        PlainAlert.mark(plain, postedBy: push)
                        return await Self.post(plain, for: thread)
                    },
                    picture: { await pictures.picture(for: $0.address) },
                    showsPlain: { await PlainAlert.isStillShown(for: $0.id, postedBy: push) },
                    show: { mail, picture, arrival in
                        let alert = await SenderAlert.content(for: mail, in: account, picture: picture)
                        switch arrival {
                        case .inPlaceOfPlain: await Self.post(NewMailAlert.replacement(alert), for: mail.thread)
                        case .first: await Self.post(alert, for: mail.thread)
                        }
                    },
                    tidy: { await Self.tidy(after: fetch, widget: widget) },
                    deliver: { await delivery.deliver($0, in: account, picture: $1) }
                ).run(claim)
            case .nothingNew:
                await Self.tidy(after: fetch, widget: widget)
                await delivery.nothingNew()
            }
        } catch {
            Logger.push.error("Couldn't fetch the new mail: \(error, privacy: .private)")
            delivery.expire()
        }
    }

    /// Posts a thread's own alert, in place of any it already shows. Returns whether iOS took it.
    @discardableResult
    private static func post(_ content: UNNotificationContent, for thread: ThreadSummary) async -> Bool {
        let request = UNNotificationRequest(
            identifier: NewMailAlert.identifier(for: thread.id), content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            // A plain alert that fails is tried once more with its picture (`NewMailDelivery`); past that the
            // thread waits for the next push or the app, and the push's alert still shows the newest.
            Logger.push.error("Couldn't post the alert for a new thread: \(error, privacy: .private)")
            return false
        }
    }

    /// Sets the badge and takes down the alerts for mail dealt with: the catch-up also brought what was read, filed
    /// or deleted since, here or anywhere else. The Inbox widget reads the same store, and nothing else tells it of
    /// mail that came while the app wasn't running, so it is asked to read again, when the catch-up changed what it
    /// shows: iOS grants a widget few reloads a day, and most pushes change nothing in it (`InboxWidgetWatch`).
    private static func tidy(after fetch: NewMailFetch, widget: InboxWidgetWatch) async {
        if await widget.hasNews() { WidgetCenter.shared.reloadTimelines(ofKind: InboxWidgetFeed.kind) }
        do {
            let badge = try await fetch.badgeCount()
            try await UNUserNotificationCenter.current().setBadgeCount(badge)
            Logger.push.notice("Set the badge to \(badge, privacy: .public) after a push")
        } catch {
            Logger.push.error("Couldn't set the badge after a push: \(error, privacy: .private)")
        }
        await fetch.dismissHandledAlerts()
    }

    /// Tells the relay this iPhone has the alert, so it doesn't send it to the watch as well (ADR-023). A failure
    /// costs only a second alert on the watch.
    @concurrent private static func confirm(_ receipt: String?) async {
        guard let receipt, let relay else { return }
        do {
            try await relay.acknowledge(alert: receipt)
        } catch {
            Logger.push.error("Couldn't confirm an alert to the relay: \(error, privacy: .private)")
        }
    }

    /// The relay this build registers with, from the `GOODMAIL_PUSH_RELAY_URL` build setting the app reads too.
    private static let relay: PushRelayClient? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "GoodmailPushRelayURL") as? String,
            let url = URL(string: value), !value.isEmpty
        else { return nil }
        return PushRelayClient(baseURL: url)
    }()

    override func serviceExtensionTimeWillExpire() {
        // The fetch may still be writing, and iOS suspends the extension next: holding a lock in the shared container
        // then gets it killed (0xdead10cc).
        MailDatabase.suspendAll()
        delivery.withLock { $0 }?.expire()
    }

    /// The fetch, and senders' pictures from the cache the app shares.
    private static func fetch() throws -> (NewMailFetch, SenderPictureSources) {
        guard let directory = SharedContainer.directoryURL else { throw CocoaError(.fileNoSuchFile) }
        let database = try MailDatabase(url: directory.appending(path: "Mail/mail.sqlite"))
        let pictures = SenderPictureSources(directory: directory.appending(path: "SenderPictures"), database: database)
        let fetch = NewMailFetch(database: database, notify: RuleNotification.post) { account in
            try MailClients.client(for: account, index: database)
        }
        return (fetch, pictures)
    }
}

/// Hands iOS one alert per push, exactly once: the fetched mail's, or the push's silence. The fetch and iOS's
/// deadline race to it, and `PushHandover` decides between them; this guards it and calls iOS's handler.
///
/// `@unchecked Sendable` because iOS's handler and content types aren't `Sendable`. Safe: every access to them is
/// under `handover`'s lock, the push and the alerts made from it are never mutated once stored, and the handler runs
/// at most once.
private final class Delivery: @unchecked Sendable {
    private typealias Handover = PushHandover<UNNotificationContent, (UNNotificationContent) -> Void>

    private let handover: OSAllocatedUnfairLock<Handover>
    private let silenceKind: NewMailSilence

    init(push: UNNotificationContent, silence: NewMailSilence, handler: @escaping (UNNotificationContent) -> Void) {
        handover = OSAllocatedUnfairLock(uncheckedState: Handover(push: push, handler: handler))
        silenceKind = silence
    }

    /// The mail the push announced is claimed, `newest` first: no other push will alert for it, so from now on the
    /// deadline hands iOS this thread's alert rather than the push as it came, which names no conversation.
    func claimed(_ newest: ThreadSummary, in account: Account) {
        let plain = NewMailAlert.content(for: newest, in: account)
        handover.withLockUnchecked { $0.claim(plain: plain) }
    }

    /// Hands iOS the newest thread's alert with its sender's `picture`, unless the deadline already handed one over.
    func deliver(_ newest: NewMail, in account: Account, picture: Data?) async {
        let alert = await SenderAlert.content(for: newest, in: account, picture: picture)
        deliver { _ in alert }
    }

    /// Nothing alerts: hands iOS the push's silence.
    func nothingNew() async {
        // One placeholder at a time: this one replaces any left from earlier pushes.
        if silenceKind == .quiet { await NewMailAlert.removePlaceholders() }
        silence()
    }

    /// Hands iOS the push's silence, unless an alert was already handed over.
    func silence() {
        deliver(silenceKind.content(for:))
    }

    /// Time is up, or the mail couldn't be fetched: hands iOS the best alert there is, unless one was already handed
    /// over. That is the push as the relay sent it, with the email's sender and subject, until the mail is claimed.
    func expire() {
        deliver { $0 }
    }

    private func deliver(_ content: (UNNotificationContent) -> UNNotificationContent) {
        handover.withLockUnchecked { handover in
            guard let handed = handover.deliver(content) else { return }
            handed.handler(handed.alert)
        }
    }
}

extension Logger {
    fileprivate static let push = Logger(subsystem: "com.idanbirman.goodmail", category: "push")
}
