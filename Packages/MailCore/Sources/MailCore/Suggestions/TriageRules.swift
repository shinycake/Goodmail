public import Foundation

extension Triage.Facts {
    /// What rules tell of a conversation from its latest message, `latest`, and whether the reader wrote in it.
    /// Markup with no time zone is read in `timeZone`.
    public init(latest: Message, readerWrote: Bool, timeZone: TimeZone) {
        let markup = latest.body.markup.map { ReservationMarkup(html: $0, readerTimeZone: timeZone) }
        let origin = MessageOrigin(subject: latest.subject, hasUnsubscribe: latest.unsubscribe != nil)
        let code = OneTimeCode(in: "\(latest.subject)\n\(latest.body.text)")
        // A booking's reference reads like a code, and it's kept until the trip, not deleted within the hour.
        let books = markup?.bookings.isEmpty == false || origin == .booking
        self.init(
            origin: origin,
            hasCode: code.map { !books && !Self.namesAReference($0.passage) } ?? false,
            bookingEnds: markup.flatMap(Self.lastEnd),
            readerWrote: readerWrote,
            isAutomated: Self.looksAutomated(latest.from.address),
            subjectSays: Triage.SubjectSays(subject: latest.subject))
    }

    /// Whether the words naming a code say it's a booking's or an order's reference, which stays useful.
    private static func namesAReference(_ passage: String) -> Bool {
        let lowered = passage.lowercased()
        let words = Set(lowered.split { !$0.isLetter }.map(String.init))
        // Hebrew joins its prefixes to the word, as "בהזמנה", so it's found within words.
        return !words.isDisjoint(with: referenceWords) || hebrewReferenceWords.contains { lowered.contains($0) }
    }

    private static let referenceWords: Set<String> = [
        "booking", "reservation", "order", "tracking", "reference", "ticket", "pnr", "itinerary",
    ]
    private static let hebrewReferenceWords = ["הזמנה", "אסמכתא", "מעקב", "כרטיס"]

    /// When the last booking `markup` holds ends, or starts when it gives no end; `nil` when it books nothing, or
    /// cancels what it books, which is then the reader's news.
    private static func lastEnd(of markup: ReservationMarkup) -> Date? {
        let live = markup.bookings.filter { !markup.cancelled.contains($0.identity) }
        guard live.count == markup.bookings.count else { return nil }
        return live.compactMap { booking in
            guard let moment = booking.end ?? booking.start else { return nil }
            // A whole day lasts to its end.
            return moment.isAllDay ? moment.date.addingTimeInterval(24 * 3600) : moment.date
        }.max()
    }
}

extension Triage {
    /// What the rules make of `candidate`. Markup with no time zone is read in `timeZone`.
    public static func ruled(_ candidate: Candidate, timeZone: TimeZone) -> Ruled {
        Ruled(
            thread: candidate.thread, date: candidate.date,
            facts: Facts(latest: candidate.latest, readerWrote: candidate.readerWrote, timeZone: timeZone))
    }
}
