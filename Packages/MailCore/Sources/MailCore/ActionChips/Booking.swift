public import Foundation

/// Something the reader booked, as a sender's schema.org markup describes it: a flight, a stay, a table, a ticket, a
/// car or a trip by train or bus.
public struct Booking: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// "LY 8": the airline's code and the flight's number, as a boarding pass shows them.
        case flight(String)
        case stay
        case table
        case event
        case car
        /// The train's or bus's number, when the markup gives one.
        case train(String?)
        case bus(String?)
    }

    public let kind: Kind
    /// What it's called: the hotel's, restaurant's or event's name, or "Tel Aviv to Rome" for a trip.
    public let name: String
    public let start: MarkupDate?
    public let end: MarkupDate?
    /// Where it starts: the hotel, the restaurant, the venue, the airport or station, the car's pickup.
    public let place: Place?
    /// The airline's or host's online check-in page.
    public let checkIn: URL?
    /// The sender's booking reference, as "RXJ34P", which a later change or cancellation names again.
    public let reference: String?

    public init(
        kind: Kind, name: String, start: MarkupDate?, end: MarkupDate? = nil, place: Place? = nil, checkIn: URL? = nil,
        reference: String? = nil
    ) {
        self.kind = kind
        self.name = name
        self.start = start
        self.end = end
        self.place = place
        self.checkIn = checkIn
        self.reference = reference
    }

    /// What a later message about the same booking shares with this one: its reference and kind, since one
    /// reference covers each flight of a trip, or else its kind and name.
    public enum Identity: Hashable, Sendable {
        case reference(String, Kind)
        case described(Kind, String)
    }

    public var identity: Identity {
        reference.map { .reference($0, kind) } ?? .described(kind, name)
    }

    func with(reference: String?) -> Booking {
        Booking(
            kind: kind, name: name, start: start, end: end, place: place, checkIn: checkIn, reference: reference)
    }
}

/// A named place with an address that Maps can find.
public struct Place: Hashable, Sendable {
    public let name: String?
    /// One line, as a person writes it: "Via Roma 1, Rome, Italy".
    public let address: String?

    public init(name: String?, address: String?) {
        self.name = name
        self.address = address
    }

    /// What Maps searches for: the address, or the name when there's no address.
    public var query: String? { address ?? name }
}

/// A package on its way, as a shop's markup or the body's tracking number describes it.
public struct Parcel: Hashable, Sendable {
    public let carrier: String?
    public let trackingNumber: String?
    public let trackingURL: URL

    public init(carrier: String?, trackingNumber: String?, trackingURL: URL) {
        self.carrier = carrier
        self.trackingNumber = trackingNumber
        self.trackingURL = trackingURL
    }
}
