public import Foundation
public import MailCore
public import MailStore

/// What the Inbox widget showed of the store before a push's catch-up, to tell afterwards whether the catch-up gave
/// it anything else to show. iOS counts each reload asked for from the background against the few a widget gets in a
/// day, and most pushes change nothing the widget shows: mail read or filed further down the Inbox, mail a rule
/// moved away as it came.
public struct InboxWidgetWatch: Sendable {
    /// What the widget draws of a conversation.
    private struct Row: Equatable {
        let id: ThreadSummary.ID
        let sender: String
        let subject: String
        let date: Date
        let isUnread: Bool
    }

    private let database: MailDatabase
    /// `nil` when the store couldn't be read. The widget is then asked to read again, to be safe.
    private let shown: [Row]?

    /// Reads what the widget shows now. Off the main actor, as the extension's fetch runs.
    init(_ database: MailDatabase) {
        self.database = database
        shown = Self.rows(in: database)
    }

    /// Whether the widget would show something else now than when the watch began.
    @concurrent public func hasNews() async -> Bool {
        guard let shown, let now = Self.rows(in: database) else { return true }
        return now != shown
    }

    private static func rows(in database: MailDatabase) -> [Row]? {
        try? database.threads(in: .inbox, limit: InboxWidgetFeed.limit).map { thread in
            Row(
                id: thread.id, sender: thread.sender.displayName, subject: thread.subject, date: thread.date,
                isUnread: thread.isUnread)
        }
    }
}

extension NewMailFetch {
    /// Starts watching what the Inbox widget shows, before the catch-up changes the store.
    @concurrent public func inboxWidgetWatch() async -> InboxWidgetWatch {
        InboxWidgetWatch(database)
    }
}
