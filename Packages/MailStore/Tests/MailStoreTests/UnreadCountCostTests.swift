import Foundation
import GRDB
import MailCore
import Testing

@testable import MailStore

/// What the unread counts cost, and what keeping them costs a write, on three mailboxes (ADR-048). It prints its
/// timings and holds them to nothing: they vary too much from one machine and one run to the next. The plans that
/// make them so are held by `UnreadCountTests`.
///
/// It runs only with `GOODMAIL_PERF` set, as the app's performance tests do, and alone
/// (`GOODMAIL_PERF=1 swift test --filter UnreadCountCostTests`). Its mailboxes are timed one after another, so
/// none is timed while another is being built.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["GOODMAIL_PERF"] != nil), .serialized)
struct UnreadCountCostTests {
    /// A mailbox over three accounts, the third hidden by the Focus, laid out as `Corpus` is.
    enum Profile: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// 50,000 threads, one in a hundred unread: a reader who keeps up.
        case fewUnread = "50,000 threads, 1% unread"
        /// 50,000 threads, a third unread, in every mailbox alike.
        case aThirdUnread = "50,000 threads, 33% unread"
        /// 80,000 threads, 60,050 unread, only 50 of them among the Inbox's 2,000: a reader who files or archives
        /// lists unread and keeps the Inbox clear.
        case unreadElsewhere = "80,000 threads, 60,050 unread, 50 of them in the Inbox"

        var testDescription: String { rawValue }

        static let accounts = ["a1", "a2", "a3"].map(AccountID.init(rawValue:))
        static let lists = "Label_lists"

        var threadCount: Int { self == .unreadElsewhere ? 80_000 : 50_000 }

        func thread(_ index: Int) -> ThreadSummary {
            let (labels, isUnread) = filing(of: index)
            return ThreadSummary(
                id: ThreadSummary.ID(accountID: Self.accounts[index % 3], threadID: "t\(index)"),
                subject: "Subject \(index)", snippet: "Snippet \(index)",
                sender: Contact(name: "Sender \(index % 97)", address: "sender\(index % 97)@example.com"),
                date: Date(timeIntervalSince1970: 1_800_000_000 - Double(index / 2) * 600),
                isUnread: isUnread, messageCount: 1 + index % 4, labelIDs: labels)
        }

        private func filing(of index: Int) -> (labels: Set<String>, isUnread: Bool) {
            let category = InboxCategory.allCases[index % InboxCategory.allCases.count].labelID
            switch self {
            case .fewUnread, .aThirdUnread:
                var labels: Set<String> = []
                switch index % 50 {
                case 0: labels.insert(SystemLabel.spam)
                case 1: labels.insert(SystemLabel.trash)
                case 2..<22: labels.formUnion([SystemLabel.inbox, category])
                case 22..<30: labels.insert(SystemLabel.sent)
                default: break
                }
                if index % 20 == 3 { labels.insert(SystemLabel.starred) }
                // By runs of fifty threads, so the unread are spread over every label and account alike.
                return (labels, (index / 50) % (self == .fewUnread ? 100 : 3) == 0)
            case .unreadElsewhere:
                switch index % 40 {
                case 0: return ([SystemLabel.inbox, category], index % 1600 == 0)
                case 1...15: return ([Self.lists], true)
                case 16...30: return ([], true)
                default: return ([SystemLabel.sent], false)
                }
            }
        }

        func build() throws -> MailDatabase {
            let url = FileManager.default.temporaryDirectory
                .appending(path: "UnreadCountCostTests-\(UUID().uuidString)")
                .appending(path: "mail.sqlite")
            let database = try MailDatabase(url: url)
            for (index, account) in Self.accounts.enumerated() {
                try database.save(
                    Account(id: account, email: "reader\(index)@example.com", color: .teal, service: .gmail))
            }
            try database.upsert((0..<threadCount).map(thread))
            try database.apply(.accounts(Set(Self.accounts.prefix(2))))
            return database
        }
    }

    private static func median(_ runs: Int = 21, _ work: (Int) throws -> Void) rethrows -> Double {
        let clock = ContinuousClock()
        var times: [Duration] = []
        for run in 0..<runs {
            let start = clock.now
            try work(run)
            times.append(clock.now - start)
        }
        let middle = times.sorted()[runs / 2]
        return Double(middle.components.seconds) * 1000 + Double(middle.components.attoseconds) / 1e15
    }

    @Test(.timeLimit(.minutes(10)), arguments: Profile.allCases)
    func printsWhatTheUnreadCountsCost(_ profile: Profile) throws {
        let database = try profile.build()
        let one = Profile.accounts[0]
        let inbox = Mailbox.inbox
        let counts: [(name: String, read: (Database) throws -> Void)] = [
            ("the sidebar's counts", { db in _ = try MailDatabase.fetchDirectory(db) }),
            ("the badge", { db in _ = try MailDatabase.badgeCount(in: db) }),
            (
                "the categories' counts",
                { db in
                    for category in InboxCategory.allCases {
                        _ = try MailDatabase.threadSelection(in: inbox, category: category, unsorted: [])
                            .unreadCount(in: db)
                    }
                }
            ),
            ("the Inbox's count", { db in _ = try MailDatabase.threadSelection(in: inbox).unreadCount(in: db) }),
            (
                "one account's Inbox count",
                { db in
                    _ = try MailDatabase.threadSelection(in: Mailbox(labelID: SystemLabel.inbox, accountID: one))
                        .unreadCount(in: db)
                }
            ),
            ("All Mail's count", { db in _ = try MailDatabase.threadSelection(in: .allMail).unreadCount(in: db) }),
            ("the watch's glance", { db in _ = try MailDatabase.inboxGlance(limit: 50, in: db) }),
            ("the handled-alerts mark", { db in _ = try HandlingMark(in: db) }),
        ]
        var lines = ["\(profile.rawValue):"]
        for (name, read) in counts {
            lines.append("  \(name): \(Self.rounded(try Self.median { _ in try database.read(read) })) ms")
        }

        // An Inbox thread with a category, so two label rows follow the mark.
        let marked = profile.thread(profile == .unreadElsewhere ? 40 : 2)
        let markOne = try Self.median(41) { _ in
            try database.write { db in
                try db.execute(
                    sql: "UPDATE thread SET isUnread = NOT isUnread WHERE accountID = ? AND id = ?",
                    arguments: [marked.id.accountID.rawValue, marked.id.threadID])
            }
        }
        lines.append("  marking one thread read or unread: \(Self.rounded(markOne)) ms")
        let page = (0..<50).map { profile.thread(1000 + $0 * 7) }
        let storePage = try Self.median { run in
            try database.upsert(
                page.map { thread in
                    var thread = thread
                    thread.isUnread = (run % 2 == 0) != thread.isUnread
                    return thread
                })
        }
        lines.append("  a sync's page of 50 threads, each marked the other way: \(Self.rounded(storePage)) ms")
        print(lines.joined(separator: "\n"))
    }

    private static func rounded(_ milliseconds: Double) -> String {
        "\((milliseconds * 100).rounded() / 100)"
    }
}
