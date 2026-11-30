public import Foundation

#if canImport(DataDetection)
    import DataDetection
#endif

/// What Apple's data detectors find in a message's words that the reader might act on. Plain values, so what's done
/// with them is the same, and tested, where the detectors don't exist.
public enum DetectedItem: Hashable, Sendable {
    /// A package's tracking number, with the carrier's page for it.
    case parcel(Parcel)
    /// A date and time the words name, such as "Tuesday at 3 PM".
    case event(start: Date, end: Date?, isAllDay: Bool)
}

extension DetectedItem {
    /// What the detectors find in `text`, read as written on `documentDate` in `timeZone`, so "tomorrow" means the day
    /// after the message was sent. Nothing where the detectors don't exist, as on Linux.
    public static func detect(in text: String, documentDate: Date, timeZone: TimeZone) async -> [DetectedItem] {
        #if canImport(DataDetection)
            var options = DataDetector.Options()
            options.documentDate = documentDate
            options.documentTimeZone = timeZone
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
                    guard let start = event.startDate else { continue }
                    found.append(.event(start: start, end: event.endDate, isAllDay: event.allDay))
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
