import Foundation
import MailCore
import MailStore

/// What the Inbox widget shows: the newest Inbox conversations, or why there are none.
enum InboxSnapshot: Sendable {
    case noAccounts
    /// The shared database couldn't be opened or read this time: before the first unlock after a restart, or while
    /// the app holds it for a migration.
    case unavailable
    /// There is no shared database, now or later: the build has no App Group, as an unsigned one.
    case noStore
    case inbox([Row])

    struct Row: Identifiable, Sendable {
        let thread: ThreadSummary
        /// The account's color, which marks the row while it is unread.
        let color: AccountColor

        var id: ThreadSummary.ID { thread.id }
    }

    /// As many rows as the largest widget shows.
    static let limit = InboxWidgetFeed.limit

    static let placeholder = InboxSnapshot.inbox(
        (0..<limit).map { index in
            Row(
                thread: ThreadSummary(
                    id: ThreadSummary.ID(accountID: AccountID(rawValue: "placeholder"), threadID: "\(index)"),
                    subject: "Subject", snippet: "", sender: Contact(name: "Sender", address: ""), date: .now,
                    isUnread: index < 2, messageCount: 1, labelIDs: [SystemLabel.inbox]),
                color: .blue)
        })

    /// What reading the store came to, which decides when the widget reads it again by itself
    /// (`InboxWidgetReadings`).
    var reading: InboxWidgetReadings.Reading {
        switch self {
        case .noAccounts, .inbox: .read
        case .unavailable: .unreadable
        case .noStore: .noStore
        }
    }

    /// The shared database's newest Inbox conversations, read off the main actor.
    static func load() async -> InboxSnapshot {
        do {
            return try await WidgetDatabase.shared.value().offMain { database in
                let accounts = try database.accounts()
                guard !accounts.isEmpty else { return .noAccounts }
                let colors = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.color) })
                return .inbox(
                    try database.threads(in: .inbox, limit: limit).map { thread in
                        Row(thread: thread, color: colors[thread.id.accountID] ?? .blue)
                    })
            }
        } catch WidgetDatabase.Failure.noAppGroup {
            return .noStore
        } catch {
            return .unavailable
        }
    }
}

/// The App Group's database, opened once per widget process, off the main actor, by whichever of the timeline and the
/// intents asks first. Only an open that worked is kept (`MadeOnce`): the process can outlive whatever made one fail,
/// so the next timeline or intent tries again instead of saying Mail Unavailable until iOS ends the process.
enum WidgetDatabase {
    enum Failure: Error {
        /// The build has no App Group, as an unsigned one.
        case noAppGroup
    }

    static let shared = MadeOnce<OffMainDatabase> {
        guard let directory = SharedContainer.directoryURL else { throw Failure.noAppGroup }
        return try await OffMainDatabase.open(url: directory.appending(path: "Mail/mail.sqlite"))
    }
}
