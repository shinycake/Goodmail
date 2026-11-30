public import Foundation

/// The chips a conversation offers, from what its newest messages' markup describes and what the detectors find in
/// their new words. Markup is trusted for what it names; a detected time is offered only from personal mail, once, and
/// only when no booking already offers the calendar, since a newsletter's "sale ends Friday" isn't the reader's plan.
/// Nothing that's over is offered, nor anything a year or more away.
public enum ActionChips {
    /// At most this many, so the row stays one glance.
    public static let limit = 4
    /// How many of the newest messages are read: what to act on is in the latest few.
    static let readMessages = 5

    /// What one message contributes.
    public struct Found: Hashable, Sendable {
        public let markup: ReservationMarkup
        public let detected: [DetectedItem]
        /// The message's subject, which names a time its words mention.
        public let subject: String
        /// Whether it came from a mailing list, whose times aren't the reader's own.
        public let isBulk: Bool

        public init(markup: ReservationMarkup, detected: [DetectedItem], subject: String, isBulk: Bool) {
            self.markup = markup
            self.detected = detected
            self.subject = subject
            self.isBulk = isBulk
        }
    }

    /// Reads the conversation's newest messages, off the caller's actor, since parsing and detection take a while.
    @concurrent
    public static func find(in messages: [Message], timeZone: TimeZone, now: Date) async -> [ActionChip] {
        var found: [Found] = []
        for message in messages.sorted(by: { $0.date > $1.date }).prefix(readMessages) {
            if Task.isCancelled { return [] }
            let markup = message.body.markup.map { ReservationMarkup(html: $0, readerTimeZone: timeZone) }
            let detected = await DetectedItem.detect(
                in: ReplyText(body: message.body).text, documentDate: message.date, timeZone: timeZone)
            found.append(
                Found(
                    markup: markup ?? ReservationMarkup(), detected: detected, subject: message.subject,
                    isBulk: message.unsubscribe != nil))
        }
        return chips(from: found, now: now)
    }

    /// The chips, newest message first: tracking, check-in, calendar, then directions, each offered once.
    public static func chips(from found: [Found], now: Date) -> [ActionChip] {
        let horizon = now.addingTimeInterval(365 * 24 * 3600)
        func upcoming(_ booking: Booking) -> Bool {
            guard let start = booking.start else { return false }
            let last = booking.end ?? start
            // A day without a time lasts all of it.
            let over = last.isAllDay ? last.date.addingTimeInterval(24 * 3600) : last.date
            return over > now && start.date < horizon
        }
        let bookings = latest(found.map(\.markup)).filter(upcoming)
        var parcels = found.flatMap(\.markup.parcels)
        for case .parcel(let parcel) in found.flatMap(\.detected) { parcels.append(parcel) }

        var chips: [ActionChip] = []
        func add(_ chip: ActionChip) {
            if !chips.contains(chip) { chips.append(chip) }
        }
        var trackedURLs: Set<URL> = []
        var trackedNumbers: Set<String> = []
        for parcel in parcels where trackedURLs.insert(parcel.trackingURL).inserted {
            if let number = parcel.trackingNumber, !trackedNumbers.insert(number).inserted { continue }
            add(.track(parcel))
        }
        for booking in bookings where booking.checkIn != nil { add(.checkIn(booking)) }
        for booking in bookings {
            if let entry = entry(for: booking) { add(.calendar(entry)) }
        }
        if bookings.isEmpty, let mentioned = mentionedEntry(in: found, now: now, horizon: horizon) {
            add(.calendar(mentioned))
        }
        for booking in bookings {
            if let place = booking.place, place.query != nil, booking.kind.isPlace { add(.directions(place)) }
        }
        return Array(chips.prefix(limit))
    }

    /// Each booking as its newest message describes it, newest first, leaving out what a newer message cancelled:
    /// a changed flight's old time isn't offered beside its new one.
    static func latest(_ markups: [ReservationMarkup]) -> [Booking] {
        var settled: Set<Booking.Identity> = []
        var bookings: [Booking] = []
        for markup in markups {
            let described = markup.bookings.filter { !settled.contains($0.identity) }
            bookings += described
            settled.formUnion(described.map(\.identity))
            settled.formUnion(markup.cancelled)
        }
        return bookings
    }

    private static func entry(for booking: Booking) -> CalendarEntry? {
        guard let start = booking.start else { return nil }
        let title =
            switch booking.kind {
            case .flight(let code): "\(code) \(booking.name)"
            case .train(let number?), .bus(let number?): "\(number) \(booking.name)"
            case .stay, .table, .event, .car, .train(nil), .bus(nil): booking.name
            }
        let location = [booking.place?.name, booking.place?.address].compactMap(\.self).joined(separator: ", ")
        return CalendarEntry(
            source: .booking(booking.kind), title: title, start: start.date, end: booking.end?.date,
            isAllDay: start.isAllDay, timeZone: start.timeZone, location: location.isEmpty ? nil : location)
    }

    /// The first upcoming time a personal message's words name, titled by its subject.
    private static func mentionedEntry(in found: [Found], now: Date, horizon: Date) -> CalendarEntry? {
        for message in found where !message.isBulk {
            for case .event(let start, let end, let isAllDay) in message.detected where start > now && start < horizon {
                return CalendarEntry(
                    source: .mentioned, title: Subject.withoutPrefixes(message.subject), start: start, end: end,
                    isAllDay: isAllDay, timeZone: nil, location: nil)
            }
        }
        return nil
    }
}

extension Booking.Kind {
    /// Whether the booking happens at a place worth directions: a hotel, a restaurant, a venue or a car's pickup. An
    /// airport or a station is where the reader goes by habit, and its name alone is a poor search.
    fileprivate var isPlace: Bool {
        switch self {
        case .stay, .table, .event, .car: true
        case .flight, .train, .bus: false
        }
    }
}
