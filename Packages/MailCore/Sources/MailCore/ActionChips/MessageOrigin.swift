import Foundation

/// Whose plans a message's times can be, which says whether a time it names may become a calendar chip.
public enum MessageOrigin: Hashable, Sendable {
    /// Someone wrote to the reader.
    case personal
    /// A business's automated mail about something the reader booked, as "Appointment Confirmation for Bun". The
    /// services that send it add an unsubscribe link to everything, so it looks like a mailing list's, but its times
    /// are the reader's.
    case booking
    /// A mailing list's or a shop's mail, whose times aren't the reader's own.
    case bulk

    /// A message with an unsubscribe link is bulk, unless its subject says it confirms or reminds of something the
    /// reader booked. Its times are still judged like any other's (`MentionedEvents`): this only lets them be.
    public init(subject: String, hasUnsubscribe: Bool) {
        guard hasUnsubscribe else {
            self = .personal
            return
        }
        self = Self.isAboutABooking(subject.lowercased()) ? .booking : .bulk
    }

    /// Whether its times can be the reader's events.
    var speaksForReader: Bool {
        switch self {
        case .personal, .booking: true
        case .bulk: false
        }
    }

    /// Only the subject, and only when it names both what was booked and that it's settled: "Appointment
    /// Confirmation", "Reminder: your reservation tomorrow". "Book your appointment today" is an advertisement, and a
    /// newsletter's words name a reservation as often as a confirmation's do.
    private static func isAboutABooking(_ subject: String) -> Bool {
        booked.named(in: subject) && settled.named(in: subject)
    }

    /// What a reader books. Not a class, a session, a table or a visit, which advertisements offer as often.
    static let booked = EventCues.Cues(
        english: [
            "appointment", "appointments", "appt", "reservation", "reservations", "booking", "consultation",
            "interview",
        ],
        // "התור", not "תור": a prefix joins to it, and "בתור" is "as a".
        hebrew: ["התור", "לתור", "אישור תור", "תזכורת תור", "פגישה", "פגישת", "ראיון"])

    /// What says a booking is settled. Not "upcoming", "updated" or "today", which advertisements say as often.
    static let settled = EventCues.Cues(
        english: ["confirmation", "confirmed", "reminder", "booked", "rescheduled", "is tomorrow", "is today"],
        hebrew: ["אישור", "אושר", "אושרה", "תזכורת", "נקבע", "נקבעה"])
}
