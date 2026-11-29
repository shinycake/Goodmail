import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// Mail asked for by key is looked up in an index, on the 50,000-thread `Corpus`: threads by their primary key and
/// cached messages by their thread, each key bound as a row value (`BoundList.threadKeys`).
struct KeyLookupPlanTests {
    private let database: MailDatabase
    private let ids = (0..<200).map { Corpus.thread($0 * 37).id }

    init() throws {
        database = try Corpus.shared.get()
    }

    /// The plans of the statements `work` runs that read `table`.
    private func plans(reading table: String, _ work: @escaping (Database) throws -> Void) throws -> [QueryPlan] {
        try database.read { db in
            try QueryPlan.plans(db) { try work(db) }.filter { $0.sql.contains("FROM \(table)") }
        }
    }

    @Test func threadsByKeyAreLookedUpInThePrimaryKey() throws {
        #expect(try database.threads(ids).map(\.id) == ids, "newest first, as the corpus numbers them")
        let plans = try plans(reading: "thread") { db in _ = try MailDatabase.threads(ids, in: db) }
        #expect(plans.count == 1)
        for plan in plans {
            #expect(plan.reads("thread", through: "sqlite_autoindex_thread_1") && !plan.scans("thread"), "\(plan)")
        }
    }

    @Test func aSearchLooksItsProvidersMatchesUpByKey() throws {
        let query = try #require(try MailDatabase.searchQuery("", including: ids))
        let plans = try plans(reading: "thread") { db in
            _ = try MailDatabase.fetchThreads(db, query: query, limit: MailDatabase.searchLimit + ids.count)
        }
        #expect(plans.count == 1)
        for plan in plans {
            #expect(plan.reads("thread", through: "sqlite_autoindex_thread_1") && !plan.scans("thread"), "\(plan)")
        }
    }

    @Test func theCachedMessagesOfThreadsAreLookedUpByThread() throws {
        // A condition on the body, which no thread's own row settles, so every thread's cached messages are read.
        let invoices: MailCondition = .text(.body, .contains("invoice"))
        let context = MailCondition.Context(now: Date(timeIntervalSince1970: 1_800_000_000))
        let plans = try plans(reading: "message") { db in
            _ = try MailDatabase.messageFacts(inThreads: ids, mailboxNames: [:], in: db)
            _ = try SmartMatch(db, mailboxNames: [:], context: context)
                .threads(meeting: [SmartMailbox.ID(rawValue: "invoices"): invoices], unreadOnly: true)
        }
        #expect(plans.count == 2)
        for plan in plans {
            #expect(plan.reads("message", through: "message_byThread") && !plan.scans("message"), "\(plan)")
        }
    }

    /// The order names the rowid so that messages of one date stay as stored (`messagesOfThread`), and still comes
    /// straight off the index.
    @Test func aThreadsMessagesComeInOrderWithoutSorting() throws {
        let plans = try plans(reading: "message") { db in
            _ = try String.fetchAll(
                db, sql: MailDatabase.messagesOfThread, arguments: [ids[0].accountID.rawValue, ids[0].threadID])
        }
        #expect(plans.count == 1)
        for plan in plans {
            #expect(plan.reads("message", through: "message_byThread") && !plan.scans("message"), "\(plan)")
            #expect(!plan.sorts, "\(plan)")
        }
    }
}
