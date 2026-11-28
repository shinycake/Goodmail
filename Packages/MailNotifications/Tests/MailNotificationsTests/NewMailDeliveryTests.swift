import Foundation
import MailCore
import Synchronization
import Testing

@testable import MailNotifications

/// Once a push's mail is claimed nothing else alerts for it, and the extension can be stopped at any moment. So the
/// other threads' alerts go out plain before anything is looked up, the lookups share one wait, each plain alert is
/// replaced only while its thread still shows it, and the push's own alert, the newest, goes last.
@Suite(.timeLimit(.minutes(1)))
struct NewMailDeliveryTests {
    private let account = Account(id: AccountID(rawValue: "a1"), email: "me@example.com", color: .teal, service: .gmail)
    private let photo = Data([1, 2, 3])

    private func thread(_ id: String, subject: String = "Lunch?", snippet: String = "Tomorrow at one")
        -> ThreadSummary
    {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account.id, threadID: id), subject: subject, snippet: snippet,
            sender: Contact(name: nil, address: "\(id)@example.com"),
            date: Date(timeIntervalSince1970: 1_800_000_000), isUnread: true, messageCount: 1,
            labelIDs: [SystemLabel.inbox])
    }

    /// The claim for `threads`, newest first, whose bodies all read `body`.
    private func claim(_ threads: [ThreadSummary], body: String = "") throws -> NewMailFetch.Claim {
        try #require(
            NewMailFetch.Claim(threads: threads, account: account, provider: ChangedThreads(threads, body: body)))
    }

    /// What a delivery did, in the order it did it.
    private enum Step: Equatable {
        case posted(String)
        case replaced(String, picture: Data?, code: String?)
        /// The alert with its picture went out as the thread's first, aloud.
        case announced(String, picture: Data?, code: String?)
        case tidied
        case delivered(String, picture: Data?, code: String?)
    }

    private final class Log: Sendable {
        private let taken = Mutex<[Step]>([])
        var steps: [Step] { taken.withLock { $0 } }
        func add(_ step: Step) { taken.withLock { $0.append(step) } }
    }

    /// Something a test holds back: it says when it is reached, and goes on once the test opens it, or when the task
    /// waiting at it is cancelled. One task waits at each.
    private struct Held: Sendable {
        private let reached = AsyncStream.makeStream(of: Void.self)
        private let gate = AsyncStream.makeStream(of: Void.self)

        func pass() async {
            reached.continuation.yield()
            for await _ in gate.stream { break }
        }

        func waitUntilReached() async {
            for await _ in reached.stream { break }
        }

        func open() {
            gate.continuation.yield()
        }
    }

    /// Never over until its task is cancelled, as the wait is when every lookup ends well inside it.
    private static func untilCancelled() async {
        await Held().pass()
    }

    /// A delivery that logs what it does. `posts` says whether iOS takes a thread's plain alert, `picture` answers
    /// each sender's lookup, by thread ID, and `showsPlain` whether a thread still shows its plain alert.
    private func delivery(
        _ log: Log, posts: @escaping @Sendable (String) -> Bool = { _ in true },
        picture: @escaping @Sendable (String) async -> Data? = { _ in nil },
        showsPlain: @escaping @Sendable (String) async -> Bool = { _ in true },
        tidy: @escaping @Sendable () async -> Void = {},
        wait: @escaping @Sendable () async -> Void = { await NewMailDeliveryTests.untilCancelled() }
    ) -> NewMailDelivery {
        NewMailDelivery(
            post: {
                guard posts($0.id.threadID) else { return false }
                log.add(.posted($0.id.threadID))
                return true
            },
            picture: { await picture(String($0.address.prefix { $0 != "@" })) },
            showsPlain: { await showsPlain($0.id.threadID) },
            show: { mail, picture, arrival in
                let id = mail.thread.id.threadID
                switch arrival {
                case .inPlaceOfPlain: log.add(.replaced(id, picture: picture, code: mail.code?.code))
                case .first: log.add(.announced(id, picture: picture, code: mail.code?.code))
                }
            },
            tidy: {
                await tidy()
                log.add(.tidied)
            },
            deliver: { log.add(.delivered($0.thread.id.threadID, picture: $1, code: $0.code?.code)) },
            wait: wait)
    }

    @Test func theOtherThreadsAlertPlainBeforeAnythingIsLookedUp() async throws {
        let log = Log()
        let lookups = ["t1": Held(), "t2": Held(), "t3": Held()]
        let alerts = delivery(
            log,
            picture: { [photo] id in
                await lookups[id]?.pass()
                return photo
            })
        let mail = try claim([thread("t1"), thread("t2"), thread("t3")])

        async let delivered: Void = alerts.run(mail)
        for lookup in lookups.values { await lookup.waitUntilReached() }
        #expect(
            log.steps.filter { $0 != .tidied } == [.posted("t2"), .posted("t3")],
            "every thread but the push's own has its alert while the pictures are still being looked up")

        for lookup in lookups.values { lookup.open() }
        await delivered
        let steps = log.steps
        #expect(Array(steps.prefix(2)) == [.posted("t2"), .posted("t3")])
        #expect(steps.contains(.replaced("t2", picture: photo, code: nil)))
        #expect(steps.contains(.replaced("t3", picture: photo, code: nil)))
        #expect(steps.last == .delivered("t1", picture: photo, code: nil), "the push's own alert goes last")
        #expect(steps.count == 6, "each other thread is posted once and replaced once: \(steps)")
    }

    /// A slow network can keep a picture for seconds. The alerts go with what was found when the wait is over.
    @Test func whenTheWaitIsOverTheAlertsGoWithWhatWasFound() async throws {
        let log = Log()
        let slow = ["t1": Held(), "t3": Held()]
        let wait = Held()
        let alerts = delivery(
            log,
            picture: { [photo] id in
                guard let lookup = slow[id] else { return photo }
                await lookup.pass()
                // Cancelled, as a request is when its task is: there is no picture.
                return nil
            }, wait: { await wait.pass() })
        let mail = try claim([thread("t1"), thread("t2"), thread("t3")])

        async let delivered: Void = alerts.run(mail)
        for lookup in slow.values { await lookup.waitUntilReached() }
        wait.open()
        await delivered

        let steps = log.steps
        #expect(steps.contains(.replaced("t2", picture: photo, code: nil)), "found in time")
        #expect(steps.contains(.replaced("t3", picture: nil, code: nil)), "still replaced, with the sender's initials")
        #expect(steps.last == .delivered("t1", picture: nil, code: nil))
        #expect(steps.count == 6, "nothing is posted twice or left out: \(steps)")
    }

    /// The lookups can take seconds. An alert the reader dismissed or opened meanwhile must not come back, and one a
    /// later push replaced with newer mail must not get older words put over it.
    @Test func anAlertThatIsNoLongerThePlainOneIsLeftAsItIs() async throws {
        let log = Log()
        let alerts = delivery(log, picture: { [photo] _ in photo }, showsPlain: { $0 != "t2" })

        await alerts.run(try claim([thread("t1"), thread("t2"), thread("t3")]))

        let steps = log.steps
        let replaced = steps.compactMap { step -> String? in
            guard case .replaced(let id, _, _) = step else { return nil }
            return id
        }
        #expect(replaced == ["t3"], "the others are still replaced")
        #expect(steps.last == .delivered("t1", picture: photo, code: nil), "and the push's own alert still goes")
        #expect(steps.count == 5, "two posted, one replaced, tidied, delivered: \(steps)")
    }

    /// iOS can refuse an alert. The thread it was for is claimed, so nothing else will alert for it: the alert with
    /// its picture, which would have replaced the plain one quietly, is the one that tells the reader.
    @Test func aThreadWhosePlainAlertCouldNotBePostedIsAlertedOnceItsLookupsEnd() async throws {
        let log = Log()
        let asked = Mutex<[String]>([])
        let alerts = delivery(
            log, posts: { $0 != "t2" }, picture: { [photo] _ in photo },
            showsPlain: { id in
                asked.withLock { $0.append(id) }
                return true
            })

        await alerts.run(try claim([thread("t1"), thread("t2"), thread("t3")]))

        let steps = log.steps
        #expect(steps.contains(.announced("t2", picture: photo, code: nil)), "aloud, as its first alert")
        #expect(steps.contains(.replaced("t3", picture: photo, code: nil)), "the one that was posted, quietly")
        #expect(asked.withLock { $0 } == ["t3"], "there is no plain alert of t2's to ask after")
        #expect(steps.last == .delivered("t1", picture: photo, code: nil))
        #expect(steps.count == 5, "one posted, one announced, one replaced, tidied, delivered: \(steps)")
    }

    /// Whether a thread still shows its plain alert is asked when its picture is ready, not when it was posted.
    @Test func whatAThreadShowsIsAskedOnceItsLookupsEnd() async throws {
        let log = Log()
        let lookup = Held()
        let asked = Mutex<[Step]>([])
        let alerts = delivery(
            log,
            picture: { id in
                if id == "t2" { await lookup.pass() }
                return nil
            },
            showsPlain: { _ in
                asked.withLock { $0 = log.steps }
                return true
            })

        let mail = try claim([thread("t1"), thread("t2")])

        async let delivered: Void = alerts.run(mail)
        await lookup.waitUntilReached()
        #expect(asked.withLock { $0 }.isEmpty, "not while the picture is still being looked up")
        lookup.open()
        await delivered

        #expect(asked.withLock { $0 }.contains(.posted("t2")))
        #expect(log.steps.contains(.replaced("t2", picture: nil, code: nil)))
    }

    @Test func aCodeFromTheBodyShowsInTheAlertOfItsThread() async throws {
        let log = Log()
        let signIn = thread("t1", subject: "Your Acme sign-in code", snippet: "Someone asked to sign in. Use")
        let other = thread("t2", subject: "Your Acme sign-in code", snippet: "Someone asked to sign in. Use")
        let mail = try claim([signIn, other], body: "Someone asked to sign in. Use this code: 482913")

        await delivery(log).run(mail)

        #expect(
            log.steps.filter { $0 != .tidied } == [
                .posted("t2"), .replaced("t2", picture: nil, code: "482913"),
                .delivered("t1", picture: nil, code: "482913"),
            ])
    }

    /// The badge and the sweep read the database, and iOS may stop the extension once it has the push's alert.
    @Test func theBadgeAndTheSweepAreDoneBeforeThePushsAlertEndsTheExtension() async throws {
        let log = Log()
        let tidying = Held()
        let alerts = delivery(log, tidy: { await tidying.pass() })
        let mail = try claim([thread("t1"), thread("t2")])

        async let delivered: Void = alerts.run(mail)
        await tidying.waitUntilReached()
        #expect(log.steps.first == .posted("t2"), "the alerts the claim owes don't wait for the badge")
        tidying.open()
        await delivered

        let steps = log.steps
        let tidied = try #require(steps.firstIndex(of: .tidied))
        #expect(steps.last == .delivered("t1", picture: nil, code: nil))
        #expect(tidied < steps.count - 1)
    }

    @Test func oneThreadHasOnlyThePushsAlert() async throws {
        let log = Log()
        let alerts = delivery(log, picture: { [photo] _ in photo })

        await alerts.run(try claim([thread("t1")]))

        #expect(log.steps == [.tidied, .delivered("t1", picture: photo, code: nil)])
    }
}
