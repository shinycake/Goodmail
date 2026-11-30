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
    /// after the message was sent. A time is checked against the clock time its words write (`DetectedTime`), and
    /// one with no day, or with a Hebrew hour or number read as a day, is left out.
    /// Nothing where the detectors don't exist, as on Linux.
    public static func detect(in text: String, documentDate: Date, timeZone: TimeZone) async -> [DetectedItem] {
        #if canImport(DataDetection)
            var options = DataDetector.Options()
            options.documentDate = documentDate
            options.documentTimeZone = timeZone
            if DetectedTime.isMostlyHebrew(text) { options.documentLanguageCode = Locale.LanguageCode("he") }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            var found: [DetectedItem] = []
            for await match in text.dataDetectorMatches([.calendarEvent, .shipmentTrackingNumber], options: options) {
                switch match.details {
                case .shipmentTrackingNumber(let tracking):
                    guard let url = tracking.trackingURL else { continue }
                    found.append(
                        .parcel(
                            Parcel(carrier: tracking.carrier, trackingNumber: tracking.trackingNumber, trackingURL: url)
                        ))
                case .calendarEvent(let event):
                    // The whole line, since the detectors may match the day and leave out the time beside it.
                    let words = match.range.map { String(text[text.lineRange(for: $0)]) } ?? ""
                    let matched = match.range.map { String(text[$0]) } ?? ""
                    let before = match.range.map { text[..<$0.lowerBound].suffix(1) } ?? ""
                    guard let detected = event.startDate, !DetectedTime.namesOnlyATime(matched),
                        !DetectedTime.readsAnHourAsADay(calendar.component(.day, from: detected), in: matched),
                        !DetectedTime.readsANumberAsAWeekday(matched, after: before)
                    else { continue }
                    let excerpt = match.range.map { MentionedTime.excerpt(of: text, around: $0) } ?? ""
                    let sentence = match.range.map { MentionedTime.sentence(of: text, around: $0) } ?? ""
                    // A day has no clock time to check. A moved start moves the end with it.
                    if event.allDay {
                        found.append(
                            .time(
                                MentionedTime(
                                    start: detected, end: event.endDate, isAllDay: true, excerpt: excerpt,
                                    sentence: sentence)))
                    } else if let start = DetectedTime.checked(detected, against: words, in: timeZone) {
                        let end = event.endDate?.addingTimeInterval(start.timeIntervalSince(detected))
                        found.append(.time(MentionedTime(start: start, end: end, excerpt: excerpt, sentence: sentence)))
                    }
                default:
                    continue
                }
            }
            return found
        #else
            return []
        #endif
    }
}
