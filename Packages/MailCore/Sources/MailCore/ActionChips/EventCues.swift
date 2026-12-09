import Foundation

/// Whether a time is the reader's event when no model can say, as for Hebrew mail or a device without Apple
/// Intelligence. Deliberately strict: a time counts only when its sentence names something that happens then (a
/// meeting, a dinner, a flight, a class, a deadline) and nothing that marks a date that isn't one (a delivery, a
/// sale, a renewal, when something was sent). The subject can name the event only for an email with one time in it:
/// "Re: Dinner" says what "Does Thursday at 7 work?" is, but not which of several times. A missed chip costs a tap in
/// Calendar; a wrong one teaches the reader to ignore the row.
enum EventCues {
    /// `times` is how many upcoming times the email names.
    static func isEvent(_ time: MentionedTime, subject: String, times: Int) -> Bool {
        let sentence = time.sentence.lowercased()
        guard !nonEvents.named(in: sentence) else { return false }
        return events.named(in: sentence) || (times == 1 && events.named(in: subject.lowercased()))
    }

    struct Cues {
        let patterns: [String]

        /// Whether `text`, already lowercased, holds one of these as a whole word.
        func named(in text: String) -> Bool {
            // Compiled for each use: `Regex` isn't `Sendable`, so it can't be kept in a static. There are two. The
            // patterns are escaped words, which `EventCuesTests` and `MessageOriginTests` compile.
            patterns.contains { pattern in (try? Regex(pattern)).map { text.contains($0) } ?? false }
        }

        /// Each is a whole word or phrase, lowercased; a Hebrew one may also follow any of the letters Hebrew joins
        /// to the front of a word ("ו", "ב", "ל", "ה", "ש", "מ", "כ"), since its stems change inside the word.
        init(english: [String], hebrew: [String]) {
            let english = english.map(NSRegularExpression.escapedPattern).joined(separator: "|")
            let hebrew = hebrew.map(NSRegularExpression.escapedPattern).joined(separator: "|")
            patterns = [
                "(?:^|[^\\p{L}])(?:\(english))(?![\\p{L}])",
                "(?:^|[^\\p{L}])[ובלהשמכ]{0,3}(?:\(hebrew))(?![\\p{L}])",
            ]
        }
    }

    /// What happens at a time worth the calendar.
    static let events = Cues(
        english: [
            "meet", "meets", "meeting", "meetings", "meetup", "call", "calls", "zoom", "appointment", "appointments",
            "appt", "interview", "dinner", "lunch", "breakfast", "brunch", "coffee", "drinks", "party", "wedding",
            "ceremony", "reservation", "reserved", "booked", "flight", "concert", "ticket", "tickets", "class",
            "classes", "lesson", "lessons", "session", "workshop", "conference", "webinar", "seminar", "lecture",
            "event", "invite", "invited", "invitation", "rsvp", "see you", "join us", "join me", "doctor", "dentist",
            "checkup", "check-up", "consultation", "deadline", "due by", "due on", "due date", "is due", "are due",
            "kickoff", "kick-off", "standup", "stand-up", "catch up", "hangout", "game night", "rehearsal",
            "practice", "screening", "show starts", "doors open", "rescheduled", "moved to", "postponed",
        ],
        hebrew: [
            "פגישה", "פגישת", "פגישות", "נפגש", "ניפגש", "להיפגש", "נפגשים", "זום", "התור", "קבעתי תור", "קבענו תור",
            "נקבע תור", "נקבע לך תור", "יש לי תור", "יש לך תור", "זימון", "ראיון", "ארוחה", "ארוחת", "ארוחות", "קפה",
            "מסיבה", "מסיבת", "מסיבות", "חתונה", "חתונת", "טקס", "ברית", "בר מצווה", "בת מצווה", "טיסה", "טיסת",
            "טיסות", "הופעה", "הופעות", "הצגה", "כרטיסים", "שיעור", "שיעורים", "סדנה", "סדנת", "כנס", "הרצאה",
            "הרצאות", "וובינר", "אירוע", "יום הולדת", "יום ההולדת", "נתראה", "מוזמנים", "מוזמן", "מוזמנת", "דדליין",
            "הגשה", "הגשת", "רופא", "רופאה", "אימון",
        ])

    /// What marks a date that isn't the reader's event, even beside a word that sounds like one.
    static let nonEvents = Cues(
        english: [
            "deliver", "delivery", "delivered", "arrives", "arriving", "arrival", "will arrive", "should arrive",
            "ship", "ships", "shipped", "shipping", "dispatched", "out for delivery", "tracking", "your order",
            "order number", "sale", "% off", "discount", "promo", "offer ends", "offer expires", "special offer",
            "coupon", "expire", "expires", "expired", "expiry", "valid until", "renew", "renews", "renewal",
            "subscription", "billing", "statement", "invoice", "receipt", "refund", "refunds", "unsubscribe", "wrote",
            "was sent", "sent on", "posted", "published", "last updated", "ago", "was held", "took place", "closed",
            "office hours", "opening hours", "trial ends",
        ],
        hebrew: [
            "משלוח", "יגיע", "תגיע", "יגיעו", "יישלח", "תישלח", "נשלח", "נשלחה", "שליח", "מעקב", "הזמנתך",
            "ההזמנה שלך", "מבצע", "מבצעים", "הנחה", "הנחות", "קופון", "בתוקף", "תוקף", "חידוש", "יחודש", "מנוי",
            "חשבונית", "קבלה", "החזר", "שעות פתיחה",
        ])
}
