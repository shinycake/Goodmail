import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// A label's mailbox counts its unread threads from the copy of the thread's unread flag on each label row
/// (ADR-048), so the copy has to follow the thread through every write that marks it or files it, and a database
/// from before the copy gets one.
struct UnreadCopyTests {
    private let url = FileManager.default.temporaryDirectory
        .appending(path: "UnreadCopyTests-\(UUID().uuidString)")
        .appending(path: "mail.sqlite")
    private let account = AccountID(rawValue: "a1")
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let filed: Set<String> = [SystemLabel.inbox, SystemLabel.starred]

    private func thread(_ id: String, unread: Bool, labels: Set<String> = filed) -> ThreadSummary {
        ThreadSummary(
            id: ThreadSummary.ID(accountID: account, threadID: id), subject: "Subject \(id)", snippet: "",
            sender: Contact(name: nil, address: "\(id)@example.com"), date: Self.now, isUnread: unread,
            messageCount: 1, labelIDs: labels)
    }

    private func openWithThreads(_ threads: [ThreadSummary]) throws -> MailDatabase {
        let database = try MailDatabase(url: url)
        try database.save(Account(id: account, email: "me@example.com", color: .teal, service: .gmail))
        try database.upsert(threads)
        return database
    }

    private func intent(_ action: ThreadAction, on thread: String) -> OutboxIntent {
        OutboxIntent(threadID: thread, action: action, createdAt: Self.now)
    }

    /// The unread count of each system mailbox that has one, as the sidebar shows them, with the label rows checked
    /// against their threads on the way.
    private func unread(in database: MailDatabase) throws -> [String: Int] {
        #expect(try database.labelRowsOutOfStep() == 0)
        let counts = try database.read { db in try MailDatabase.fetchDirectory(db) }.unreadCounts
        return Dictionary(
            uniqueKeysWithValues: counts.compactMap { mailbox, count in
                mailbox.accountID == nil ? mailbox.labelID.map { ($0, count) } : nil
            })
    }

    @Test func aThreadMarkedReadFromTheOutboxLeavesTheCountOfEachOfItsLabels() throws {
        let database = try openWithThreads([thread("marked", unread: true), thread("other", unread: true)])
        #expect(try unread(in: database) == [SystemLabel.inbox: 2, SystemLabel.starred: 2])

        _ = try database.enqueue([intent(.markRead(true), on: "marked")], account: account)

        #expect(try unread(in: database) == [SystemLabel.inbox: 1, SystemLabel.starred: 1])
    }

    @Test func aThreadMarkedUnreadFromTheOutboxJoinsTheCountOfEachOfItsLabels() throws {
        let database = try openWithThreads([thread("marked", unread: false), thread("other", unread: false)])
        #expect(try unread(in: database).isEmpty)

        _ = try database.enqueue([intent(.markRead(false), on: "marked")], account: account)

        #expect(try unread(in: database) == [SystemLabel.inbox: 1, SystemLabel.starred: 1])
    }

    @Test(arguments: [true, false])
    func aSyncThatMarksAThreadMarksItInEachOfItsLabels(unread isUnread: Bool) throws {
        let database = try openWithThreads([thread("synced", unread: !isUnread)])

        try database.apply(StoreChanges(accountID: account, upserts: [thread("synced", unread: isUnread)]))

        #expect(try unread(in: database) == (isUnread ? [SystemLabel.inbox: 1, SystemLabel.starred: 1] : [:]))
    }

    @Test func aSyncThatBringsAnUnreadThreadCountsItInEachOfItsLabels() throws {
        let database = try openWithThreads([])

        try database.apply(StoreChanges(accountID: account, upserts: [thread("new", unread: true)]))

        #expect(try unread(in: database) == [SystemLabel.inbox: 1, SystemLabel.starred: 1])
    }

    /// A label a sync adds to an unread thread is written when the thread's own row doesn't change at all.
    @Test func aSyncThatRefilesAnUnreadThreadMovesItsCount() throws {
        let database = try openWithThreads([thread("moved", unread: true)])

        try database.upsert([thread("moved", unread: true, labels: [SystemLabel.starred, SystemLabel.sent])])

        #expect(try unread(in: database) == [SystemLabel.starred: 1, SystemLabel.sent: 1])
    }

    /// The label is added and the thread marked in one write, as a sync that finds both changed.
    @Test func aSyncThatRefilesAThreadAndMarksItKeepsEveryLabelRight() throws {
        let database = try openWithThreads([thread("moved", unread: true)])

        try database.upsert([thread("moved", unread: false, labels: [SystemLabel.starred, SystemLabel.sent])])
        #expect(try unread(in: database).isEmpty)

        try database.upsert([thread("moved", unread: true, labels: [SystemLabel.inbox, SystemLabel.sent])])
        #expect(try unread(in: database) == [SystemLabel.inbox: 1, SystemLabel.sent: 1])
    }

    @Test func aLabelAddedFromTheOutboxCountsItsUnreadThread() throws {
        let database = try openWithThreads([thread("starred", unread: true, labels: [SystemLabel.inbox])])

        _ = try database.enqueue([intent(.star(true), on: "starred")], account: account)

        #expect(try unread(in: database) == [SystemLabel.inbox: 1, SystemLabel.starred: 1])
    }

    @Test func aLabelRemovedFromTheOutboxStopsCountingItsUnreadThread() throws {
        let database = try openWithThreads([thread("archived", unread: true)])

        _ = try database.enqueue([intent(.archive, on: "archived")], account: account)

        #expect(try unread(in: database) == [SystemLabel.starred: 1])
    }

    /// One action that both files and marks, as Trash does to an unread thread in some accounts' settings.
    @Test func anActionThatRefilesAndMarksAtOnceKeepsEveryLabelRight() throws {
        let database = try openWithThreads([thread("both", unread: true, labels: [SystemLabel.inbox])])

        _ = try database.enqueue(
            [intent(.modifyLabels(add: [SystemLabel.sent], remove: [SystemLabel.unread]), on: "both")],
            account: account)
        #expect(try unread(in: database).isEmpty)

        _ = try database.enqueue(
            [intent(.modifyLabels(add: [SystemLabel.unread, SystemLabel.starred], remove: []), on: "both")],
            account: account)
        #expect(
            try unread(in: database) == [SystemLabel.inbox: 1, SystemLabel.sent: 1, SystemLabel.starred: 1])
    }

    /// Any write that marks a thread without rewriting its labels.
    @Test func aThreadMarkedWithoutItsLabelsIsMarkedInThemToo() throws {
        let database = try openWithThreads([thread("marked", unread: true)])

        try database.writeUnannounced { db in try db.execute(sql: "UPDATE thread SET isUnread = 0") }

        #expect(try unread(in: database).isEmpty)
    }

    enum Removal: CaseIterable, Sendable {
        case bySync, fromTheOutbox, withItsAccount
    }

    @Test(arguments: Removal.allCases) func aDeletedThreadLeavesNoCount(_ removal: Removal) throws {
        let database = try openWithThreads([
            thread("deleted", unread: true, labels: [SystemLabel.trash]), thread("kept", unread: true),
        ])
        #expect(try unread(in: database)[SystemLabel.trash] == 1)

        switch removal {
        case .bySync: try database.apply(StoreChanges(accountID: account, deletions: ["deleted"]))
        case .fromTheOutbox: _ = try database.enqueue([intent(.deleteForever, on: "deleted")], account: account)
        case .withItsAccount: try database.removeAccount(account)
        }

        let kept = removal == .withItsAccount ? [:] : [SystemLabel.inbox: 1, SystemLabel.starred: 1]
        #expect(try unread(in: database) == kept)
        #expect(
            try database.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM threadLabel WHERE threadID = 'deleted'")
            } == 0)
    }

    /// A fetch that began before a queued action was sent brings the thread as the server still had it; the action
    /// is applied again on top (ADR-008), and the label rows have to end as the thread does.
    @Test func aRefetchThatPredatesQueuedActionsEndsWithThemApplied() throws {
        let database = try openWithThreads([thread("queued", unread: true, labels: [SystemLabel.inbox])])
        _ = try database.enqueue(
            [intent(.markRead(true), on: "queued"), intent(.star(true), on: "queued")], account: account)
        #expect(try unread(in: database).isEmpty)

        try database.apply(
            StoreChanges(
                accountID: account, upserts: [thread("queued", unread: true, labels: [SystemLabel.inbox])],
                fetchedAt: Self.now))

        #expect(try unread(in: database).isEmpty)
        #expect(try database.thread(ThreadSummary.ID(accountID: account, threadID: "queued"))?.labelIDs == Self.filed)

        _ = try database.enqueue([intent(.markRead(false), on: "queued")], account: account)
        try database.apply(
            StoreChanges(
                accountID: account, upserts: [thread("queued", unread: false, labels: [SystemLabel.inbox])],
                fetchedAt: Self.now))

        #expect(try unread(in: database) == [SystemLabel.inbox: 1, SystemLabel.starred: 1])
    }

    /// Each label row's rowid breaks ties between threads of one date (`ThreadSelection.Order`), so the rows keep
    /// theirs: a mailbox must not reshuffle because the app was updated.
    @Test func aDatabaseFromBeforeTheCopyGetsOneAndKeepsEachMailboxsOrder() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path)
        try MailDatabase.migrator.migrate(pool, upTo: "v40-accounts-revision")
        let labelRows = "SELECT rowid, threadID, labelID FROM threadLabel ORDER BY rowid"
        let before = try pool.write { db in
            try db.execute(
                sql: "INSERT INTO account (id, email, color, createdAt) VALUES (?, 'me@example.com', 'teal', ?)",
                arguments: [account.rawValue, Self.now])
            for (id, isUnread) in [("first", true), ("second", false), ("third", true), ("fourth", false)] {
                try db.execute(
                    sql: """
                        INSERT INTO thread (accountID, id, subject, snippet, senderAddress, date, isUnread, messageCount)
                        VALUES (?, ?, '', '', 'sender@example.com', ?, ?, 1)
                        """,
                    arguments: [account.rawValue, id, Self.now, isUnread])
            }
            // Out of the threads' order and with a gap, as label rows written and removed over time are.
            for (thread, label) in [
                ("third", SystemLabel.inbox), ("first", SystemLabel.inbox), ("second", SystemLabel.sent),
                ("fourth", SystemLabel.inbox), ("second", SystemLabel.inbox), ("first", SystemLabel.starred),
            ] {
                try db.execute(
                    sql: "INSERT INTO threadLabel (accountID, threadID, labelID, date) VALUES (?, ?, ?, ?)",
                    arguments: [account.rawValue, thread, label, Self.now])
            }
            try db.execute(sql: "DELETE FROM threadLabel WHERE labelID = ?", arguments: [SystemLabel.sent])
            return try Row.fetchAll(db, sql: labelRows).map { "\($0)" }
        }
        try pool.close()

        let database = try MailDatabase(url: url)

        #expect(try database.read { db in try Row.fetchAll(db, sql: labelRows).map { "\($0)" } } == before)
        #expect(try unread(in: database) == [SystemLabel.inbox: 2, SystemLabel.starred: 1])
        #expect(
            try database.threads(in: .inbox, limit: 50).map(\.id.threadID) == ["second", "fourth", "first", "third"])
        // And the copy is kept from here on.
        try database.upsert([thread("second", unread: true, labels: [SystemLabel.inbox])])
        #expect(try unread(in: database) == [SystemLabel.inbox: 3, SystemLabel.starred: 1])
    }

    /// What the schema holds of the label rows and of whatever names them.
    private static let labelSchema = """
        SELECT type || ' ' || name || ': ' || ifnull(sql, '') FROM sqlite_master
        WHERE tbl_name = 'threadLabel' OR sql LIKE '%threadLabel%' ORDER BY type, name
        """

    /// v41 adds the column to the table where it stands, so a database that came through it and one made now hold
    /// the same table, indexes and triggers, and a mailbox of any size is ready as soon as its unread rows are marked.
    @Test func aDatabaseFromBeforeTheCopyEndsWithTheSchemaOfANewOne() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path)
        try MailDatabase.migrator.migrate(pool, upTo: "v40-accounts-revision")
        try pool.close()

        let migrated = try MailDatabase(url: url)
        let fresh = try MailDatabase(url: url.deletingLastPathComponent().appending(path: "fresh.sqlite"))

        let schema = try migrated.read { db in try String.fetchAll(db, sql: Self.labelSchema) }
        #expect(schema == (try fresh.read { db in try String.fetchAll(db, sql: Self.labelSchema) }))
        #expect(schema.contains { $0.hasPrefix("index threadLabel_unread:") })
        #expect(schema.contains { $0.hasPrefix("trigger threadLabel_followsThreadUnread:") })
        #expect(schema.contains { $0.hasPrefix("trigger threadLabel_followsThreadDate:") })
    }

    /// The foreign key lets no label row outlive its thread, but v41 doesn't lean on that: a row it finds without
    /// one stays as it was, read, so no mailbox counts it.
    @Test func aLabelRowWithoutAThreadComesThroughReadAndIsCountedNowhere() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pool = try DatabasePool(path: url.path)
        try MailDatabase.migrator.migrate(pool, upTo: "v40-accounts-revision")
        try pool.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA foreign_keys = OFF")
            try db.execute(
                sql: "INSERT INTO account (id, email, color, createdAt) VALUES (?, 'me@example.com', 'teal', ?)",
                arguments: [account.rawValue, Self.now])
            try db.execute(
                sql: "INSERT INTO threadLabel (accountID, threadID, labelID, date) VALUES (?, 'gone', ?, ?)",
                arguments: [account.rawValue, SystemLabel.inbox, Self.now])
        }
        try pool.close()

        let database = try MailDatabase(url: url)

        let flags = try database.read { db in try Bool.fetchAll(db, sql: "SELECT isUnread FROM threadLabel") }
        #expect(flags == [false])
        #expect(try database.read { db in try MailDatabase.fetchDirectory(db) }.unreadCounts.isEmpty)
    }

    /// Every kind of write the store makes, in the order a mailbox lives through them.
    @Test func theCopyHoldsAsTheAuditedMailboxFillsAndEmpties() throws {
        let box = try AuditedMailbox()
        for (step, write) in (box.filling + box.emptying).enumerated() {
            try write()
            try #require(try box.database.labelRowsOutOfStep() == 0, "after write \(step)")
        }
    }
}
