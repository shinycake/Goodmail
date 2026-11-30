public import Foundation
import GRDB
public import MailCore

/// The events the reader added to their calendar from a conversation's chip (`AddedEvent`, ADR-056). A row is one
/// event, kept until a day after it starts, so the chip shows it's in the calendar rather than offering it again.
extension MailDatabase: AddedEventStore {
    static func createAddedEvents(_ db: Database) throws {
        try db.create(table: "addedEvent") { table in
            // Tied to the account, not the thread, as a pin is: a sweep may drop a conversation that comes back, and
            // another device may share one this device hasn't fetched yet.
            table.column("accountID", .text).notNull().references("account", onDelete: .cascade)
            table.column("threadID", .text).notNull()
            table.column("start", .datetime).notNull()
            table.column("title", .text).notNull()
            table.column("isAllDay", .boolean).notNull()
            table.primaryKey(["accountID", "threadID", "start"])
        }
    }

    /// How long after it starts an event is kept: a whole day's event starts at its midnight.
    static let addedEventLasts: TimeInterval = 24 * 3600

    public func add(_ event: AddedEvent, to thread: ThreadSummary.ID, now: Date) throws {
        try write { db in
            try Self.insert([event], in: thread, db)
            try db.execute(
                sql: "DELETE FROM addedEvent WHERE start < ?",
                arguments: [now.addingTimeInterval(-Self.addedEventLasts)])
        }
    }

    /// Every conversation's added events, in every account.
    func allAddedEvents() throws -> [ThreadSummary.ID: [AddedEvent]] {
        try read { db in
            var events: [ThreadSummary.ID: [AddedEvent]] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT * FROM addedEvent ORDER BY start") {
                let id = ThreadSummary.ID(accountID: AccountID(rawValue: row["accountID"]), threadID: row["threadID"])
                events[id, default: []].append(Self.event(row))
            }
            return events
        }
    }

    /// Takes up the events another device added, and those it forgot.
    func takeUpAddedEvents(added: [(AddedEvent, ThreadSummary.ID)], removed: [(Date, ThreadSummary.ID)]) throws {
        try write { db in
            for (event, thread) in added { try Self.insert([event], in: thread, db) }
            for (start, thread) in removed {
                try db.execute(
                    sql: "DELETE FROM addedEvent WHERE accountID = ? AND threadID = ? AND start = ?",
                    arguments: [thread.accountID.rawValue, thread.threadID, start])
            }
        }
    }

    private static func insert(_ events: [AddedEvent], in thread: ThreadSummary.ID, _ db: Database) throws {
        for event in events {
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO addedEvent (accountID, threadID, start, title, isAllDay)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                arguments: [thread.accountID.rawValue, thread.threadID, event.start, event.title, event.isAllDay])
        }
    }

    fileprivate static func event(_ row: Row) -> AddedEvent {
        AddedEvent(start: row["start"], title: row["title"], isAllDay: row["isAllDay"])
    }
}

extension MailFollowing {
    /// The events the reader added to their calendar from `thread`, soonest first. Emits now and after every change.
    public func addedEvents(inThread thread: ThreadSummary.ID) -> AsyncThrowingStream<[AddedEvent], any Error> {
        followed.observe(reading: [.addedEvent]) { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM addedEvent WHERE accountID = ? AND threadID = ? ORDER BY start",
                arguments: [thread.accountID.rawValue, thread.threadID]
            ).map(MailDatabase.event)
        }
    }
}
