public import Foundation

/// A schema.org date or date-time as a reservation's markup writes it: ISO 8601, with a time zone offset or without
/// one. A time without an offset is read in the reader's time zone, which is where a booking made from home most often
/// takes place; a day alone is a whole day.
public struct MarkupDate: Hashable, Sendable {
    public let date: Date
    /// Whether the markup named a day without a time, as a hotel's check-in date often does.
    public let isAllDay: Bool
    /// The offset the markup gave, `nil` when it gave none and the reader's time zone read it.
    public let timeZone: TimeZone?

    public init(date: Date, isAllDay: Bool, timeZone: TimeZone?) {
        self.date = date
        self.isAllDay = isAllDay
        self.timeZone = timeZone
    }

    /// `nil` for anything that isn't an ISO 8601 day, or a day and time, as markup writes them.
    public init?(_ text: String, readerTimeZone: TimeZone) {
        let pattern =
            /^(\d{4})-(\d{2})-(\d{2})(?:[Tt ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?\s*([Zz]|[+-]\d{2}(?::?\d{2})?)?)?$/
        guard let match = text.trimmingCharacters(in: .whitespaces).wholeMatch(of: pattern),
            let year = Int(match.output.1), let month = Int(match.output.2), let day = Int(match.output.3)
        else { return nil }
        let offset = match.output.7.flatMap { Self.timeZone(offset: String($0)) }
        if match.output.7 != nil, offset == nil { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = offset ?? readerTimeZone
        var components = DateComponents(year: year, month: month, day: day)
        if let hour = match.output.4.flatMap({ Int($0) }), let minute = match.output.5.flatMap({ Int($0) }) {
            components.hour = hour
            components.minute = minute
            components.second = match.output.6.flatMap { Int($0) } ?? 0
        }
        // A day that doesn't exist, as February 30, comes back as another; a time the clocks skip, as 2:30 the night
        // they spring forward, comes back as the hour after, which is when it happens.
        guard let date = calendar.date(from: components),
            calendar.dateComponents([.year, .month, .day], from: date)
                == DateComponents(year: year, month: month, day: day)
        else { return nil }
        self.init(date: date, isAllDay: components.hour == nil, timeZone: offset)
    }

    /// `Z`, `+02:00`, `-0500` or `+02`.
    private static func timeZone(offset: String) -> TimeZone? {
        if offset.uppercased() == "Z" { return TimeZone(secondsFromGMT: 0) }
        let digits = offset.dropFirst().filter(\.isNumber)
        guard [2, 4].contains(digits.count), let hours = Int(digits.prefix(2)),
            let minutes = digits.count == 4 ? Int(digits.suffix(2)) : 0, hours <= 14, minutes < 60
        else { return nil }
        let seconds = (hours * 3600 + minutes * 60) * (offset.hasPrefix("-") ? -1 : 1)
        return TimeZone(secondsFromGMT: seconds)
    }
}
