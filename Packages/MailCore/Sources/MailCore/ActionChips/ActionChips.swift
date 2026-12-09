public import Foundation

/// The chips a conversation offers, from what its newest messages' markup describes and what the detectors find in
/// their new words. Markup is trusted for what it names; a detected time is offered only when it is the reader's
/// event (`MentionedEvents`), once, and only when no booking already offers the calendar. Nothing that's over is
/// offered, nor anything a year or more away.
public enum ActionChips {
    /// At most this many, so the row stays one glance.
    public static let limit = 4
    /// How many of the newest messages are read: what to act on is in the latest few.
    public static let readMessages = 5
    /// How long after its message a package is still tracked: by then it has come or is lost.
    static let parcelLasts: TimeInterval = 30 * 24 * 3600
    /// How long after its message a one-time code is still offered: most run out in ten or fifteen minutes, and
    /// AutoFill offers one for only three.
    static let codeLasts: TimeInterval = 30 * 60

    /// What one message contributes.
    public struct Found: Hashable, Sendable {
        public let markup: ReservationMarkup
        public let detected: [DetectedItem]
        /// The message's subject, which names a time its words mention.
        public let subject: String
        /// Who wrote it, as the message names them.
        public let sender: String
        /// Its new words, without what it quotes, which say what its times are.
        public let text: String
        /// Whose plans its times can be.
        public let origin: MessageOrigin
        /// When it was sent: a package it tracks has arrived long since.
        public let date: Date

        public init(
            markup: ReservationMarkup, detected: [DetectedItem], subject: String, sender: String = "",
            text: String = "", origin: MessageOrigin, date: Date
        ) {
            self.markup = markup
            self.detected = detected
            self.subject = subject
            self.sender = sender
            self.text = text
            self.origin = origin
            self.date = date
        }
    }

    /// Reads the conversation's newest messages, off the caller's actor, since parsing and detection take a while.
    @concurrent
    public static func read(_ messages: [Message], timeZone: TimeZone) async -> [Found] {
        var found: [Found] = []
        for message in messages.sorted(by: { $0.date > $1.date }).prefix(readMessages) {
            if Task.isCancelled { return [] }
            let markup = message.body.markup.map { ReservationMarkup(html: $0, readerTimeZone: timeZone) }
            let text = ReplyText(body: message.body).text
            let detected = await DetectedItem.detect(in: text, documentDate: message.date, timeZone: timeZone)
            found.append(
                Found(
                    markup: markup ?? ReservationMarkup(), detected: detected, subject: message.subject,
                    sender: message.from.displayName, text: text,
                    origin: MessageOrigin(subject: message.subject, hasUnsubscribe: message.unsubscribe != nil),
                    date: message.date))
        }
        return found
    }

    /// The event a time in the newest messages to the reader names, when no booking already offers the calendar. Off
    /// the caller's actor, since the rules read every time's words and the reader may take a while.
    @concurrent
    public static func mentioned(in found: [Found], reader: (any EventReader)?, now: Date) async -> CalendarEntry? {
        guard bookings(in: found, now: now).isEmpty else { return nil }
        return await MentionedEvents.entry(in: found, reader: reader, now: now, horizon: horizon(from: now))
    }

    /// Whether a message to the reader among `found` still names `start`, so an event offered for it still stands.
    public static func names(_ start: Date, in found: [Found]) -> Bool {
        names(in: found) { $0 == start }
    }

    /// Whether a message to the reader among `found` names a time that starts when `starts` says.
    private static func names(in found: [Found], _ starts: (Date) -> Bool) -> Bool {
        found.contains { message in
            message.origin.speaksForReader
                && message.detected.contains { item in
                    if case .time(let time) = item { starts(time.start) } else { false }
                }
        }
    }

    /// The chips, newest message first: the code to copy, tracking, check-in, calendar, then directions, each offered
    /// once.
    /// `mentioned` is the event `mentioned(in:reader:now:)` found, offered when no booking offers the calendar; without
    /// one, an event the reader added whose time the messages still name shows in its place. An event among `added`
    /// shows as in the calendar rather than offered again.
    public static func chips(
        from found: [Found], mentioned: CalendarEntry? = nil, added: [AddedEvent] = [], now: Date
    ) -> [ActionChip] {
        let bookings = bookings(in: found, now: now)
        let shipping = found.filter { now.timeIntervalSince($0.date) < parcelLasts }
        var parcels = shipping.flatMap(\.markup.parcels)
        for case .parcel(let parcel) in shipping.flatMap(\.detected) { parcels.append(parcel) }

        var chips: [ActionChip] = []
        func add(_ chip: ActionChip) {
            if !chips.contains(chip) { chips.append(chip) }
        }
        if let code = code(in: found, now: now) { add(.copyCode(code.code)) }
        var trackedURLs: Set<URL> = []
        var trackedNumbers: Set<String> = []
        for parcel in parcels where trackedURLs.insert(parcel.trackingURL).inserted {
            if let number = parcel.trackingNumber, !trackedNumbers.insert(number).inserted { continue }
            add(.track(parcel))
        }
        for booking in bookings where booking.checkIn != nil { add(.checkIn(booking)) }
        func addCalendar(_ entry: CalendarEntry) {
            add(added.contains { $0.starts(at: entry.start) } ? .inCalendar(entry) : .calendar(entry))
        }
        for booking in bookings {
            if let entry = entry(for: booking) { addCalendar(entry) }
        }
        if bookings.isEmpty, let entry = mentioned ?? stillNamed(added, in: found, now: now) { addCalendar(entry) }
        for booking in bookings {
            if let place = booking.place, place.query != nil, booking.kind.isPlace { add(.directions(place)) }
        }
        return Array(chips.prefix(limit))
    }

    /// The one-time code the newest message gives, while it may still work. Only the newest: a code in an older one
    /// was used or replaced by the time another came.
    static func code(in found: [Found], now: Date) -> OneTimeCode? {
        guard let newest = found.max(by: { $0.date < $1.date }), now.timeIntervalSince(newest.date) < codeLasts
        else { return nil }
        return OneTimeCode(in: "\(newest.subject)\n\(newest.text)")
    }

    /// The soonest of `added` still to come whose time a message to the reader among `found` still names, as an entry.
    /// Its chip needs no reading: the reader said it's their event by adding it.
    static func stillNamed(_ added: [AddedEvent], in found: [Found], now: Date) -> CalendarEntry? {
        added.filter { event in !event.isOver(at: now) && names(in: found, event.starts(at:)) }
            .min { $0.start < $1.start }?.entry
    }

    /// The furthest ahead anything is offered.
    static func horizon(from now: Date) -> Date { now.addingTimeInterval(365 * 24 * 3600) }

    /// The bookings still to come, each as its newest message describes it.
    static func bookings(in found: [Found], now: Date) -> [Booking] {
        let horizon = horizon(from: now)
        return latest(found.map(\.markup)).filter { booking in
            guard let start = booking.start else { return false }
            let last = booking.end ?? start
            // A day without a time lasts all of it.
            let over = last.isAllDay ? last.date.addingTimeInterval(24 * 3600) : last.date
            return over > now && start.date < horizon
        }
    }

    /// Each booking as its newest message describes it, newest first, leaving out what a newer message cancelled:
    /// a changed flight's old time isn't offered beside its new one. A newer message naming a booking reference
    /// describes all of it, so one that moves the reader to another flight leaves the old flight out too.
    static func latest(_ markups: [ReservationMarkup]) -> [Booking] {
        var settled: Set<Booking.Identity> = []
        var references: Set<String> = []
        var bookings: [Booking] = []
        for markup in markups {
            let described = markup.bookings.filter { booking in
                !settled.contains(booking.identity) && !(booking.reference.map(references.contains) ?? false)
            }
            bookings += described
            settled.formUnion(described.map(\.identity))
            settled.formUnion(markup.cancelled)
            references.formUnion(markup.bookings.compactMap(\.reference))
        }
        return bookings
    }

    private static func entry(for booking: Booking) -> CalendarEntry? {
        guard let start = booking.start else { return nil }
        let title =
            switch booking.kind {
            // A flight without its airports is named by its code alone.
            case .flight(let code): booking.name == code ? code : "\(code) \(booking.name)"
            case .train(let number?), .bus(let number?): "\(number) \(booking.name)"
            case .stay, .table, .event, .car, .train(nil), .bus(nil): booking.name
            }
        let location = [booking.place?.name, booking.place?.address].compactMap(\.self).joined(separator: ", ")
        return CalendarEntry(
            source: .booking(booking.kind), title: title, start: start.date, end: booking.end?.date,
            isAllDay: start.isAllDay, timeZone: start.timeZone, location: location.isEmpty ? nil : location)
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
