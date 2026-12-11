public import Foundation
import GRDB
public import MailCore

extension MailFollowing {
    /// The batch actions `mailbox`, an Inbox of every account or of one, offers on mail the reader is done with
    /// (`InboxSuggestions`), from its newest conversations and what is known of them, at `now()` when the store
    /// changes. Emits now and after every change.
    public func inboxSuggestions(in mailbox: Mailbox, now: @escaping @Sendable () -> Date)
        -> AsyncThrowingStream<[InboxSuggestion], any Error>
    {
        let selection = MailDatabase.threadSelection(in: mailbox)
        return followed.observe(reading: .inboxSuggestions) { db in
            let threads = try MailDatabase.fetchThreads(db, query: selection, limit: InboxSuggestions.reach)
            let now = now()
            let triage = try MailDatabase.triage(of: threads.map(\.id), in: db)
            let kept = try MailDatabase.keptInView(in: db, now: now)
            let vips = try Set(String.fetchAll(db, sql: "SELECT address FROM vip"))
            let triaged = threads.map { thread in
                let current = triage[thread.id].flatMap { $0.date == thread.date ? $0.triage : nil }
                let isKept =
                    kept.threads.contains(thread.id) || kept.dismissed[thread.id] == thread.date
                    || vips.contains(thread.sender.address.lowercased())
                return InboxSuggestions.Triaged(thread: thread, triage: current, isKept: isKept)
            }
            return InboxSuggestions.suggest(from: triaged, now: now)
        }
    }
}

extension MailDatabase {
    /// The triage of each of `threads` that has one, with the date it was read at.
    fileprivate static func triage(of threads: [ThreadSummary.ID], in db: Database) throws
        -> [ThreadSummary.ID: (date: Date, triage: Triage)]
    {
        guard !threads.isEmpty else { return [:] }
        var found: [ThreadSummary.ID: (date: Date, triage: Triage)] = [:]
        let keys = threads.map { _ in "(?, ?)" }.joined(separator: ", ")
        let arguments = StatementArguments(threads.flatMap { [$0.accountID.rawValue, $0.threadID] })
        for row in try Row.fetchAll(
            db, sql: "SELECT * FROM threadTriage WHERE (accountID, threadID) IN (VALUES \(keys))", arguments: arguments)
        {
            guard let origin = MessageOrigin(stored: row["origin"]) else { continue }
            let reading: Triage.Reading
            switch row["reading"] as String {
            case "skipped": reading = .skipped
            case "none": reading = .none
            case "answered":
                guard let kind = (row["kind"] as String?).flatMap(Triage.Kind.init(rawValue:)),
                    let standing = (row["standing"] as String?).flatMap(Triage.Standing.init(rawValue:))
                else { continue }
                reading = .answered(kind, standing)
            default: reading = .pending
            }
            let facts = Triage.Facts(
                origin: origin, hasCode: row["hasCode"], bookingEnds: row["bookingEnds"],
                readerWrote: row["readerWrote"], isAutomated: row["automated"],
                subjectSays: (row["subjectSays"] as String?).flatMap(Triage.SubjectSays.init(rawValue:)))
            found[ThreadSummary.ID(accountID: AccountID(rawValue: row["accountID"]), threadID: row["threadID"])] = (
                row["threadDate"], Triage(facts: facts, reading: reading)
            )
        }
        return found
    }

    /// The conversations the reader keeps in view, pinned, watched for a reply or back from snooze, and those put
    /// aside from a suggestion in the last `dismissalLasts` before `now`, with the date they were put aside at.
    fileprivate static func keptInView(in db: Database, now: Date) throws -> (
        threads: Set<ThreadSummary.ID>, dismissed: [ThreadSummary.ID: Date]
    ) {
        func id(_ row: Row) -> ThreadSummary.ID {
            ThreadSummary.ID(accountID: AccountID(rawValue: row["accountID"]), threadID: row["threadID"])
        }
        let threads = try Row.fetchAll(
            db,
            sql: """
                SELECT accountID, threadID FROM pin
                UNION SELECT accountID, threadID FROM replyWatch
                UNION SELECT accountID, threadID FROM snooze WHERE wokeAt IS NOT NULL
                """
        ).map(id)
        let dismissed = try Row.fetchAll(
            db, sql: "SELECT accountID, threadID, threadDate FROM suggestionDismissal WHERE dismissedAt >= ?",
            arguments: [now.addingTimeInterval(-dismissalLasts)]
        )
        .map { (id($0), $0["threadDate"] as Date) }
        return (Set(threads), Dictionary(dismissed) { first, _ in first })
    }
}

extension Set<StoredTable> {
    /// What `inboxSuggestions(in:now:)` reads.
    static let inboxSuggestions = mailbox.union([
        .threadTriage, .suggestionDismissal, .pin, .replyWatch, .snooze, .vip,
    ])
}
