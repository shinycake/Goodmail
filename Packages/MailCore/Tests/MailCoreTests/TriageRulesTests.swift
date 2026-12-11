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

    @Test(arguments: [
        ("no-reply@accounts.google.com", true), ("notifications@github.com", true), ("DoNotReply@bank.example", true),
        ("hello@em.uber.com", true), ("alerts@chase.com", true), ("dana@example.com", false),
        ("idan.birman@company.example", false), ("noa@mail.com", false), ("dana@mail.huji.ac.il", false),
        ("info@bakery.example", false), ("receipt@wolt.example", true), ("tracking@ups.example", true),
        ("account.manager@corp.example", false),
    ])
    func aMachinesAddressIsKnown(_ address: String, _ automated: Bool) {
        #expect(Triage.Facts.looksAutomated(address) == automated)
    }

    @Test(arguments: [
        ("Your receipt from Apple", Triage.SubjectSays.receipt), ("Austin Vet Care Invoice", .receipt),
        ("קבלה על תשלום", .receipt), ("Your package was delivered", .delivered), ("החבילה הגיעה!", .delivered),
    ])
    func whatASubjectSaysIsRead(_ subject: String, _ says: Triage.SubjectSays) {
        #expect(Triage.SubjectSays(subject: subject) == says)
    }

    @Test(arguments: [
        "Your package could not be delivered", "Dinner on Friday?", "In order to continue, sign in",
        "Order now and save 40%", "בקשתך התקבלה", "Your statement has arrived", "Black Friday has arrived",
        "Your package is being delivered today", "Re: flowers delivered?", "נמסר כי הישיבה נדחתה",
    ])
    func aSubjectThatSaysNeitherIsLeftAlone(_ subject: String) {
        #expect(Triage.SubjectSays(subject: subject) == nil)
    }
}
