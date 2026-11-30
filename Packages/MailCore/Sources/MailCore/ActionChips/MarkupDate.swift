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
            /^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.\d+)?)?\s*(Z|[+-]\d{2}:?\d{2})?)?$/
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
        guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else { return nil }
        self.init(date: date, isAllDay: components.hour == nil, timeZone: offset)
    }

    /// `Z`, `+02:00` or `-0500`.
    private static func timeZone(offset: String) -> TimeZone? {
        if offset == "Z" { return TimeZone(secondsFromGMT: 0) }
        let digits = offset.dropFirst().filter(\.isNumber)
        guard digits.count == 4, let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2)),
            hours <= 14, minutes < 60
        else { return nil }
        let seconds = (hours * 3600 + minutes * 60) * (offset.hasPrefix("-") ? -1 : 1)
        return TimeZone(secondsFromGMT: seconds)
    }
}
