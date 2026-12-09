import Foundation
import Testing

@testable import MailCore

/// Booking services add an unsubscribe link to everything they send, so a confirmation's times count while a mailing
/// list's don't.
struct MessageOriginTests {
    @Test(arguments: [
        "Appointment Confirmation for Bun",
        "Reminder: your appointment tomorrow",
        "Your reservation is confirmed",
        "Booking confirmed - Table for 2",
        "Your appointment has been rescheduled",
        "Interview confirmed for Friday",
        "אישור תור למרפאה",
        "תזכורת: התור שלך מחר",
    ])
    func aConfirmationWithAnUnsubscribeLinkIsABooking(subject: String) {
        #expect(MessageOrigin(subject: subject, hasUnsubscribe: true) == .booking)
    }

    @Test(arguments: [
        "Book your appointment today",
        "Reservations now open for New Year's Eve",
        "Reminder: Cyber Monday ends tonight",
        "This week in tech",
        "Your order has shipped",
        "בתור לקוח ותיק, מבצע מיוחד",
        "בתור לקוח ותיק, הנחה רק היום",
        "שיעור ניסיון חינם היום",
        "Updated table of contents",
        "Our updated booking policy",
        "Changed your mind? Book a session",
        "Confirm your email to book a class",
        "Upcoming class schedule",
    ])
    func otherMailWithAnUnsubscribeLinkIsBulk(subject: String) {
        #expect(MessageOrigin(subject: subject, hasUnsubscribe: true) == .bulk)
    }

    @Test func mailWithoutAnUnsubscribeLinkIsPersonal() {
        #expect(MessageOrigin(subject: "Reminder: Cyber Monday ends tonight", hasUnsubscribe: false) == .personal)
    }

    @Test func everyCueCompiles() throws {
        for pattern in MessageOrigin.booked.patterns + MessageOrigin.settled.patterns {
            _ = try Regex(pattern)
        }
    }
}
