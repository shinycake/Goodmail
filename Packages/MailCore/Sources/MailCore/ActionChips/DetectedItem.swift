public import Foundation

#if canImport(DataDetection)
    import DataDetection
#endif

/// What Apple's data detectors find in a message's words that the reader might act on. Plain values, so what's done
/// with them is the same, and tested, where the detectors don't exist.
public enum DetectedItem: Hashable, Sendable {
    /// A package's tracking number, with the carrier's page for it.
    case parcel(Parcel)
    /// A date and time the words name, such as "Tuesday at 3 PM", which may or may not be an event.
    case time(MentionedTime)
}

extension DetectedItem {
    /// What the detectors find in `text`, read as written on `documentDate` in `timeZone`, so "tomorrow" means the day
    /// after the message was sent: its parcels, then its times, checked as `times(from:in:timeZone:)` says. A date
    /// the detectors can't place in the words is left out.
    /// Nothing where the detectors don't exist, as on Linux.
    public static func detect(in text: String, documentDate: Date, timeZone: TimeZone) async -> [DetectedItem] {
        #if canImport(DataDetection)
            var options = DataDetector.Options()
            options.documentDate = documentDate
            options.documentTimeZone = timeZone
            if DetectedTime.isMostlyHebrew(text) { options.documentLanguageCode = Locale.LanguageCode("he") }
            var parcels: [DetectedItem] = []
            var reads: [DetectorTime] = []
            for await match in text.dataDetectorMatches([.calendarEvent, .shipmentTrackingNumber], options: options) {
                switch match.details {
                case .shipmentTrackingNumber(let tracking):
                    guard let url = tracking.trackingURL else { continue }
                    parcels.append(
                        .parcel(
                            Parcel(carrier: tracking.carrier, trackingNumber: tracking.trackingNumber, trackingURL: url)
                        ))
                case .calendarEvent(let event):
                    guard let range = match.range, let start = event.startDate else { continue }
                    reads.append(DetectorTime(range: range, start: start, end: event.endDate, isAllDay: event.allDay))
                default:
                    continue
                }
            }
            return parcels + times(from: reads, in: text, timeZone: timeZone).map(DetectedItem.time)
        #else
            return []
        #endif
    }

    /// The times among what the detectors read in `text`, in order. Each is checked against the clock time its words
    /// write (`DetectedTime`); one with no day, or with a Hebrew hour or number read as a day, is left out. A day
    /// with nothing but a lone clock time after it takes that time, as a confirmation lays out
    /// "Thursday, December 10, 2026" over "10:30 am": the detectors read those as a whole day and a time on the
    /// message's own date.
    static func times(from reads: [DetectorTime], in text: String, timeZone: TimeZone) -> [MentionedTime] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var times: [MentionedTime] = []
        var index = reads.startIndex
        while index < reads.endIndex {
            let read = reads[index]
            index += 1
            let matched = String(text[read.range])
            let before = text[..<read.range.lowerBound].suffix(1)
            guard !DetectedTime.namesOnlyATime(matched),
                !DetectedTime.readsAnHourAsADay(calendar.component(.day, from: read.start), in: matched),
                !DetectedTime.readsANumberAsAWeekday(matched, after: before)
            else { continue }
            if read.isAllDay {
                if index < reads.endIndex, let (start, end) = joined(day: read, time: reads[index], in: text, calendar)
                {
                    let range = read.range.lowerBound..<reads[index].range.upperBound
                    index += 1
                    times.append(mentioned(start: start, end: end, isAllDay: false, around: range, in: text))
                } else {
                    times.append(
                        mentioned(start: read.start, end: read.end, isAllDay: true, around: read.range, in: text))
                }
            } else if let start = DetectedTime.checked(
                read.start, against: line(of: read.range, in: text), in: timeZone)
            {
                // A moved start moves the end with it.
                let end = read.end?.addingTimeInterval(start.timeIntervalSince(read.start))
                times.append(mentioned(start: start, end: end, isAllDay: false, around: read.range, in: text))
            }
        }
        return times
    }

    /// `day` at the clock time `time` names, and its end moved with it, when `day` is a single day and `time` a lone
    /// clock time with only white space between them.
    private static func joined(
        day: DetectorTime, time: DetectorTime, in text: String, _ calendar: Calendar
    ) -> (start: Date, end: Date?)? {
        guard !time.isAllDay, day.end.map({ $0.timeIntervalSince(day.start) <= 24 * 3600 }) ?? true,
            DetectedTime.namesOnlyATime(String(text[time.range])), day.range.upperBound <= time.range.lowerBound,
            text[day.range.upperBound..<time.range.lowerBound].allSatisfy(\.isWhitespace),
            let clock = DetectedTime.checked(time.start, against: line(of: time.range, in: text), in: calendar.timeZone)
        else { return nil }
        // The detectors place a whole day at its noon in the document's time zone.
        let read = calendar.dateComponents([.hour, .minute], from: clock)
        guard let hour = read.hour, let minute = read.minute,
            let start = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day.start)
        else { return nil }
        return (start, time.end?.addingTimeInterval(start.timeIntervalSince(time.start)))
    }

    /// The whole line, since the detectors may match the day and leave out the time beside it.
    private static func line(of range: Range<String.Index>, in text: String) -> String {
        String(text[text.lineRange(for: range)])
    }

    /// The time with the words around `range`, its white space collapsed: a day and its time joined from two lines
    /// keep the blank lines between them out of what the model is shown.
    private static func mentioned(
        start: Date, end: Date?, isAllDay: Bool, around range: Range<String.Index>, in text: String
    ) -> MentionedTime {
        func oneLine(_ words: String) -> String { words.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        return MentionedTime(
            start: start, end: end, isAllDay: isAllDay,
            excerpt: oneLine(MentionedTime.excerpt(of: text, around: range)),
            sentence: oneLine(MentionedTime.sentence(of: text, around: range)))
    }
}

/// A date and time as the detectors read it, before it's checked.
struct DetectorTime: Sendable {
    /// The words they matched in the text.
    let range: Range<String.Index>
    let start: Date
    let end: Date?
    let isAllDay: Bool
}
