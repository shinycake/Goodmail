public import Foundation

/// The bookings and deliveries a message's schema.org markup describes, as airlines, hotels, restaurants, ticket sellers
/// and shops write it into their mail for Apple Mail and Gmail: JSON-LD in `<script type="application/ld+json">`.
/// Microdata isn't read; senders that write it write JSON-LD too. A cancelled reservation describes nothing to do,
/// and undoes what an earlier message booked under it.
public struct ReservationMarkup: Hashable, Sendable {
    public let bookings: [Booking]
    public let parcels: [Parcel]
    /// The bookings it cancels.
    public let cancelled: Set<Booking.Identity>

    public init(bookings: [Booking] = [], parcels: [Parcel] = [], cancelled: Set<Booking.Identity> = []) {
        self.bookings = bookings
        self.parcels = parcels
        self.cancelled = cancelled
    }

    public var isEmpty: Bool { bookings.isEmpty && parcels.isEmpty }

    /// Reads every JSON-LD block in the HTML. A block that isn't JSON, or a node of a type this doesn't know, is
    /// skipped. Times without an offset read in `readerTimeZone`.
    public init(html: String, readerTimeZone: TimeZone) {
        var bookings: [Booking] = []
        var parcels: [Parcel] = []
        var cancelled: Set<Booking.Identity> = []
        for node in Self.blocks(in: html).flatMap(Self.nodes) {
            let reader = Node(node, timeZone: readerTimeZone)
            switch reader.type {
            case "ParcelDelivery":
                parcels += reader.parcel.map { [$0] } ?? []
            case let type?:
                let described = reader.bookings(of: type).map { $0.with(reference: reader.string("reservationNumber")) }
                if reader.isCancelled {
                    cancelled.formUnion(described.map(\.identity))
                } else {
                    bookings += described
                }
            case nil:
                continue
            }
        }
        self.init(bookings: bookings, parcels: parcels, cancelled: cancelled)
    }

    /// The text of each `application/ld+json` script.
    static func blocks(in html: String) -> [String] {
        html.matches(of: /(?is)<script\b[^>]*\btype\s*=\s*["']?application\/ld\+json["']?[^>]*>(.*?)<\/script\s*>/)
            .map { String($0.output.1) }
    }

    /// The objects a block holds: itself, each in an array, or each in an `@graph`.
    private static func nodes(_ block: String) -> [[String: Any]] {
        guard let data = block.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { return [] }
        return flattened(json)
    }

    private static func flattened(_ json: Any) -> [[String: Any]] {
        if let array = json as? [Any] { return array.flatMap(flattened) }
        guard let object = json as? [String: Any] else { return [] }
        if let graph = object["@graph"] { return flattened(graph) }
        return [object]
    }
}

/// One JSON-LD object, read leniently: senders write a value as a string, a number, an object or a one-item array.
private struct Node {
    let object: [String: Any]
    let timeZone: TimeZone

    init(_ object: [String: Any], timeZone: TimeZone) {
        self.object = object
        self.timeZone = timeZone
    }

    /// The type without its vocabulary: `FlightReservation` for `http://schema.org/FlightReservation`. The first of
    /// several.
    var type: String? {
        let raw = (object["@type"] as? String) ?? (object["@type"] as? [Any])?.first as? String
        return raw.map { $0.split(separator: "/").last.map(String.init) ?? $0 }
    }

    var isCancelled: Bool {
        string("reservationStatus")?.hasSuffix("Cancelled") == true
    }

    /// The value as text. Some senders HTML-escape their JSON-LD's strings, as FareHarbor writes "Mozart&#x27;s",
    /// though nothing reads a script's text as HTML, so character references are decoded.
    func string(_ key: String) -> String? {
        let value = object[key]
        let text: String? =
            switch value {
            case let text as String: text
            case let number as Int: String(number)
            case let array as [Any]: array.first as? String
            default: nil
            }
        let trimmed = text.map(HTMLEntities.decode)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    func node(_ key: String) -> Node? {
        nodes(key).first
    }

    func nodes(_ key: String) -> [Node] {
        switch object[key] {
        case let object as [String: Any]: [Node(object, timeZone: timeZone)]
        case let array as [Any]: array.compactMap { ($0 as? [String: Any]).map { Node($0, timeZone: timeZone) } }
        default: []
        }
    }

    func date(_ keys: String...) -> MarkupDate? {
        keys.lazy.compactMap { string($0) }.compactMap { MarkupDate($0, readerTimeZone: timeZone) }.first
    }

    func url(_ key: String) -> URL? {
        guard let text = string(key) ?? node(key)?.string("urlTemplate") ?? node(key)?.string("url"),
            let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { return nil }
        return url
    }

    /// The thing's own name: the hotel's, the airline's, the event's.
    var name: String? { string("name") }

    /// A `Place`'s or business's name and one-line address.
    var place: Place? {
        let address: String? =
            if let line = string("address") {
                line
            } else if let postal = node("address") {
                postal.addressLine
            } else {
                nil
            }
        guard name != nil || address != nil else { return nil }
        return Place(name: name, address: address)
    }

    /// A `PostalAddress` on one line, in the order a person writes it.
    var addressLine: String? {
        let country = string("addressCountry") ?? node("addressCountry")?.name
        let region = [string("addressRegion"), string("postalCode")].compactMap(\.self).joined(separator: " ")
        let parts: [String?] = [string("streetAddress"), string("addressLocality"), region, country]
        let line = parts.compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", ")
        return line.isEmpty ? nil : line
    }

    var parcel: Parcel? {
        guard let url = url("trackingUrl") else { return nil }
        return Parcel(
            carrier: node("carrier")?.name ?? node("provider")?.name ?? string("carrier"),
            trackingNumber: string("trackingNumber"), trackingURL: url)
    }

    /// The online check-in page, from `checkinUrl` or a `CheckInAction`.
    var checkIn: URL? {
        url("checkinUrl")
            ?? nodes("potentialAction").first { $0.type == "CheckInAction" }.flatMap { $0.url("target") }
    }

    func bookings(of type: String) -> [Booking] {
        let subjects = nodes("reservationFor")
        switch type {
        case "FlightReservation":
            return subjects.compactMap { flight($0) }
        case "LodgingReservation":
            guard let hotel = subjects.first, let name = hotel.name else { return [] }
            return [
                Booking(
                    kind: .stay, name: name, start: date("checkinTime", "checkinDate"),
                    end: date("checkoutTime", "checkoutDate"), place: hotel.place, checkIn: checkIn)
            ]
        case "FoodEstablishmentReservation":
            guard let restaurant = subjects.first, let name = restaurant.name else { return [] }
            return [
                Booking(
                    kind: .table, name: name, start: date("startTime"), end: date("endTime"), place: restaurant.place)
            ]
        case "EventReservation":
            guard let event = subjects.first, let name = event.name else { return [] }
            return [
                Booking(
                    kind: .event, name: name, start: event.date("startDate"), end: event.date("endDate"),
                    place: event.node("location")?.place)
            ]
        case "RentalCarReservation":
            let car = subjects.first
            guard let name = car?.name ?? car?.node("brand")?.name ?? node("provider")?.name else { return [] }
            return [
                Booking(
                    kind: .car, name: name, start: date("pickupTime"), end: date("dropoffTime"),
                    place: node("pickupLocation")?.place)
            ]
        case "TrainReservation", "BusReservation":
            let train = type == "TrainReservation"
            return subjects.compactMap { trip in
                let from = trip.node(train ? "departureStation" : "departureBusStop")
                let to = trip.node(train ? "arrivalStation" : "arrivalBusStop")
                guard let name = Self.route(from: from?.name, to: to?.name) else { return nil }
                let number = trip.string(train ? "trainNumber" : "busNumber")
                return Booking(
                    kind: train ? .train(number) : .bus(number), name: name, start: trip.date("departureTime"),
                    end: trip.date("arrivalTime"), place: from?.place)
            }
        default:
            return []
        }
    }

    private func flight(_ flight: Node) -> Booking? {
        guard let number = flight.string("flightNumber") else { return nil }
        let airline = flight.node("airline")?.string("iataCode") ?? flight.node("airline")?.string("name")
        let code = ReservationMarkup.flightCode(number: number, airline: airline)
        let departure = flight.node("departureAirport")
        let arrival = flight.node("arrivalAirport")
        let name =
            Self.route(
                from: departure?.string("iataCode") ?? departure?.name,
                to: arrival?.string("iataCode") ?? arrival?.name) ?? code
        return Booking(
            kind: .flight(code), name: name, start: flight.date("departureTime"), end: flight.date("arrivalTime"),
            place: departure.flatMap { $0.name.map { Place(name: $0, address: nil) } }, checkIn: checkIn)
    }

    /// "TLV – FCO".
    private static func route(from: String?, to: String?) -> String? {
        guard let from, let to else { return nil }
        return "\(from) – \(to)"
    }
}

extension ReservationMarkup {
    /// "LY 8", however the sender writes it: some write the whole flight, "LY8" or "LY 8", as its number, so one flight
    /// from two senders is one booking.
    static func flightCode(number: String, airline: String?) -> String {
        let number = number.trimmingCharacters(in: .whitespaces)
        if let whole = number.wholeMatch(of: /([A-Za-z0-9]{2})\s*(\d{1,4}[A-Za-z]?)/),
            whole.output.1.contains(where: \.isLetter)
        {
            return "\(whole.output.1.uppercased()) \(whole.output.2.uppercased())"
        }
        return airline.map { "\($0) \(number)" } ?? number
    }
}
