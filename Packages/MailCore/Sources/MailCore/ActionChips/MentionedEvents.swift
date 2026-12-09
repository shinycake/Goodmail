public import Foundation

/// The calendar chip for a time the words of a message to the reader name. Apple's data detectors find every date,
/// most of which nobody would put in a calendar ("arrives Friday", "sale ends Sunday", "I'll look at it Tuesday"), so a
/// time is offered only when Apple's model says it is the reader's event, named as the model names it, or, when no
/// model can read the message, when its own words plainly say so (`EventCues`). When unsure, nothing is offered.
public enum MentionedEvents {
    /// How many of the newest messages to the reader with upcoming times are read, so opening a long conversation asks
    /// the model at most this many times.
    public static let readMessages = 2

    /// The event the newest personal messages or booking notices name, if any, or `nil`. Mailing lists' times are
    /// never the reader's own plans.
    public static func entry(
        in found: [ActionChips.Found], reader: (any EventReader)?, now: Date, horizon: Date
    ) async -> CalendarEntry? {
        let asked = found.lazy.filter(\.origin.speaksForReader).compactMap { message -> EventEmail? in
            let times = message.detected.compactMap { item -> MentionedTime? in
                guard case .time(let time) = item, time.start > now, time.start < horizon else { return nil }
                return time
            }
            guard !times.isEmpty else { return nil }
            return EventEmail(
                subject: message.subject, sender: message.sender, text: message.text, sent: message.date, times: times)
        }
        for email in asked.prefix(readMessages) {
            if Task.isCancelled { return nil }
            let reading = await reader?.events(in: email) ?? .unread
            if let entry = entry(from: reading, of: email) { return entry }
        }
        return nil
    }

    /// The first event `reading` names in `email`, or, when nothing read it, the first its words plainly call one.
    static func entry(from reading: EventReading, of email: EventEmail) -> CalendarEntry? {
        let event: NamedEvent? =
            switch reading {
            case .read(let events): events.first { email.times.indices.contains($0.time) }
            case .unread:
                email.times.indices.first {
                    EventCues.isEvent(email.times[$0], subject: email.subject, times: email.times.count)
                }
                .map { NamedEvent(time: $0, title: nil) }
            }
        guard let event else { return nil }
        let time = email.times[event.time]
        // The model reads short Hebrew it doesn't speak and names it in English; a calendar keeps the email's words.
        let title = event.title.flatMap { title in
            DetectedTime.isMostlyHebrew(title) == DetectedTime.isMostlyHebrew(email.subject + " " + email.text)
                ? title : nil
        }
        return CalendarEntry(
            source: .mentioned, title: title ?? Subject.withoutPrefixes(email.subject), start: time.start,
            end: time.end, isAllDay: time.isAllDay, timeZone: nil, location: nil)
    }
}
