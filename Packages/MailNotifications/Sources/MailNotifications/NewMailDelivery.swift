public import Foundation
public import MailCore

/// Gives the mail a push brought its alerts, in the order that leaves the least of them to the extension's deadline.
///
/// Once the threads are claimed (`NewMailFetch.Claim`) nothing else will alert for them, and iOS can end the extension
/// at any moment: its time may be nearly up after a slow catch-up, and it stops for good once the push's own alert is
/// handed over. So:
///
/// 1. Every thread but the newest gets its alert at once, plain, which takes no lookup, in the order alerts always
///    went out. A deadline that falls between the claim and these posts still loses the ones not yet posted; that
///    is a few local calls, where it used to be every lookup. Once they are out nothing claimed can go missing: the
///    newest is the push's own alert, which the deadline hands over (`PushHandover`).
/// 2. Then, side by side, each alert's sender picture and one-time code are looked up, and each of the other threads'
///    alerts is replaced, quietly, by the one that shows them, if the thread still shows the plain one
///    (`PlainAlert`). A thread whose plain alert couldn't be posted has none to replace: the one with its picture
///    is then its first, and alerts as a first one does. All of it together gets one wait (`patience`): when that
///    is over the lookups are cancelled, and every alert shows what was found for it by then. The badge and the
///    sweep of alerts for mail dealt with run beside the lookups, where they hold no alert back.
/// 3. The newest goes to iOS last, as the push's alert, with nothing left running behind it.
public struct NewMailDelivery: Sendable {
    /// How long the lookups may hold the newest alert back, all of them together. A picture already kept on the
    /// device, as most are, takes none of it, and one asked of the network for the first time rarely takes a second.
    /// Past that the alert is worth more now than with its picture: each lookup alone gives up only after three or
    /// four seconds, and one after another they used up the extension's time.
    public static let patience = Duration.seconds(3)

    /// What a lookup found for one thread's alert, each `nil` when there is none or it didn't come in time.
    struct Looks: Sendable {
        var picture: Data?
        var code: OneTimeCode?
    }

    /// How the alert that shows a thread's picture and code comes to it.
    public enum Arrival: Equatable, Sendable {
        /// In place of the plain alert the thread shows, without alerting again: the reader was told once.
        case inPlaceOfPlain
        /// As the thread's first alert, with its sound and banner, since its plain one couldn't be posted.
        case first
    }

    private let post: @Sendable (ThreadSummary) async -> Bool
    private let picture: @Sendable (Contact) async -> Data?
    private let showsPlain: @Sendable (ThreadSummary) async -> Bool
    private let show: @Sendable (NewMail, Data?, Arrival) async -> Void
    private let tidy: @Sendable () async -> Void
    private let deliver: @Sendable (NewMail, Data?) async -> Void
    private let wait: @Sendable () async -> Void

    /// - Parameters:
    ///   - post: Posts a thread's own alert, plain, at once, and returns whether iOS took it.
    ///   - picture: Looks up a sender's picture. It ends early, with `nil`, when its task is cancelled.
    ///   - showsPlain: Whether a thread still shows the plain alert `post` gave it: not once the reader dismissed
    ///     or opened it, nor once a later push put a newer alert in its place.
    ///   - show: Posts the alert that shows a thread's code and the picture, or the sender's initials for `nil`:
    ///     in place of its plain alert, or as its first.
    ///   - tidy: Sets the badge and takes down the alerts for mail dealt with: local work, done before the newest
    ///     alert ends the extension.
    ///   - deliver: Hands iOS the push's alert, for the newest thread.
    ///   - wait: Returns once the lookups have had their time, or when cancelled.
    public init(
        post: @escaping @Sendable (ThreadSummary) async -> Bool,
        picture: @escaping @Sendable (Contact) async -> Data?,
        showsPlain: @escaping @Sendable (ThreadSummary) async -> Bool,
        show: @escaping @Sendable (NewMail, Data?, Arrival) async -> Void,
        tidy: @escaping @Sendable () async -> Void,
        deliver: @escaping @Sendable (NewMail, Data?) async -> Void,
        wait: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: patience) }
    ) {
        self.post = post
        self.picture = picture
        self.showsPlain = showsPlain
        self.show = show
        self.tidy = tidy
        self.deliver = deliver
        self.wait = wait
    }

    /// Gives every thread of `claim` its alert. Returns once the newest is handed to iOS.
    @concurrent public func run(_ claim: NewMailFetch.Claim) async {
        // In the order they always went out, the oldest last, with the push's own alert, the newest, still to come.
        var others: [(thread: ThreadSummary, plain: Plain)] = []
        for thread in claim.others {
            let plain: Plain = await post(thread) ? .posted : .failed
            others.append((thread, plain))
        }
        async let tidied: Void = tidy()
        let newest = await looksInTime(for: claim, others: others)
        await tidied
        await deliver(NewMail(thread: claim.newest, code: newest.code), newest.picture)
    }

    /// What became of a thread's plain alert.
    private enum Plain: Sendable {
        case posted
        /// iOS didn't take it, so the thread shows no alert yet.
        case failed
    }

    /// Who ended first: the lookups, with what the newest alert shows, or the wait.
    private enum Ended: Sendable {
        case lookedUp(Looks)
        case waited
    }

    /// Looks everything up within the wait, and returns what the newest alert shows. When the wait ends first, the
    /// lookups are cancelled and end at once with what they have.
    private func looksInTime(
        for claim: NewMailFetch.Claim, others: [(thread: ThreadSummary, plain: Plain)]
    ) async -> Looks {
        await withTaskGroup(of: Ended.self) { group in
            group.addTask { .lookedUp(await lookUpAll(claim, others: others)) }
            group.addTask {
                await wait()
                return .waited
            }
            var newest = Looks()
            for await ended in group {
                // Whichever ends first stops the other: the wait is over, or there is nothing left to wait for.
                group.cancelAll()
                if case .lookedUp(let looks) = ended { newest = looks }
            }
            return newest
        }
    }

    /// Looks up every thread side by side. Each of the others replaces its plain alert as its own lookups end, found
    /// or cancelled, so each is replaced at most once, and only while the plain alert is still what its thread shows:
    /// the lookups can take the whole wait, and the reader and later pushes don't wait with them. One whose plain
    /// alert never went out has nothing to ask after, and gets the alert it is still owed. Returns what was found
    /// for the newest.
    private func lookUpAll(
        _ claim: NewMailFetch.Claim, others: [(thread: ThreadSummary, plain: Plain)]
    ) async -> Looks {
        await withTaskGroup(of: Void.self) { group in
            for (thread, plain) in others {
                group.addTask {
                    let looks = await looks(for: thread, in: claim)
                    let mail = NewMail(thread: thread, code: looks.code)
                    switch plain {
                    case .posted:
                        guard await showsPlain(thread) else { return }
                        await show(mail, looks.picture, .inPlaceOfPlain)
                    case .failed:
                        await show(mail, looks.picture, .first)
                    }
                }
            }
            let newest = await looks(for: claim.newest, in: claim)
            await group.waitForAll()
            return newest
        }
    }

    private func looks(for thread: ThreadSummary, in claim: NewMailFetch.Claim) async -> Looks {
        async let found = picture(thread.sender)
        async let code = claim.code(in: thread)
        return Looks(picture: await found, code: await code)
    }
}
