import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// Every stream of `MailFollowing`, held to the tables it names (ADR-048). A stream is read again only when a write
/// touches a table it named, so one it reads without naming would leave a screen stale, and nothing else would say
/// so. Here each stream is followed under the audit, over a mailbox in every state its query branches on, and a
/// write that changes its answer has to reach it.
@Suite(.auditedStreams)
struct StreamTablesTests {
    private typealias Box = AuditedMailbox

    /// One stream, and a write that changes what it emits in a filled `AuditedMailbox`.
    struct Followed: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// Starts the stream in the database and keeps it going for as long as the result is kept.
        let start: @Sendable (MailDatabase) -> any Sendable
        /// Follows the stream, makes the change in the same database, and holds the stream to hearing it. Nothing
        /// here waits for what may never come: whether the write reached the stream is known as the write returns
        /// (`StreamAudit.writesHeard`), and only a stream that heard a write that changed its answer is waited on
        /// for the next value.
        let hearsItsOwnWrite: @Sendable (MailDatabase) async throws -> Void
        /// Follows the stream in the first database, makes the change through the second, as another process
        /// would, and waits for the stream to emit again. A stream that doesn't hear the change never returns, so
        /// the test that asks has a time limit.
        let emitsAfterAnothersWrite: @Sendable (MailDatabase, MailDatabase) async throws -> Void

        init<Value: Equatable & Sendable>(
            _ name: String, _ stream: @escaping @Sendable (MailDatabase) -> AsyncThrowingStream<Value, any Error>,
            changedBy change: @escaping @Sendable (MailDatabase) throws -> Void
        ) {
            testDescription = name
            start = { stream($0) }
            hearsItsOwnWrite = { database in
                let audit = try #require(StreamAudit.current)
                let (before, values) = try await Self.following(stream(database), under: audit)
                let heard = audit.writesHeard
                try change(database)
                try #require(audit.writesHeard > heard, "the write touches a table the stream follows")
                var fresh = stream(database).makeAsyncIterator()
                let after = try #require(try await fresh.next())
                try #require(after != before, "the write changes the stream's answer")
                var later = values
                _ = try #require(try await later.next())
            }
            emitsAfterAnothersWrite = { followed, written in
                let audit = try #require(StreamAudit.current)
                var (_, values) = try await Self.following(stream(followed), under: audit)
                try change(written)
                _ = try #require(try await values.next())
            }
        }

        /// The stream's first value and what comes after, once the stream follows its tables. The first value
        /// arrives before that, and a write made in between is read as the stream starts, whatever it follows: a
        /// stream that followed nothing would still emit after it.
        private static func following<Value: Sendable>(
            _ stream: AsyncThrowingStream<Value, any Error>, under audit: StreamAudit
        ) async throws -> (first: Value, later: AsyncThrowingStream<Value, any Error>.Iterator) {
            var values = stream.makeAsyncIterator()
            let first = try #require(try await values.next())
            for await _ in audit.following { break }
            return (first, values)
        }

        /// Every public stream. `everyStreamInTheSourcesIsHere` counts them against the sources.
        static let all: [Followed] = [
            Followed(
                "addedEvents(inThread:)", { $0.addedEvents(inThread: Box.id("h0")) },
                changedBy: {
                    try $0.add(
                        AddedEvent(start: Box.anHourIn, title: "Coffee", isAllDay: false), to: Box.id("h0"),
                        now: Box.anHourIn)
                }),
            Followed(
                "accountsAndSignatures", { $0.accountsAndSignatures() },
                changedBy: { _ = try $0.storeSignature("Another", for: Box.home.id) }),
            Followed(
                "mailboxDirectory", { $0.mailboxDirectory() },
                changedBy: { try $0.upsert([Box.thread("h3", unread: true)]) }),
            Followed(
                "badgeCounts", { $0.badgeCounts() }, changedBy: { try $0.setBadgeSource(.off, for: Box.work.id) }),
            Followed(
                "categoryUnreadCounts", { $0.categoryUnreadCounts(in: .inbox) },
                changedBy: {
                    try $0.upsert([
                        Box.thread("h1", unread: true, labels: [SystemLabel.inbox, InboxCategory.social.labelID])
                    ])
                }),
            Followed(
                "handlingChanges", { $0.handlingChanges() },
                changedBy: { _ = try $0.enqueue([Box.intent(.archive, on: "h4")], account: Box.home.id) }),
            Followed(
                "inboxGlance", { $0.inboxGlance(limit: 2) }, changedBy: { try $0.setPins([Box.id("h4"): true]) }),
            Followed(
                "messages(inThread:)", { $0.messages(inThread: Box.id("h0")) },
                changedBy: { try $0.save([Box.message("m9", in: "h0", body: "Thanks.")], inThread: Box.id("h0")) }),
            Followed(
                "failedMessages", { $0.failedMessages() },
                changedBy: { try $0.enqueue(Box.outgoing(delivery: .failed(.rejected))) }),
            Followed(
                "scheduledMessages", { $0.scheduledMessages() },
                changedBy: { try $0.enqueue(Box.outgoing(purpose: .scheduledSend)) }),
            Followed(
                "outgoingMessages(inThread:)", { $0.outgoingMessages(inThread: Box.id("h0")) },
                changedBy: { try $0.enqueue(Box.outgoing(inThread: "h0")) }),
            Followed(
                "ownLists", { $0.ownLists() },
                changedBy: {
                    try $0.apply(
                        StoreChanges(
                            accountID: Box.home.id, labels: [MailLabel(id: "Label_new", name: "New", kind: .user)]))
                }),
            Followed(
                "pinnedThreads", { $0.pinnedThreads() }, changedBy: { try $0.setPins([Box.id("h3"): true]) }),
            // Found through a cached body alone, so through `message` and its index.
            Followed(
                "search", { $0.search("quarterly") },
                changedBy: {
                    try $0.save([Box.message("m9", in: "h2", body: "The quarterly report.")], inThread: Box.id("h2"))
                }),
            // A watch falling due brings its conversation to the top of the Inbox.
            Followed(
                "related", { $0.related(["quarterly", "invoice"]) },
                changedBy: {
                    try $0.save([Box.message("m9", in: "h2", body: "The quarterly report.")], inThread: Box.id("h2"))
                }),
            Followed(
                "inboxSuggestions(in:now:)",
                { $0.inboxSuggestions(in: .inbox) { Box.anHourIn.addingTimeInterval(24 * 3600) } },
                changedBy: {
                    try $0.recordTriage(
                        ["h2", "h4"].map {
                            Triage.Ruled(
                                thread: Box.id($0), date: Box.thread($0).date,
                                facts: Triage.Facts(origin: .personal, hasCode: true))
                        })
                }),
            Followed(
                "unansweredThreads(in:)", { $0.unansweredThreads(in: .inbox) },
                changedBy: {
                    try $0.startReplyWatches([
                        ReplyWatch(thread: Box.id("h0"), sentAt: Box.anHourIn, state: .due)
                    ])
                }),
            Followed(
                "vipList", { $0.vipList() }, changedBy: { try $0.setVIP(try Box.sender("w0@example.com"), true) }),
            // The VIPs box counts a sender's unread conversation once they are one.
            Followed(
                "smartMailboxDirectory", { $0.smartMailboxDirectory() },
                changedBy: { try $0.setVIP(try Box.sender("h0@example.com"), true) }),
            // In the box through a cached body alone.
            Followed(
                "threads(inSmartMailbox:)", { $0.threads(inSmartMailbox: Box.invoices.id) },
                changedBy: {
                    try $0.save([Box.message("m9", in: "h3", body: "Your invoice.")], inThread: Box.id("h3"))
                }),
            // The thread a snooze is for, changing under it.
            Followed(
                "snoozedThreads", { $0.snoozedThreads() },
                changedBy: { try $0.upsert([Box.thread("h6", unread: true, labels: [])]) }),
            Followed(
                "wokenThreads", { $0.wokenThreads() },
                changedBy: { try $0.setSnoozes([Box.id("h3"): .woke(at: Box.anHourIn)]) }),
            Followed(
                "labels(ofThread:)", { $0.labels(ofThread: Box.id("h0")) },
                changedBy: { _ = try $0.enqueue([Box.intent(.archive, on: "h0")], account: Box.home.id) }),
            // Held below the window, which only the pins and the snoozes say.
            Followed(
                "threads(in:window:)", { $0.threads(in: .inbox, window: .newest(2)) },
                changedBy: { try $0.setPins([Box.id("h4"): true]) }),
            Followed(
                "threads(in:category:unsorted:window:)",
                { $0.threads(in: .inbox, category: .primary, window: .newest(2)) },
                changedBy: { try $0.setSnoozes([Box.id("h4"): .woke(at: Box.anHourIn)]) }),
            Followed(
                "threadsHoldingAttachments", { $0.threadsHoldingAttachments() },
                changedBy: {
                    let files = [Attachment(id: "1", filename: "a.pdf", mimeType: "application/pdf", size: 1)]
                    try $0.save(
                        [Box.message("m9", in: "h2", body: "Attached.", files: files)], inThread: Box.id("h2"))
                }),
        ]
    }

    @Test(arguments: Followed.all)
    func aStreamReadsOnlyTheTablesItNamesAndHearsAWriteThatChangesItsAnswer(_ stream: Followed) async throws {
        let box = try AuditedMailbox.filled()
        try await stream.hearsItsOwnWrite(box.database)
    }

    /// The other process's write reaches every stream through `MailDatabase`'s re-check of the whole database.
    @Test(.timeLimit(.minutes(1)), arguments: Followed.all)
    func aStreamEmitsAfterAnotherProcessesWrite(_ stream: Followed) async throws {
        let box = try AuditedMailbox.filled()
        try await stream.emitsAfterAnothersWrite(box.database, try box.otherProcess())
    }

    /// The streams asked other ways, where the question changes how the query is written.
    private static let otherQuestions: [@Sendable (MailDatabase) -> any Sendable] = [
        { $0.threads(in: .allMail, window: .newest(2)) },
        { $0.threads(in: Mailbox(labelID: SystemLabel.inbox, accountID: Box.home.id), window: .whole) },
        { $0.threads(in: Mailbox(labelID: nil, accountID: Box.work.id), window: .newest(1)) },
        { $0.threads(in: .inbox, category: .social, unsorted: [Box.work.id], window: .newest(1)) },
        { $0.threads(in: .inbox, category: .primary, unsorted: [Box.work.id], window: .whole) },
        { $0.categoryUnreadCounts(in: Mailbox(labelID: SystemLabel.inbox, accountID: Box.home.id)) },
        { $0.categoryUnreadCounts(in: .inbox, unsorted: [Box.work.id]) },
        { $0.search("is:starred is:unread from:sender subject:subject invoice", including: [Box.id("h6")]) },
        { $0.search("is:read") },
        { $0.search("", including: [Box.id("h1")]) },
        { $0.search("has:attachment") },
        { $0.threads(inSmartMailbox: SmartMailbox.ID(rawValue: "vips")) },
        { $0.threads(inSmartMailbox: SmartMailbox.ID(rawValue: "unread")) },
        { $0.threads(inSmartMailbox: SmartMailbox.ID(rawValue: "deleted")) },
        { $0.smartMailboxDirectory(mailboxNames: [SystemLabel.inbox: "Inbox"]) },
        { $0.inboxGlance(limit: 50) },
        { $0.labels(ofThread: Box.id("missing")) },
        { $0.messages(inThread: Box.id("h1")) },
        { $0.outgoingMessages(inThread: Box.id("w0", in: Box.work)) },
    ]

    /// Each stream's query takes its other branches as the mailbox fills and empties under it, and after every write
    /// the audit records again what every one of them reads.
    @Test func everyStreamReadsOnlyTheTablesItNamesAsTheMailboxFillsAndEmpties() throws {
        let audit = try #require(StreamAudit.current)
        let box = try AuditedMailbox()
        let streams = Followed.all.map { $0.start(box.database) } + Self.otherQuestions.map { $0(box.database) }
        for write in box.filling + box.emptying {
            try write()
            let violations = audit.violations()
            try #require(violations.isEmpty, "\(violations.map(\.description).sorted())")
        }
        withExtendedLifetime(streams) {}
    }

    /// Counts the calls that start a stream, in every source file of the package however deep, against the list
    /// above. It catches a stream added with no entry here; a stream whose entry asks it nothing its query
    /// branches on is still for whoever adds it to see.
    @Test func everyStreamInTheSourcesIsHere() throws {
        let sources = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/MailStore")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
        let streams = try files.reduce(0) { count, file in
            count
                + (try String(contentsOf: file, encoding: .utf8)).components(separatedBy: "followed.observe(").count - 1
        }
        #expect(files.count > 50, "the sources were found")
        #expect(streams == Followed.all.count, "a stream added to the sources is audited here too")
    }

    @Test func everyTableAStreamCanNameIsInTheSchema() throws {
        let box = try AuditedMailbox()
        let tables = try box.database.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(Set(tables).isSuperset(of: StoredTable.allCases.map(\.rawValue)))
    }
}
