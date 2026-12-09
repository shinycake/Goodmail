public import Foundation

/// One thing a conversation lets the reader do in a tap, shown as a chip under its subject: copy a sign-in code,
/// follow a package, check in, put a booking or a time in the calendar, or find the place.
public enum ActionChip: Hashable, Sendable {
    /// A one-time code the newest message gives, to paste where it's asked for. The Mac's AutoFill offers codes only
    /// from Messages and Apple Mail, so there this is the quickest way to one.
    case copyCode(String)
    case track(Parcel)
    /// The airline's or host's check-in page, named by what it's for.
    case checkIn(Booking)
    case calendar(CalendarEntry)
    /// An event the reader already added from this conversation (`AddedEvent`): it shows the event is there, and
    /// opens the calendar on its day.
    case inCalendar(CalendarEntry)
    case directions(Place)
}

/// An event to offer for the calendar, which the reader still confirms in the system's sheet.
public struct CalendarEntry: Hashable, Sendable {
    public enum Source: Hashable, Sendable {
        /// From a sender's markup, which names it.
        case booking(Booking.Kind)
        /// A time the words of a message to the reader name.
        case mentioned
    }

    public let source: Source
    public let title: String
    public let start: Date
    public let end: Date?
    public let isAllDay: Bool
    /// The time zone it happens in, when known, so the calendar keeps a flight's departure in local time.
    public let timeZone: TimeZone?
    public let location: String?

    public init(
        source: Source, title: String, start: Date, end: Date?, isAllDay: Bool, timeZone: TimeZone?,
        location: String?
    ) {
        self.source = source
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.timeZone = timeZone
        self.location = location
    }
}
