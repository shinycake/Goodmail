public import Foundation

/// An event the reader added to their calendar from a conversation's chip (ADR-056). The conversation keeps it, so
/// its chip says the event is in the calendar rather than offering it again, on every device the reader has.
///
/// The app never reads the reader's calendars, so it knows only what was added through it: the event is the one the
/// chip offered, named by when it starts. A newer message that moves it to another time offers the new time.
public struct AddedEvent: Hashable, Sendable, Codable {
    /// When the event starts, to the whole second, which is what tells it from the conversation's other events.
    public let start: Date
    public let title: String
    public let isAllDay: Bool

    public init(start: Date, title: String, isAllDay: Bool) {
        self.start = Self.second(of: start)
        self.title = title
        self.isAllDay = isAllDay
    }

    /// The event `entry` offered.
    public init(_ entry: CalendarEntry) {
        self.init(start: entry.start, title: entry.title, isAllDay: entry.isAllDay)
    }

    /// Whether this is the event a chip offers for `start`.
    public func starts(at start: Date) -> Bool {
        self.start == Self.second(of: start)
    }

    /// Whether it's over at `now`: a whole day's event lasts all of its day.
    func isOver(at now: Date) -> Bool {
        (isAllDay ? start.addingTimeInterval(24 * 3600) : start) <= now
    }

    /// The entry a chip shows for it, when its messages still name its time but nothing else offers it.
    var entry: CalendarEntry {
        CalendarEntry(
            source: .mentioned, title: title, start: start, end: nil, isAllDay: isAllDay, timeZone: nil,
            location: nil)
    }

    private enum CodingKeys: String, CodingKey {
        case start, title, isAllDay
    }

    /// Through `init(start:title:isAllDay:)`, so an event another device shared is known by its whole second too.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            start: try container.decode(Date.self, forKey: .start),
            title: try container.decode(String.self, forKey: .title),
            isAllDay: try container.decode(Bool.self, forKey: .isAllDay))
    }

    /// `date` to the whole second, as the store keeps it.
    private static func second(of date: Date) -> Date {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down))
    }
}

/// Where a conversation's added events are kept. `MailStore` implements it; the reader's devices share them.
public protocol AddedEventStore: Sendable {
    /// Keeps `event` as added to the calendar from `thread`, and forgets events that are long over.
    func add(_ event: AddedEvent, to thread: ThreadSummary.ID, now: Date) throws
}
