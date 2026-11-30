import DataDetection
import Foundation
import MailCore

/// The dates an email mentions, found by Apple's data detector, which reads "next Tuesday at 3" against when the email
/// was sent. They are the only dates smart snooze offers times around: the model labels them and never writes one.
enum SnoozeCandidates {
    /// The most dates a model is shown, numbered 1 to 9.
    static let most = 9
    /// How many characters of the email on each side of a date the model reads with it.
    static let around = 80

    static func find(in email: SnoozeContext, timeZone: TimeZone = .current) async -> [SnoozeCandidate] {
        var options = DataDetector.Options()
        options.documentDate = email.sent
        options.documentTimeZone = timeZone
        var candidates: [SnoozeCandidate] = []
        for text in [email.subject, email.text] {
            for await match in text.dataDetectorMatches(.calendarEvent, options: options) {
                guard case .calendarEvent(let event) = match.details, let start = event.startDate else { continue }
                let candidate = SnoozeCandidate(
                    start: start, end: event.endDate, isAllDay: event.allDay,
                    excerpt: excerpt(of: text, around: match.range))
                if !candidates.contains(where: { $0.start == candidate.start && $0.end == candidate.end }) {
                    candidates.append(candidate)
                }
                if candidates.count == most { return candidates }
            }
        }
        return candidates
    }

    /// The words around `range` on its line, trimmed to `around` characters each side.
    static func excerpt(of text: String, around range: Range<String.Index>?) -> String {
        guard let range else { return "" }
        let start = text.index(range.lowerBound, offsetBy: -around, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: around, limitedBy: text.endIndex) ?? text.endIndex
        return text[start..<end].split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}
