import Foundation
import Testing

@testable import MailCore

/// A sender's schema.org JSON-LD becomes the bookings and deliveries it describes.
struct ReservationMarkupTests {
    let rome = TimeZone(identifier: "Europe/Rome")!

    func markup(_ json: String) -> ReservationMarkup {
        ReservationMarkup(
            html: "<html><head><script type=\"application/ld+json\">\(json)</script></head><body>Hi</body></html>",
            readerTimeZone: rome)
    }

    @Test func aFlightNamesItsAirlineNumberRouteTimesAndCheckIn() throws {
        let found = markup(
            """
            {"@context": "http://schema.org", "@type": "FlightReservation", "reservationNumber": "RXJ34P",
             "reservationFor": {"@type": "Flight", "flightNumber": "8",
               "airline": {"@type": "Airline", "name": "El Al", "iataCode": "LY"},
               "departureAirport": {"@type": "Airport", "name": "Ben Gurion", "iataCode": "TLV"},
               "departureTime": "2027-03-14T09:40:00+02:00",
               "arrivalAirport": {"@type": "Airport", "name": "Fiumicino", "iataCode": "FCO"},
               "arrivalTime": "2027-03-14T12:55:00+01:00"},
             "checkinUrl": "https://www.elal.com/checkin"}
            """)
        let flight = try #require(found.bookings.first)
        #expect(flight.kind == .flight("LY 8"))
        #expect(flight.name == "TLV – FCO")
        #expect(flight.start?.date == ISO8601DateFormatter().date(from: "2027-03-14T07:40:00Z"))
        #expect(flight.start?.timeZone == TimeZone(secondsFromGMT: 7200))
        #expect(flight.end?.date == ISO8601DateFormatter().date(from: "2027-03-14T11:55:00Z"))
        #expect(flight.checkIn == URL(string: "https://www.elal.com/checkin"))
    }

    @Test func eachLegOfAConnectionIsItsOwnFlight() {
        let found = markup(
            """
            {"@type": "FlightReservation", "reservationFor": [
              {"@type": "Flight", "flightNumber": "LH687", "departureTime": "2027-03-14T06:00:00Z",
               "departureAirport": {"iataCode": "TLV"}, "arrivalAirport": {"iataCode": "FRA"}},
              {"@type": "Flight", "flightNumber": "LH232", "departureTime": "2027-03-14T12:00:00Z",
               "departureAirport": {"iataCode": "FRA"}, "arrivalAirport": {"iataCode": "FCO"}}]}
            """)
        #expect(found.bookings.map(\.kind) == [.flight("LH 687"), .flight("LH 232")])
    }

    @Test func aStayReadsItsDaysAndAddressAndACheckInAction() throws {
        let found = markup(
            """
            [{"@type": "LodgingReservation",
              "reservationFor": {"@type": "LodgingBusiness", "name": "Hotel Artemide",
                "address": {"@type": "PostalAddress", "streetAddress": "Via Nazionale 22", "addressLocality": "Rome",
                  "postalCode": "00184", "addressCountry": {"@type": "Country", "name": "Italy"}}},
              "checkinDate": "2027-03-14", "checkoutDate": "2027-03-17",
              "potentialAction": {"@type": "CheckInAction", "target": {"urlTemplate": "https://hotel.example/in"}}}]
            """)
        let stay = try #require(found.bookings.first)
        #expect(stay.kind == .stay)
        #expect(stay.place == Place(name: "Hotel Artemide", address: "Via Nazionale 22, Rome, 00184, Italy"))
        #expect(stay.start?.isAllDay == true)
        #expect(stay.start?.timeZone == nil)
        #expect(stay.checkIn == URL(string: "https://hotel.example/in"))
    }

    @Test func aTableAnEventACarAndATrainAreRead() {
        let found = markup(
            """
            {"@graph": [
              {"@type": "FoodEstablishmentReservation", "startTime": "2027-03-15T20:00",
               "reservationFor": {"@type": "FoodEstablishment", "name": "Taizu", "address": "Menachem Begin 23, Tel Aviv"}},
              {"@type": "EventReservation", "reservationFor": {"@type": "Event", "name": "Radiohead",
               "startDate": "2027-06-01T21:00:00+03:00", "location": {"@type": "Place", "name": "Park HaYarkon"}}},
              {"@type": "RentalCarReservation", "pickupTime": "2027-03-14T14:00:00+01:00",
               "reservationFor": {"@type": "Car", "brand": {"@type": "Brand", "name": "Fiat"}},
               "pickupLocation": {"@type": "Place", "name": "Hertz Fiumicino"}},
              {"@type": "TrainReservation", "reservationFor": {"@type": "TrainTrip", "trainNumber": "9531",
               "departureStation": {"name": "Roma Termini"}, "arrivalStation": {"name": "Firenze SMN"},
               "departureTime": "2027-03-16T08:15:00+01:00"}}]}
            """)
        #expect(found.bookings.map(\.kind) == [.table, .event, .car, .train("9531")])
        #expect(found.bookings.map(\.name) == ["Taizu", "Radiohead", "Fiat", "Roma Termini – Firenze SMN"])
        #expect(found.bookings[0].place?.address == "Menachem Begin 23, Tel Aviv")
    }

    @Test func htmlEscapedStringsReadAsTheirCharacters() {
        let found = markup(
            #"{"@type": "EventReservation", "reservationFor": {"@type": "Event", "name": "Festival &amp; Lights", "startDate": "2027-06-01T21:00:00+03:00", "location": {"@type": "Place", "name": "Mozart&#x27;s", "address": "3825 Lake Austin Blvd"}}}"#
        )
        #expect(found.bookings.map(\.name) == ["Festival & Lights"])
        #expect(found.bookings.first?.place == Place(name: "Mozart's", address: "3825 Lake Austin Blvd"))
        let parcel = markup(
            #"{"@type": "ParcelDelivery", "trackingUrl": "https://carrier.example/track?n=1Z&amp;lang=en&region=AT&T"}"#
        )
        #expect(
            parcel.parcels.map(\.trackingURL) == [
                URL(string: "https://carrier.example/track?n=1Z&lang=en&region=AT&T")!
            ])
    }

    @Test func aDeliveryNeedsItsTrackingPage() {
        let found = markup(
            """
            [{"@type": "ParcelDelivery", "trackingNumber": "1Z999AA10123456784",
              "trackingUrl": "https://www.ups.com/track?tracknum=1Z999AA10123456784",
              "carrier": {"@type": "Organization", "name": "UPS"}},
             {"@type": "ParcelDelivery", "trackingNumber": "no page"}]
            """)
        #expect(
            found.parcels == [
                Parcel(
                    carrier: "UPS", trackingNumber: "1Z999AA10123456784",
                    trackingURL: URL(string: "https://www.ups.com/track?tracknum=1Z999AA10123456784")!)
            ])
    }

    @Test(arguments: [
        #"{"@type": "LodgingReservation", "reservationStatus": "http://schema.org/ReservationCancelled", "reservationFor": {"name": "Hotel"}, "checkinDate": "2027-03-14"}"#,
        #"{"@type": "Organization", "name": "Not a booking"}"#,
        "not json at all",
        #"{"@type": "ParcelDelivery", "trackingUrl": "javascript:alert(1)"}"#,
    ])
    func whatDescribesNothingToDoIsSkipped(json: String) {
        #expect(markup(json).isEmpty)
    }

    @Test func aCancellationNamesWhatItCancels() {
        let cancelled = markup(
            #"{"@type": "LodgingReservation", "reservationNumber": "H42", "reservationStatus": "ReservationCancelled", "reservationFor": {"name": "Hotel"}, "checkinDate": "2027-03-14"}"#
        )
        #expect(cancelled.cancelled == [.reference("H42", .stay)])
        let booked = markup(
            #"{"@type": "LodgingReservation", "reservationNumber": "H42", "reservationFor": {"name": "Hotel"}, "checkinDate": "2027-03-14"}"#
        )
        #expect(booked.bookings.map(\.identity) == [.reference("H42", .stay)])
    }

    @Test(arguments: [("LY8", nil), ("LY 8", nil), ("8", "LY"), ("ly8", nil), ("8", nil)])
    func aFlightCodeReadsTheSameHoweverItsWritten(number: String, airline: String?) {
        let code = ReservationMarkup.flightCode(number: number, airline: airline)
        #expect(code == (number == "8" && airline == nil ? "8" : "LY 8"))
    }

    @Test func htmlWithoutMarkupHasNone() {
        let found = ReservationMarkup(
            html: "<script type=\"text/javascript\">{\"@type\": \"FlightReservation\"}</script>", readerTimeZone: rome)
        #expect(found.isEmpty)
    }
}

/// Markup's ISO 8601 days and times.
struct MarkupDateTests {
    let rome = TimeZone(identifier: "Europe/Rome")!

    @Test(arguments: [
        ("2027-03-14T09:40:00+02:00", "2027-03-14T07:40:00Z"),
        ("2027-03-14T09:40:00Z", "2027-03-14T09:40:00Z"),
        ("2027-03-14T09:40:00.000-0500", "2027-03-14T14:40:00Z"),
        // No offset reads in the reader's time zone, an hour ahead of UTC in March.
        ("2027-03-14T09:40", "2027-03-14T08:40:00Z"),
        ("2027-03-14", "2027-03-13T23:00:00Z"),
        // An hours-only offset, and lowercase letters.
        ("2027-03-14T09:40:00+02", "2027-03-14T07:40:00Z"),
        ("2027-03-14t09:40:00z", "2027-03-14T09:40:00Z"),
        // A time the clocks skip happens the hour after.
        ("2027-03-28T02:30", "2027-03-28T01:30:00Z"),
    ])
    func readsTheMoment(text: String, utc: String) throws {
        let date = try #require(MarkupDate(text, readerTimeZone: rome))
        #expect(date.date == ISO8601DateFormatter().date(from: utc))
    }

    @Test(arguments: ["", "March 14", "2027-13-01", "2027-02-30T10:00", "2027-03-14T09:40+25:00"])
    func refusesWhatIsntOne(text: String) {
        #expect(MarkupDate(text, readerTimeZone: rome) == nil)
    }
}
