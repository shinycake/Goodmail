public import Foundation

/// What the Inbox widget and those who feed it agree on. The widget lives in an extension of its own and reads the
/// shared store; the app and the notification extension, which change the store, tell it when it has something new
/// to show.
public enum InboxWidgetFeed {
    /// The widget's kind, which a reload names.
    public static let kind = "Inbox"
    /// As many conversations as the largest widget shows: the newest in the Inbox.
    public static let limit = 6
}

/// When the Inbox widget reads the store again with nobody asking. iOS grants a widget only so many reloads a day,
/// these and the ones asked for after a change alike, so the widget spends few on itself: one an hour as the
/// backstop for a reload iOS dropped or a push that never came, and for a store that couldn't be read, retries that
/// start soon and space out, since what keeps it shut mostly passes within minutes, as an iPhone not unlocked since
/// it restarted, and what doesn't pass isn't worth a reload every few minutes.
public struct InboxWidgetReadings: Equatable, Sendable {
    /// What one reading of the store came to.
    public enum Reading: Equatable, Sendable {
        /// The store was read, whatever it held.
        case read
        /// The store couldn't be opened or read this time.
        case unreadable
        /// There is no store to read, now or later, as in a build without the App Group.
        case noStore
    }

    public enum Refresh: Equatable, Sendable {
        case after(TimeInterval)
        /// Only when asked: nothing the widget can do by itself would show anything else.
        case never
    }

    /// How long a timeline stands when nobody replaces it.
    public static let backstop: TimeInterval = 60 * 60
    /// How soon a store that couldn't be read is tried again the first time; each failure after it doubles the wait,
    /// up to the backstop.
    public static let firstRetry: TimeInterval = 5 * 60

    /// The readings that failed one after another, up to the last one.
    public private(set) var failedInARow: Int

    /// `failedInARow` as it was kept after the reading before: iOS often ends the widget's process between two.
    public init(failedInARow: Int = 0) {
        self.failedInARow = max(0, failedInARow)
    }

    /// Takes one more reading, and says when the widget reads again by itself.
    public mutating func refresh(after reading: Reading) -> Refresh {
        switch reading {
        case .read:
            failedInARow = 0
            return .after(Self.backstop)
        case .noStore:
            failedInARow = 0
            return .never
        case .unreadable:
            let wait = (0..<failedInARow).reduce(Self.firstRetry) { wait, _ in min(wait * 2, Self.backstop) }
            // Past the backstop the count says nothing more, and never grows without end.
            if wait < Self.backstop { failedInARow += 1 }
            return .after(wait)
        }
    }
}
