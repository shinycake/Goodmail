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

    @Test func aCodeIsFoundAndTheModelIsntAskedAboutIt() {
        let facts = Triage.Facts(
            latest: Self.message(subject: "Sign in", plain: "Your verification code is 482913."), readerWrote: false,
            timeZone: Self.utc)
        #expect(facts.hasCode)
        #expect(!facts.wantsReading)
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
