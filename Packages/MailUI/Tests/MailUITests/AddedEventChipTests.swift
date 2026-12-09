import Foundation
import MailCore
import Testing

@testable import MailUI

/// A booking the reader added to their calendar shows its chip as in the calendar, as soon as the store says so,
/// rather than offering it again.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AddedEventChipTests {
    private let account = AccountID(rawValue: "a1")
    private let start = Date(timeIntervalSince1970: 1_900_000_000)

    private var booking: Message {
        let html = """
            <script type="application/ld+json">{"@type": "EventReservation", "reservationFor": {"@type": "Event",
            "name": "Radiohead", "startDate": "\(start.ISO8601Format())"}}</script><p>Your tickets</p>
            """
        return Message(
            id: Message.ID(accountID: account, messageID: "m"), threadID: "t",
            from: Contact(name: "Tickets", address: "tickets@example.com"), subject: "Your tickets",
            date: start.addingTimeInterval(-86_400), body: MessageBody(html: html))
    }

    private func model(added: AsyncThrowingStream<[AddedEvent], any Error>) -> ThreadViewModel {
        let messages = [booking]
        return ThreadViewModel(
            thread: ThreadSummary(
                id: .init(accountID: account, threadID: "t"), subject: "Your tickets", snippet: "",
                sender: messages[0].from, date: .now, isUnread: false, messageCount: 1, labelIDs: []),
            mailbox: .inbox, accountEmail: "me@example.com", accountColor: .blue,
            messages: { AsyncThrowingStream { $0.yield(messages) } },
            addedEvents: { added },
            load: {}, attachmentData: { _, _ in Data() }, source: { _ in Data() },
            now: { [start] in start.addingTimeInterval(-3600) })
    }

    private func calendarEntry(in chips: [ActionChip]) -> CalendarEntry? {
        chips.lazy.compactMap { chip in
            switch chip {
            case .calendar(let entry), .inCalendar(let entry): entry
            case .copyCode, .track, .checkIn, .directions: nil
            }
        }.first
    }

    @Test func theChipShowsTheEventInTheCalendarOnceItsAdded() async throws {
        let (added, adding) = AsyncThrowingStream.makeStream(of: [AddedEvent].self)
        adding.yield([])
        let model = model(added: added)
        let observing = Task { await model.observe() }
        while calendarEntry(in: model.actionChips) == nil { await Task.yield() }
        let entry = try #require(calendarEntry(in: model.actionChips))
        #expect(model.actionChips == [.calendar(entry)])

        adding.yield([AddedEvent(entry)])
        while model.actionChips == [.calendar(entry)] { await Task.yield() }
        #expect(model.actionChips == [.inCalendar(entry)])
        observing.cancel()
        adding.finish()
        await observing.value
    }
}

/// What a conversation's chips are worked out from, as the messages, the model and the added events each change.
@MainActor
struct ChipReadingTests {
    let now = Date(timeIntervalSince1970: 1_900_000_000)
    var tuesday: Date { now.addingTimeInterval(86_400) }

    func found(_ times: [Date]) -> [ActionChips.Found] {
        [
            ActionChips.Found(
                markup: ReservationMarkup(), detected: times.map { .time(MentionedTime(start: $0, excerpt: "")) },
                subject: "Coffee", origin: .personal, date: now)
        ]
    }

    var coffee: CalendarEntry {
        CalendarEntry(
            source: .mentioned, title: "Coffee", start: tuesday, end: nil, isAllDay: false, timeZone: nil,
            location: nil)
    }

    @Test func theModelsEventStaysWhileItsTimeIsStillNamed() {
        var reading = ChipReading()
        reading.read(found([tuesday]))
        let changed = reading.read(mentioned: coffee)
        #expect(changed)
        reading.read(found([tuesday]))
        #expect(reading.chips(now: now) == [.calendar(coffee)], "a body loading doesn't blink it away")
        let again = reading.read(mentioned: coffee)
        #expect(!again, "the same event again changes nothing")
        reading.read(found([]))
        #expect(reading.chips(now: now).isEmpty)
    }

    @Test func anAddedEventShowsAsInTheCalendar() {
        var reading = ChipReading()
        reading.read(found([tuesday]))
        _ = reading.read(mentioned: coffee)
        reading.added = [AddedEvent(coffee)]
        #expect(reading.chips(now: now) == [.inCalendar(coffee)])
    }
}
