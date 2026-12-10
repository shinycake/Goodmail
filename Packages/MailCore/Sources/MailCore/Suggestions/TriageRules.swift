public import Foundation

extension Triage.Facts {
    /// What rules tell of a conversation from its latest message, `latest`, and whether the reader wrote in it.
    /// Markup with no time zone is read in `timeZone`.
    public init(latest: Message, readerWrote: Bool, timeZone: TimeZone) {
        let markup = latest.body.markup.map { ReservationMarkup(html: $0, readerTimeZone: timeZone) }
        self.init(
            origin: MessageOrigin(subject: latest.subject, hasUnsubscribe: latest.unsubscribe != nil),
            hasCode: OneTimeCode(in: "\(latest.subject)\n\(latest.body.text)") != nil,
            bookingEnds: markup.flatMap(Self.lastEnd),
            readerWrote: readerWrote)
    }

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
