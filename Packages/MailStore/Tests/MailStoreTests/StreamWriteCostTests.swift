import Foundation
import MailCore
import Testing

@testable import MailStore

/// What a write costs while the screens' streams are followed, on a mailbox of the `Corpus`'s size (ADR-047). It
/// prints its timings and holds them to nothing: they vary too much from one machine and one run to the next.
///
/// It runs only with `GOODMAIL_PERF` set, as the app's performance tests do, and alone
/// (`GOODMAIL_PERF=1 swift test --filter StreamWriteCostTests`): beside the other suites it would time the
/// processor they leave it, and building its 50,000 threads would slow theirs.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["GOODMAIL_PERF"] != nil))
struct StreamWriteCostTests {
    /// The streams the app follows with the sidebar, the Inbox and one conversation on screen.
    private struct Screens {
        private var kept: [any Sendable] = []
        var count: Int { kept.count }

        /// Follows `stream` from its first value on, for as long as this is kept.
        mutating func follow<Value: Sendable>(_ stream: AsyncThrowingStream<Value, any Error>) async throws {
            var values = stream.makeAsyncIterator()
            _ = try await values.next(isolation: #isolation)
            kept.append(stream)
        }

        init(_ database: MailDatabase, reading conversation: ThreadSummary.ID) async throws {
            try await follow(database.accountsAndSignatures())
            try await follow(database.mailboxDirectory())
            try await follow(database.smartMailboxDirectory())
            try await follow(database.ownLists())
            try await follow(database.vipList())
            try await follow(database.badgeCounts())
            try await follow(database.handlingChanges())
            try await follow(database.threads(in: .inbox, category: .primary, window: .newest(200)))
            try await follow(database.categoryUnreadCounts(in: .inbox))
            try await follow(database.pinnedThreads())
            try await follow(database.wokenThreads())
            try await follow(database.failedMessages())
            try await follow(database.messages(inThread: conversation))
            try await follow(database.labels(ofThread: conversation))
            try await follow(database.outgoingMessages(inThread: conversation))
        }
    }

    /// The writes a sync and a reader make most, each timed alone.
    private struct Writes {
        let database: MailDatabase
        let conversation: ThreadSummary.ID

        /// The median time of each kind of write, in milliseconds. `turn` counts the writes, so each changes what the
        /// last one left.
        func timings(turn: inout Int, runs: Int = 21) throws -> [(name: String, milliseconds: Double)] {
            [
                ("one thread read or unread", try Self.median(runs, &turn, markOne)),
                ("a page of 50 threads", try Self.median(runs, &turn, storePage)),
                ("a conversation's bodies", try Self.median(runs, &turn, cacheBodies)),
            ]
        }

        func markOne(_ turn: Int) throws {
            var thread = Corpus.thread(3)
            thread.isUnread = turn.isMultiple(of: 2)
            try database.upsert([thread])
        }

        private func storePage(_ turn: Int) throws {
            try database.upsert(
                (100..<150).map { index in
                    var thread = Corpus.thread(index)
                    thread.snippet = "Page \(turn)"
                    thread.isUnread = turn.isMultiple(of: 2)
                    return thread
                })
        }

        private func cacheBodies(_ turn: Int) throws {
            let message = Message(
                id: Message.ID(accountID: conversation.accountID, messageID: "m1"), threadID: conversation.threadID,
                from: Contact(name: "Dana", address: "dana@example.com"), subject: "Subject",
                date: Corpus.thread(3).date, labelIDs: [SystemLabel.inbox],
                body: MessageBody(html: "<p>" + String(repeating: "Body \(turn). ", count: 400) + "</p>", plain: nil))
            try database.save([message], inThread: conversation)
        }

        private static func median(_ runs: Int, _ turn: inout Int, _ write: (Int) throws -> Void) rethrows -> Double {
            let clock = ContinuousClock()
            var times: [Duration] = []
            for _ in 0..<runs {
                turn += 1
                let turn = turn
                times.append(try clock.measure { try write(turn) })
            }
            return milliseconds(times.sorted()[runs / 2])
        }

        static func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }
    }

    @Test(.timeLimit(.minutes(5))) func printsWhatAWriteCostsWhileTheScreensFollowTheStore() async throws {
        let database = try Corpus.build()
        let conversation = Corpus.thread(3).id
        let writes = Writes(database: database, conversation: conversation)
        var turn = 0

        let alone = try writes.timings(turn: &turn)
        var screens = try await Screens(database, reading: conversation)
        // Kept apart, to time how long a write takes to show.
        var directory = database.mailboxDirectory().makeAsyncIterator()
        _ = try await directory.next(isolation: #isolation)
        try await screens.follow(database.mailboxDirectory())
        let followed = try writes.timings(turn: &turn)

        // Let the timed writes' values arrive, so the next write's is timed from a standstill.
        var settled = try database.read(MailDatabase.fetchDirectory)
        while try await directory.next(isolation: #isolation) != settled {}
        let clock = ContinuousClock()
        let written = clock.now
        try writes.markOne(turn + 1)
        settled = try database.read(MailDatabase.fetchDirectory)
        while try await directory.next(isolation: #isolation) != settled {}
        let shown = Writes.milliseconds(clock.now - written)

        for (before, after) in zip(alone, followed) {
            print(
                "StreamWriteCost: \(before.name): \(Self.rounded(before.milliseconds)) ms with no stream, "
                    + "\(Self.rounded(after.milliseconds)) ms with \(screens.count) followed")
        }
        print("StreamWriteCost: the mailbox list has a write's counts \(Self.rounded(shown)) ms after it began")
    }

    /// To a tenth of a millisecond.
    private static func rounded(_ milliseconds: Double) -> String {
        "\((milliseconds * 10).rounded() / 10)"
    }
}
