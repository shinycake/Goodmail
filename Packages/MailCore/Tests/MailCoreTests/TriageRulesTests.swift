import Foundation
import Testing

@testable import MailCore

/// What rules tell of a conversation's latest message for the Inbox's suggestions.
struct TriageRulesTests {
    static let utc = TimeZone(secondsFromGMT: 0)!

    static func message(subject: String = "Hello", html: String? = nil, plain: String? = nil, list: Bool = false)
        -> Message
    {
        Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "1"), threadID: "t",
            from: Contact(name: nil, address: "someone@example.com"), subject: subject, date: .now,
            body: MessageBody(html: html, plain: plain),
            unsubscribe: list ? .page(URL(string: "https://example.com/leave")!) : nil)
    }

    @Test func anUnsubscribeLinkMakesItBulkAndNoneMakesItPersonal() {
        let bulk = Triage.Facts(
            latest: Self.message(plain: "Our news", list: true), readerWrote: false, timeZone: Self.utc)
        #expect(bulk.origin == .bulk)
        let personal = Triage.Facts(latest: Self.message(plain: "Lunch?"), readerWrote: false, timeZone: Self.utc)
        #expect(personal.origin == .personal)
        #expect(personal.wantsReading)
    }

    @Test func aCodeIsFound() {
        let facts = Triage.Facts(
            latest: Self.message(subject: "Sign in", plain: "Your verification code is 482913."), readerWrote: false,
            timeZone: Self.utc)
        #expect(facts.hasCode)
        #expect(facts.wantsReading, "the model may still say it's something else")
        let inOrderTo = Triage.Facts(
            latest: Self.message(plain: "Enter code 482913 in order to sign in."), readerWrote: false,
            timeZone: Self.utc)
        #expect(inOrderTo.hasCode)
    }

    @Test(arguments: [
        "Your booking code is AB12CD.", "Your order code is 482913.", "Tracking code: 1Z99AB12",
        "קוד הזמנה: 482913",
    ])
    func aReferenceIsntACode(_ text: String) {
        let facts = Triage.Facts(latest: Self.message(plain: text), readerWrote: false, timeZone: Self.utc)
        #expect(!facts.hasCode)
    }

    @Test func aCodeInABookingsMailIsntOne() {
        let html = """
            <script type="application/ld+json">{"@type": "FlightReservation", "reservationNumber": "AB12CD",
            "reservationFor": {"@type": "Flight", "flightNumber": "8", "airline": {"@type": "Airline", "iataCode": "LY"},
            "departureTime": "2027-06-01T21:00:00+03:00"}}</script><p>Your code is AB12CD</p>
            """
        let facts = Triage.Facts(latest: Self.message(html: html), readerWrote: false, timeZone: Self.utc)
        #expect(!facts.hasCode)
    }

    @Test func aConversationTheReaderWroteInIsntReadByTheModel() {
        let facts = Triage.Facts(latest: Self.message(plain: "Thanks!"), readerWrote: true, timeZone: Self.utc)
        #expect(!facts.wantsReading)
    }

    @Test func aBookingEndsWhenItsMarkupSays() {
        let html = """
            <script type="application/ld+json">{"@type": "EventReservation", "reservationFor": {"@type": "Event",
            "name": "Radiohead", "startDate": "2027-06-01T21:00:00+03:00"}}</script><p>Your tickets</p>
            """
        let facts = Triage.Facts(latest: Self.message(html: html), readerWrote: false, timeZone: Self.utc)
        #expect(facts.bookingEnds == ISO8601DateFormatter().date(from: "2027-06-01T18:00:00Z"))
        let plain = Triage.Facts(latest: Self.message(plain: "No markup"), readerWrote: false, timeZone: Self.utc)
        #expect(plain.bookingEnds == nil)
    }
}
