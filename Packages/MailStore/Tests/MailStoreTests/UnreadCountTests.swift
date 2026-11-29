import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// The unread counts of the sidebar, the badge, the categories and the watch, on the 50,000-thread `Corpus`: a
/// label's mailbox counts from its own unread rows (`threadLabel_unread`) and All Mail from the unread threads
/// (`thread_unread`), both v42, so each costs what is unread in that mailbox: not what the mailbox holds, and not
/// what is unread in the others.
struct UnreadCountTests {
    private typealias Shape = MailboxQueryPlanTests.Shape

    private let database: MailDatabase

    init() throws {
        database = try Corpus.shared.get()
    }

    /// The statements `work` runs that count.
    private func counts(_ work: @escaping (Database) throws -> Void) throws -> [QueryPlan] {
        try database.read { db in
            try QueryPlan.plans(db) { try work(db) }.filter { $0.sql.contains("COUNT(*)") }
        }
    }

    /// The label's rows are read from its unread ones alone, from the index without the rows themselves, and each
    /// thread is at most looked up by its key: nothing walks the label's rows, the threads or the unread threads.
    private func readsTheLabelsUnreadRows(_ plan: QueryPlan) -> Bool {
        let labelSteps = plan.steps.filter { $0.hasPrefix("SEARCH threadLabel ") || $0.hasPrefix("SCAN threadLabel") }
        let threadSteps = plan.steps.filter { $0.hasPrefix("SEARCH thread ") || $0.hasPrefix("SCAN thread") }
            .filter { !labelSteps.contains($0) }
        return labelSteps.count == 1
            && labelSteps.allSatisfy { $0.hasPrefix("SEARCH threadLabel USING COVERING INDEX threadLabel_unread (") }
            && threadSteps.allSatisfy {
                $0 == "SEARCH thread USING COVERING INDEX sqlite_autoindex_thread_1 (accountID=? AND id=?)"
            }
            && !plan.sorts
    }

    /// Every read of `thread` goes through the unread ones, and nothing reads a label's rows but to look one thread
    /// up in them.
    private func readsTheUnreadThreads(_ plan: QueryPlan) -> Bool {
        plan.reads("thread", through: "thread_unread") && !plan.scans("thread", exceptThrough: "thread_unread")
            && !plan.steps.contains { $0.hasPrefix("SEARCH thread ") && !$0.contains("thread_unread") }
            && !plan.scans("threadLabel") && !plan.reads("threadLabel", through: "threadLabel_byLabelDate")
            && !plan.reads("threadLabel", through: "threadLabel_byLabel")
    }

    @Test(arguments: MailboxQueryPlanTests.Shape.all)
    func aMailboxCountsItsUnreadThreadsFromTheUnreadOnesItHolds(_ shape: MailboxQueryPlanTests.Shape) throws {
        let query = shape.query
        let expected = (0..<Corpus.threadCount).map(Corpus.thread).count { shape.holds($0) && $0.isUnread }
        #expect(try database.read { db in try query.unreadCount(in: db) } == expected)
        let plans = try counts { db in _ = try query.unreadCount(in: db) }
        #expect(plans.count == 1)
        for plan in plans {
            switch query.order {
            case .label: #expect(readsTheLabelsUnreadRows(plan), "\(plan)")
            case .thread: #expect(readsTheUnreadThreads(plan), "\(plan)")
            }
        }
    }

    /// A label's mailbox in one account goes straight to that account's unread rows.
    @Test func aMailboxOfOneAccountCountsOnlyThatAccountsUnreadRows() throws {
        let inbox = Mailbox(labelID: SystemLabel.inbox, accountID: Corpus.accounts[0])
        let plans = try counts { db in _ = try MailDatabase.threadSelection(in: inbox).unreadCount(in: db) }
        #expect(plans.count == 1)
        for plan in plans {
            #expect(
                plan.steps.first
                    == "SEARCH threadLabel USING COVERING INDEX threadLabel_unread (labelID=? AND accountID=?)",
                "\(plan)")
        }
    }

    @Test func theSidebarsCountsReadTheUnreadRows() throws {
        let directory = try database.read { db in try MailDatabase.fetchDirectory(db) }
        let threads = (0..<Corpus.threadCount).map(Corpus.thread)
        for mailbox in [
            Mailbox.inbox, .starred, .allMail, Mailbox(labelID: SystemLabel.inbox, accountID: Corpus.accounts[0]),
        ] {
            let expected = threads.count { thread in
                (mailbox.accountID != nil || Corpus.inFocus.contains(thread.id.accountID))
                    && mailbox.contains(thread) && thread.isUnread
            }
            #expect(directory.unreadCounts[mailbox] ?? 0 == expected, "\(mailbox)")
        }

        let plans = try counts { db in _ = try MailDatabase.fetchDirectory(db) }
        // Each label's, and All Mail's; the scheduled and the snoozed read no thread.
        let ofThreads = plans.filter { $0.sql.contains("thread") }
        #expect(ofThreads.count == 2)
        // Every label's unread rows, in the index's order, so grouping them sorts nothing.
        let labels = try #require(ofThreads.first)
        #expect(labels.steps == ["SCAN threadLabel USING COVERING INDEX threadLabel_unread"], "\(labels)")
        let allMail = try #require(ofThreads.last)
        #expect(readsTheUnreadThreads(allMail), "\(allMail)")
    }

    @Test func theBadgeReadsTheUnreadRows() throws {
        let plans = try counts { db in _ = try MailDatabase.badgeCount(in: db) }
        #expect(plans.count == Corpus.inFocus.count)
        for plan in plans { #expect(readsTheLabelsUnreadRows(plan), "\(plan)") }
    }

    @Test func theGlancesCountsReadTheUnreadRows() throws {
        let glance = try database.read { db in try MailDatabase.inboxGlance(limit: 50, in: db) }
        let threads = (0..<Corpus.threadCount).map(Corpus.thread)
        for account in Corpus.inFocus {
            let expected = threads.count { $0.id.accountID == account && Mailbox.inbox.contains($0) && $0.isUnread }
            #expect(glance.unread[account] ?? 0 == expected)
        }

        let plans = try counts { db in _ = try MailDatabase.inboxGlance(limit: 50, in: db) }
        #expect(plans.count == 1)
        for plan in plans { #expect(readsTheLabelsUnreadRows(plan), "\(plan)") }
    }

    @Test func theGlancesPinnedThreadsAreFoundFromThePins() throws {
        let plans = try database.read { db in
            try QueryPlan.plans(db) { _ = try MailDatabase.inboxGlance(limit: 50, in: db) }
                .filter { $0.sql.contains("FROM pin)") }
        }
        #expect(plans.count == 1)
        for plan in plans {
            #expect(plan.reads("thread", through: "sqlite_autoindex_thread_1"), "\(plan)")
            #expect(!plan.reads("threadLabel", through: "threadLabel_byLabelDate"), "\(plan)")
        }
    }

    /// The smart mailboxes count over the unread threads of All Mail, read as list rows.
    @Test func theSmartMailboxesCountsReadTheUnreadThreads() throws {
        let unread = SmartMailbox.ID(rawValue: "unread")
        let plans = try database.read { db in
            try QueryPlan.plans(db) {
                let counted = try SmartMatch(db, mailboxNames: [:], context: MailCondition.Context())
                    .threads(meeting: [unread: .flag(.unread, true)], unreadOnly: true)
                let expected = (0..<Corpus.threadCount).map(Corpus.thread)
                    .filter { Corpus.inFocus.contains($0.id.accountID) && Mailbox.allMail.contains($0) && $0.isUnread }
                #expect(counted[unread]?.map(\.id) == expected.map(\.id))
            }
            .filter { $0.sql.contains("thread.isUnread") }
        }
        #expect(plans.count == 1)
        for plan in plans { #expect(readsTheUnreadThreads(plan), "\(plan)") }
    }

    /// Its unread sum; the sums of the Inbox, Trash and Spam read each of those whole (`HandlingMark`).
    @Test func theHandledAlertsMarkSumsTheUnreadThreadsFromTheirIndex() throws {
        let plans = try counts { db in _ = try HandlingMark(in: db) }
        let unread = try #require(plans.first)
        #expect(unread.steps.count == 1 && unread.reads("thread", through: "thread_unread"), "\(unread)")
    }
}
