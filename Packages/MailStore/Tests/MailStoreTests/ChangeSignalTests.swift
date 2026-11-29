import Foundation
import GRDB
import MailCore
import Synchronization
import Testing

@testable import MailStore

/// Two `MailDatabase` instances on one file stand in for the app and the Notification Service Extension.
///
/// One at a time, because one test resumes every database in the process, which re-checks them all, and another
/// counts re-checks.
@Suite(.serialized) struct ChangeSignalTests {
    @Test(.timeLimit(.minutes(1))) func aWriteInOneProcessReachesTheOthersObservation() async throws {
        let url = Self.newFile()
        let app = try MailDatabase(url: url)
        let extensionProcess = try MailDatabase(url: url)
        let account = Self.account
        try app.save(account)

        let audit = StreamAudit()
        var inbox = StreamAudit.$current.withValue(audit) { app.threads(in: .inbox, window: .whole) }
            .makeAsyncIterator()
        #expect(try await inbox.next()?.threads.isEmpty == true)
        // Past its start, where the observation reads the file once more by itself and would find the write there
        // with no signal at all.
        for await _ in audit.following { break }

        try extensionProcess.upsert([
            ThreadSummary(
                id: ThreadSummary.ID(accountID: account.id, threadID: "pushed"),
                subject: "Arrived while locked",
                snippet: "",
                sender: Contact(name: nil, address: "a@example.com"),
                date: .now,
                isUnread: true,
                messageCount: 1,
                labelIDs: ["INBOX"]
            )
        ])
        #expect(try await inbox.next()?.threads.map(\.id.threadID) == ["pushed"])
    }

    /// A suspended app can't re-check when the extension signals: the extension stored the mail it alerted for, and
    /// the inbox didn't show it, even after a refresh found nothing newer to fetch. Resuming re-checks.
    @Test(.timeLimit(.minutes(1))) func resumingShowsWhatAnotherProcessWroteMeanwhile() async throws {
        let url = Self.newFile()
        let app = try MailDatabase(url: url)
        let extensionProcess = try MailDatabase(url: url)
        let account = Self.account
        try app.save(account)
        func thread(_ id: String, minutesAgo: Double) -> ThreadSummary {
            ThreadSummary(
                id: ThreadSummary.ID(accountID: account.id, threadID: id),
                subject: id,
                snippet: "",
                sender: Contact(name: nil, address: "a@example.com"),
                date: .now.addingTimeInterval(-minutesAgo * 60),
                isUnread: true,
                messageCount: 1,
                labelIDs: ["INBOX"]
            )
        }

        var inbox = app.threads(in: .inbox, window: .whole).makeAsyncIterator()
        #expect(try await inbox.next()?.threads.isEmpty == true)
        // The app's own write, so the observation is past its start, which would catch the next write by itself.
        try app.upsert([thread("synced", minutesAgo: 60)])
        #expect(try await inbox.next()?.threads.map(\.id.threadID) == ["synced"])

        // Written without the signal, as one the suspended app heard but couldn't act on.
        let pushed = thread("pushed", minutesAgo: 1)
        try extensionProcess.writeUnannounced { try MailDatabase.upsert(pushed, in: $0) }

        MailDatabase.resumeAll()
        #expect(try await inbox.next()?.threads.map(\.id.threadID) == ["pushed", "synced"])
    }

    /// The file itself is watched too, by a second database, so the test can tell that the write elsewhere has
    /// been heard where it should be before it asks who else heard it.
    @Test(.timeLimit(.minutes(1))) func aWriteReachesTheDatabasesOnItsOwnFileAndNoOther() async throws {
        let watched = try MailDatabase(url: Self.newFile())
        let onItsFile = try MailDatabase(url: URL(filePath: watched.path))
        let elsewhere = try MailDatabase(url: Self.newFile())
        let besideIt = try MailDatabase(url: URL(filePath: elsewhere.path))
        let heardByWatched = try Rechecks(of: watched)
        let heardBesideIt = try Rechecks(of: besideIt)

        try elsewhere.save(Self.account)
        await heardBesideIt.next()
        try onItsFile.save(Self.account)
        await heardByWatched.next()
        #if canImport(notify)
            // A Darwin notification comes some time after its post and doesn't say whose it was, so one that
            // shouldn't have come can only be waited for. The Linux signal has arrived when the write returns.
            try await Task.sleep(for: .milliseconds(300))
        #endif

        #expect(try heardByWatched.count() == 1)
        #expect(try heardBesideIt.count() == 1)
    }

    /// The app and an extension each make their own path to the shared container, and iOS spells one place two
    /// ways (`/var` is a link to `/private/var`). Spelled differently, they must still be on one file.
    @Test(.timeLimit(.minutes(1))) func aFileOpenedThroughASymbolicLinkAndByItsRealPathIsOneFile() async throws {
        let real = Self.newFile()
        let link = real.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "ChangeSignalTests-link-\(UUID().uuidString)")
        let byRealPath = try MailDatabase(url: real)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real.deletingLastPathComponent())
        let throughLink = try MailDatabase(url: link.appending(path: real.lastPathComponent))
        let heardByRealPath = try Rechecks(of: byRealPath)
        let heardThroughLink = try Rechecks(of: throughLink)

        try throughLink.save(Self.account)
        await heardByRealPath.next()
        try byRealPath.save(
            Account(id: AccountID(rawValue: "a2"), email: "other@example.com", color: .teal, service: .gmail))
        await heardThroughLink.next()

        #expect(try byRealPath.accounts().count == 2)
        #expect(try throughLink.accounts().count == 2)
    }

    private static let account = Account(
        id: AccountID(rawValue: "a1"), email: "tester@example.com", color: .teal, service: .gmail)

    private static func newFile() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "ChangeSignalTests-\(UUID().uuidString)")
            .appending(path: "mail.sqlite")
    }

    /// Hears each time a database is told that something outside its own writes changed the file: a re-check
    /// reports a change to the whole database, and nothing else here does.
    private final class Rechecks: TransactionObserver, Sendable {
        private let database: MailDatabase
        private let heard = Mutex(0)
        private let each: AsyncStream<Void>
        private let hearing: AsyncStream<Void>.Continuation

        init(of database: MailDatabase) throws {
            self.database = database
            (each, hearing) = AsyncStream.makeStream()
            try database.writeWithoutTransaction { $0.add(transactionObserver: self, extent: .observerLifetime) }
        }

        /// Returns once a re-check that no earlier call returned for has run.
        func next() async {
            for await _ in each { return }
        }

        /// How many ran, once every one asked for so far has: they queue for the writer, as this does.
        func count() throws -> Int {
            try database.writeWithoutTransaction { _ in }
            return heard.withLock { $0 }
        }

        func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool { true }

        func databaseDidChange() {
            heard.withLock { $0 += 1 }
            hearing.yield()
        }

        func databaseDidChange(with event: DatabaseEvent) {}
        func databaseDidCommit(_ db: Database) {}
        func databaseDidRollback(_ db: Database) {}
    }
}
