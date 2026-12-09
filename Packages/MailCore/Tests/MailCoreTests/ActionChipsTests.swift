import Foundation
import Testing

@testable import MailCore

/// A conversation's chips: what's booked and on its way, offered once each, and nothing that's over.
struct ActionChipsTests {
    let now = ISO8601DateFormatter().date(from: "2027-03-10T12:00:00Z")!
    let ups = Parcel(carrier: "UPS", trackingNumber: "1Z1", trackingURL: URL(string: "https://ups.example/1Z1")!)

    func date(_ text: String) -> MarkupDate {
        MarkupDate(text, readerTimeZone: TimeZone(secondsFromGMT: 0)!)!
    }

    func found(
        bookings: [Booking] = [], parcels: [Parcel] = [], detected: [DetectedItem] = [], subject: String = "Hi",
        text: String = "", origin: MessageOrigin = .personal, sent: Date? = nil
    ) -> ActionChips.Found {
        ActionChips.Found(
            markup: ReservationMarkup(bookings: bookings, parcels: parcels), detected: detected, subject: subject,
            text: text, origin: origin, date: sent ?? now)
    }

    var flight: Booking {
        Booking(
            kind: .flight("LY 8"), name: "TLV – FCO", start: date("2027-03-14T07:40:00Z"),
            end: date("2027-03-14T11:55:00Z"), place: Place(name: "Ben Gurion", address: nil),
            checkIn: URL(string: "https://elal.example/in"))
    }

    var dinner: Booking {
        Booking(
            kind: .table, name: "Taizu", start: date("2027-03-15T20:00:00Z"),
            place: Place(name: "Taizu", address: "Menachem Begin 23, Tel Aviv"))
    }

    @Test func aFlightOffersCheckInAndTheCalendarButNoDirectionsToTheAirport() {
        let chips = ActionChips.chips(from: [found(bookings: [flight])], now: now)
        #expect(
            chips == [
                .checkIn(flight),
                .calendar(
                    CalendarEntry(
                        source: .booking(.flight("LY 8")), title: "LY 8 TLV – FCO", start: flight.start!.date,
                        end: flight.end!.date, isAllDay: false, timeZone: TimeZone(secondsFromGMT: 0),
                        location: "Ben Gurion")),
            ])
    }

    @Test func aTableOffersTheCalendarThenDirections() {
        let chips = ActionChips.chips(from: [found(bookings: [dinner])], now: now)
        let entry = CalendarEntry(
            source: .booking(.table), title: "Taizu", start: date("2027-03-15T20:00:00Z").date, end: nil,
            isAllDay: false, timeZone: TimeZone(secondsFromGMT: 0), location: "Taizu, Menachem Begin 23, Tel Aviv")
        #expect(chips == [.calendar(entry), .directions(Place(name: "Taizu", address: "Menachem Begin 23, Tel Aviv"))])
    }

    @Test func trackingComesFirstAndEachPackageOnce() {
        let sameNumber = Parcel(
            carrier: "UPS", trackingNumber: "1Z1", trackingURL: URL(string: "https://ups.example/x")!)
        let chips = ActionChips.chips(
            from: [found(bookings: [dinner], parcels: [ups], detected: [.parcel(ups), .parcel(sameNumber)])], now: now)
        #expect(chips.first == .track(ups))
        #expect(chips.filter { if case .track = $0 { true } else { false } }.count == 1)
    }

    @Test func aCodeInTheNewestMessageIsOfferedToCopyFirst() {
        let signIn = found(
            parcels: [ups], subject: "Your Acme sign-in code", text: "Use this code to sign in: 482913",
            sent: now.addingTimeInterval(-5 * 60))
        #expect(ActionChips.chips(from: [signIn], now: now) == [.copyCode("482913"), .track(ups)])
    }

    @Test func aCodeTheSubjectGivesIsOfferedToo() {
        let signIn = found(subject: "482913 is your Acme code", sent: now.addingTimeInterval(-60))
        #expect(ActionChips.chips(from: [signIn], now: now) == [.copyCode("482913")])
    }

    /// A code lasts minutes, so one from over half an hour ago has run out, and one in an older message was used or replaced.
    @Test func anExpiredOrOlderCodeIsntOffered() {
        let stale = found(text: "Your code is 482913", sent: now.addingTimeInterval(-31 * 60))
        #expect(ActionChips.chips(from: [stale], now: now).isEmpty)
        let older = found(text: "Your code is 482913", sent: now.addingTimeInterval(-120))
        let newest = found(text: "Thanks, you're in.", sent: now.addingTimeInterval(-60))
        #expect(ActionChips.chips(from: [older, newest], now: now).isEmpty)
    }

    @Test func aPackageFromAMonthAgoIsntTracked() {
        let old = found(parcels: [ups], detected: [.parcel(ups)], sent: now.addingTimeInterval(-31 * 24 * 3600))
        #expect(ActionChips.chips(from: [old], now: now).isEmpty)
        #expect(
            ActionChips.chips(from: [found(parcels: [ups], sent: now.addingTimeInterval(-29 * 24 * 3600))], now: now)
                == [.track(ups)])
    }

    @Test func whatIsOverOrAYearAwayIsntOffered() {
        let past = Booking(kind: .event, name: "Old show", start: date("2027-03-01T20:00:00Z"))
        let far = Booking(kind: .event, name: "Far show", start: date("2028-06-01T20:00:00Z"))
        #expect(ActionChips.chips(from: [found(bookings: [past, far])], now: now).isEmpty)
        let endsNow = Booking(
            kind: .event, name: "Show", start: date("2027-03-10T10:00:00Z"), end: date("2027-03-10T12:00:00Z"))
        let justWithinAYear = Booking(kind: .event, name: "Next year", start: date("2028-03-08T12:00:00Z"))
        let chips = ActionChips.chips(from: [found(bookings: [endsNow, justWithinAYear])], now: now)
        #expect(chips.count == 1, "what ends now is over; what starts a day inside a year is offered")
    }

    @Test func aStayStillUnderwayIsOffered() {
        let stay = Booking(kind: .stay, name: "Hotel", start: date("2027-03-08"), end: date("2027-03-12"))
        #expect(ActionChips.chips(from: [found(bookings: [stay])], now: now).count == 1)
    }

    @Test func anAllDayBookingLastsItsWholeDay() {
        let concert = Booking(kind: .event, name: "Concert", start: date("2027-03-10"))
        #expect(ActionChips.chips(from: [found(bookings: [concert])], now: now).count == 1)
    }

    @Test func theNewestMessageAboutABookingWins() {
        let booked = Booking(
            kind: .flight("LY 8"), name: "TLV – FCO", start: date("2027-03-14T07:40:00Z"), reference: "RXJ34P")
        let moved = Booking(
            kind: .flight("LY 8"), name: "TLV – FCO", start: date("2027-03-14T09:10:00Z"), reference: "RXJ34P")
        let chips = ActionChips.chips(from: [found(bookings: [moved]), found(bookings: [booked])], now: now)
        #expect(chips.count == 1)
        #expect(
            chips.first.flatMap { if case .calendar(let entry) = $0 { entry.start } else { nil } } == moved.start?.date)
    }

    @Test func aChangeToAnotherFlightUnderTheSameReferenceLeavesTheOldOneOut() {
        let booked = Booking(
            kind: .flight("LY 8"), name: "TLV – FCO", start: date("2027-03-14T07:40:00Z"), reference: "RXJ34P")
        let moved = Booking(
            kind: .flight("LY 382"), name: "TLV – FCO", start: date("2027-03-14T15:10:00Z"), reference: "RXJ34P")
        let chips = ActionChips.chips(from: [found(bookings: [moved]), found(bookings: [booked])], now: now)
        #expect(chips.count == 1)
        #expect(
            chips.first.flatMap { if case .calendar(let entry) = $0 { entry.start } else { nil } } == moved.start?.date)
    }

    @Test func aFlightWithoutItsAirportsIsTitledByItsCode() {
        let flight = Booking(kind: .flight("LY 8"), name: "LY 8", start: date("2027-03-14T07:40:00Z"))
        let chips = ActionChips.chips(from: [found(bookings: [flight])], now: now)
        #expect(chips.first.flatMap { if case .calendar(let entry) = $0 { entry.title } else { nil } } == "LY 8")
    }

    @Test func aCancellationUndoesTheEarlierBooking() {
        let cancellation = ActionChips.Found(
            markup: ReservationMarkup(cancelled: [flight.identity]), detected: [], subject: "Cancelled",
            origin: .personal,
            date: now)
        #expect(ActionChips.chips(from: [cancellation, found(bookings: [flight])], now: now).isEmpty)
        let rebooked = ActionChips.chips(from: [found(bookings: [flight]), cancellation], now: now)
        #expect(!rebooked.isEmpty, "booked again after the cancellation")
    }

    @Test func aMentionedEventJoinsTheRowOnlyWithoutABooking() {
        let tuesday = ISO8601DateFormatter().date(from: "2027-03-16T15:00:00Z")!
        let coffee = CalendarEntry(
            source: .mentioned, title: "Coffee", start: tuesday, end: nil, isAllDay: false, timeZone: nil,
            location: nil)
        #expect(ActionChips.chips(from: [found()], mentioned: coffee, now: now) == [.calendar(coffee)])
        let booked = ActionChips.chips(from: [found(bookings: [dinner])], mentioned: coffee, now: now)
        #expect(!booked.contains(.calendar(coffee)))
    }

    @Test func theRowHoldsAtMostFour() {
        let shows = (1...6).map { Booking(kind: .event, name: "Show \($0)", start: date("2027-04-0\($0)T20:00:00Z")) }
        #expect(ActionChips.chips(from: [found(bookings: shows)], now: now).count == ActionChips.limit)
    }

    @Test func messagesAreReadForMarkupInTheirHTML() async {
        let html = """
            <script type="application/ld+json">{"@type": "EventReservation", "reservationFor": {"@type": "Event",
            "name": "Radiohead", "startDate": "2027-06-01T21:00:00+03:00"}}</script><p>Your tickets</p>
            """
        let message = Message(
            id: Message.ID(accountID: AccountID(rawValue: "a"), messageID: "1"), threadID: "t",
            from: Contact(name: "Tickets", address: "tickets@example.com"), subject: "Your tickets",
            date: now.addingTimeInterval(-3600), body: MessageBody(html: html))
        let found = await ActionChips.read([message], timeZone: TimeZone(secondsFromGMT: 0)!)
        let chips = ActionChips.chips(from: found, now: now)
        guard case .calendar(let entry) = chips.first else {
            Issue.record("Expected a calendar chip, got \(chips)")
            return
        }
        #expect(entry.title == "Radiohead")
    }
}

/// A subject's topic, without reply and forward prefixes.
struct SubjectTests {
    @Test(arguments: [
        ("Re: Fwd: RE[2]: Dinner Thursday", "Dinner Thursday"),
        ("FW: TR: Budget", "Budget"),
        ("תגובה: ארוחת ערב", "ארוחת ערב"),
        ("העבר: ארוחת ערב", "ארוחת ערב"),
        ("Dinner: Thursday", "Dinner: Thursday"),
        ("Re:", "Re:"),
    ])
    func dropsPrefixes(subject: String, topic: String) {
        #expect(Subject.withoutPrefixes(subject) == topic)
    }
}

/// An event the reader added from a chip shows as in the calendar, and isn't offered again, while its messages still
/// name its time.
struct AddedEventChipsTests {
    let now = ISO8601DateFormatter().date(from: "2027-03-10T12:00:00Z")!
    let tuesday = ISO8601DateFormatter().date(from: "2027-03-16T15:00:00Z")!

    func found(times: [Date], origin: MessageOrigin = .personal, bookings: [Booking] = []) -> ActionChips.Found {
        ActionChips.Found(
            markup: ReservationMarkup(bookings: bookings),
            detected: times.map { .time(MentionedTime(start: $0, excerpt: "Tuesday")) }, subject: "Coffee",
            origin: origin, date: now)
    }

    var coffee: CalendarEntry {
        CalendarEntry(
            source: .mentioned, title: "Coffee with Dana", start: tuesday, end: nil, isAllDay: false, timeZone: nil,
            location: nil)
    }

    @Test func anAddedEventShowsInTheCalendarInsteadOfBeingOffered() {
        let chips = ActionChips.chips(
            from: [found(times: [tuesday])], mentioned: coffee, added: [AddedEvent(coffee)], now: now)
        #expect(chips == [.inCalendar(coffee)])
    }

    @Test func itShowsWithoutAReadingWhileTheMessagesStillNameItsTime() {
        let added = AddedEvent(coffee)
        #expect(
            ActionChips.chips(from: [found(times: [tuesday])], added: [added], now: now) == [.inCalendar(added.entry)])
        #expect(ActionChips.chips(from: [found(times: [])], added: [added], now: now).isEmpty, "the time is gone")
        #expect(
            ActionChips.chips(from: [found(times: [tuesday], origin: .bulk)], added: [added], now: now).isEmpty,
            "a list's time isn't the reader's")
        #expect(
            ActionChips.chips(from: [found(times: [tuesday], origin: .booking)], added: [added], now: now)
                == [.inCalendar(added.entry)], "a booking notice's time is")
        #expect(
            ActionChips.chips(from: [found(times: [tuesday])], added: [added], now: tuesday).isEmpty, "it's over")
    }

    @Test func aMovedEventIsOfferedAgainAtItsNewTime() {
        let later = tuesday.addingTimeInterval(3600)
        let moved = CalendarEntry(
            source: .mentioned, title: "Coffee with Dana", start: later, end: nil, isAllDay: false, timeZone: nil,
            location: nil)
        let chips = ActionChips.chips(
            from: [found(times: [later])], mentioned: moved, added: [AddedEvent(coffee)], now: now)
        #expect(chips == [.calendar(moved)])
    }

    @Test func aNewerEventTheModelFindsTakesTheAddedOnesPlace() {
        let friday = tuesday.addingTimeInterval(3 * 86400)
        let dinner = CalendarEntry(
            source: .mentioned, title: "Dinner", start: friday, end: nil, isAllDay: false, timeZone: nil,
            location: nil)
        let chips = ActionChips.chips(
            from: [found(times: [tuesday, friday])], mentioned: dinner, added: [AddedEvent(coffee)], now: now)
        #expect(chips == [.calendar(dinner)])
    }

    @Test func aWholeDaysEventShowsAllThroughItsDay() {
        let day = AddedEvent(start: tuesday, title: "Offsite", isAllDay: true)
        let noon = tuesday.addingTimeInterval(12 * 3600)
        #expect(ActionChips.chips(from: [found(times: [tuesday])], added: [day], now: noon) == [.inCalendar(day.entry)])
        #expect(ActionChips.chips(from: [found(times: [tuesday])], added: [day], now: noon + 86400).isEmpty)
    }

    @Test func aSharedEventIsKnownByItsWholeSecondToo() throws {
        let json = Data(
            #"{"isAllDay":false,"start":\#(tuesday.timeIntervalSinceReferenceDate + 0.5),"title":"Coffee"}"#.utf8)
        let shared = try JSONDecoder().decode(AddedEvent.self, from: json)
        #expect(shared == AddedEvent(start: tuesday, title: "Coffee", isAllDay: false))
    }

    @Test func anAddedBookingShowsInTheCalendar() throws {
        let start = try #require(MarkupDate("2027-03-15T20:00:00Z", readerTimeZone: TimeZone(secondsFromGMT: 0)!))
        let dinner = Booking(kind: .table, name: "Taizu", start: start)
        let offered = ActionChips.chips(from: [found(times: [], bookings: [dinner])], now: now)
        guard case .calendar(let entry) = offered.first else {
            Issue.record("Expected a calendar chip, got \(offered)")
            return
        }
        let added = ActionChips.chips(
            from: [found(times: [], bookings: [dinner])], added: [AddedEvent(entry)], now: now)
        #expect(added == [.inCalendar(entry)])
    }

    @Test func anEventIsKnownByItsStartToTheSecond() {
        let added = AddedEvent(start: tuesday.addingTimeInterval(0.4), title: "Coffee", isAllDay: false)
        #expect(added.starts(at: tuesday))
        #expect(added.starts(at: tuesday.addingTimeInterval(0.9)))
        #expect(!added.starts(at: tuesday.addingTimeInterval(1)))
    }
}
