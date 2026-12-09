import Foundation
import Synchronization
import Testing

@testable import MailCore

/// The calendar chip for a time a message's words name: offered only when the model, or without one the words
/// themselves, say it is the reader's event.
struct MentionedEventsTests {
    let now = ISO8601DateFormatter().date(from: "2027-03-10T12:00:00Z")!
    var tuesday: Date { ISO8601DateFormatter().date(from: "2027-03-16T15:00:00Z")! }
    var friday: Date { ISO8601DateFormatter().date(from: "2027-03-19T09:00:00Z")! }

    /// Answers every email the same way, and remembers what it was asked.
    final class Reader: EventReader {
        let reading: EventReading
        private let asked = Mutex<[EventEmail]>([])
        var askedCount: Int { asked.withLock(\.count) }

        init(_ reading: EventReading) {
            self.reading = reading
        }

        func events(in email: EventEmail) async -> EventReading {
            asked.withLock { $0.append(email) }
            return reading
        }
    }

    func found(_ times: [MentionedTime], subject: String = "Re: Plans", origin: MessageOrigin = .personal)
        -> ActionChips.Found
    {
        ActionChips.Found(
            markup: ReservationMarkup(), detected: times.map(DetectedItem.time), subject: subject, sender: "Maya",
            text: times.map(\.excerpt).joined(separator: "\n"), origin: origin, date: now)
    }

    func entry(_ found: [ActionChips.Found], reader: (any EventReader)?) async -> CalendarEntry? {
        await ActionChips.mentioned(in: found, reader: reader, now: now)
    }

    @Test func theModelsEventIsOfferedUnderItsName() async {
        let times = [
            MentionedTime(start: tuesday, excerpt: "Your order arrives Tuesday."),
            MentionedTime(start: friday, excerpt: "Dinner at Lilia on Friday at 9?"),
        ]
        let reader = Reader(.read([NamedEvent(time: 1, title: "Dinner at Lilia")]))
        let entry = await entry([found(times)], reader: reader)
        #expect(entry?.title == "Dinner at Lilia")
        #expect(entry?.start == friday)
    }

    @Test func anUnnamedEventIsTitledByTheSubject() async {
        let reader = Reader(.read([NamedEvent(time: 0, title: nil)]))
        let entry = await entry([found([MentionedTime(start: tuesday, excerpt: "Tuesday?")])], reader: reader)
        #expect(entry?.title == "Plans")
    }

    @Test func aNameInAnotherScriptThanTheEmailsGivesWayToTheSubject() async {
        let reader = Reader(.read([NamedEvent(time: 0, title: "Meeting")]))
        let times = [MentionedTime(start: tuesday, excerpt: "נפגש ביום שלישי ב-15:00 במשרד")]
        let entry = await entry([found(times, subject: "פגישה")], reader: reader)
        #expect(entry?.title == "פגישה")
    }

    @Test func whenTheModelFindsNoEventNoneIsOfferedWhateverTheWordsSay() async {
        let times = [MentionedTime(start: tuesday, excerpt: "Meeting on Tuesday at 3pm")]
        #expect(await entry([found(times)], reader: Reader(.read([]))) == nil)
    }

    @Test func withoutAModelTheWordsDecide() async {
        let times = [
            MentionedTime(start: tuesday, excerpt: "I'll look at it on Tuesday"),
            MentionedTime(start: friday, excerpt: "Let's meet on Friday at 11"),
        ]
        #expect(await entry([found(times)], reader: Reader(.unread))?.start == friday)
        #expect(await entry([found(times)], reader: nil)?.start == friday)
    }

    @Test func mailingListsAndPastTimesAreNeverAsked() async {
        let reader = Reader(.read([NamedEvent(time: 0, title: "Sale")]))
        let past = MentionedTime(start: now.addingTimeInterval(-3600), excerpt: "Meeting an hour ago")
        let entry = await entry(
            [found([MentionedTime(start: tuesday, excerpt: "Party Tuesday")], origin: .bulk), found([past])],
            reader: reader)
        #expect(entry == nil)
        #expect(reader.askedCount == 0)
    }

    @Test func atMostTheNewestTwoMessagesWithTimesAreRead() async {
        let reader = Reader(.read([]))
        let message = found([MentionedTime(start: tuesday, excerpt: "Tuesday")])
        _ = await entry([found([]), message, message, message], reader: reader)
        #expect(reader.askedCount == MentionedEvents.readMessages)
    }

    @Test func aBookingLeavesNoRoomForAMentionedTime() async {
        let reader = Reader(.read([NamedEvent(time: 0, title: "Coffee")]))
        let show = Booking(
            kind: .event, name: "Show", start: MarkupDate("2027-04-01T20:00:00Z", readerTimeZone: .gmt)!)
        let message = ActionChips.Found(
            markup: ReservationMarkup(bookings: [show]),
            detected: [.time(MentionedTime(start: tuesday, excerpt: "Coffee Tuesday"))], subject: "Hi",
            origin: .personal, date: now)
        #expect(await entry([message], reader: reader) == nil)
        #expect(reader.askedCount == 0)
    }

    /// A booking service's confirmation carries an unsubscribe link like a mailing list's; its subject says it's the
    /// reader's, and without a model the rules read it.
    @Test func aBookingConfirmationsTimeIsOffered() async {
        let thursday = MentionedTime(start: tuesday, excerpt: "Thursday, December 10, 2026 10:30 am")
        let subject = "Appointment Confirmation for Bun"
        let message = ActionChips.Found(
            markup: ReservationMarkup(), detected: [.time(thursday)], subject: subject, sender: "Austin Vet Care",
            text: thursday.excerpt, origin: MessageOrigin(subject: subject, hasUnsubscribe: true), date: now)
        #expect(await entry([message], reader: nil)?.start == tuesday)
    }
}

/// The rules for when no model can say: a time counts only when its words name something that happens then.
struct EventCuesTests {
    func isEvent(_ sentence: String, subject: String = "Hello", times: Int = 1) -> Bool {
        EventCues.isEvent(MentionedTime(start: .now, excerpt: sentence), subject: subject, times: times)
    }

    @Test(arguments: [
        "Can we meet on Thursday at 3pm?",
        "Your appointment with Dr. Levi is on December 8 at 10:00 AM.",
        "Dinner at our place Saturday at 8, see you then!",
        "Please submit the report, the deadline is Friday at noon.",
        "Join us for the kickoff on Monday at 10.",
        "Quick call: Tue 3pm?",
        "Can we do a call?",
        "The design review is moved to Wednesday at 3pm in the big room.",
        "נפגש ביום רביעי ב-15:00 במשרד.",
        "הטיסה שלך יוצאת ביום חמישי, 3 בדצמבר, בשעה 14:30.",
        "יש לי תור לרופא שיניים ביום שני ב-9:00",
        "קבעתי תור ביום שני ב-9:00",
        "סגור, נפגש בשלישי ב-10",
        "ארוחת ערב אצלנו בשישי בשמונה",
        "מוזמנים למסיבת יום הולדת ביום שבת בשעה 20:00",
    ])
    func wordsThatNameAnEventCount(excerpt: String) {
        #expect(isEvent(excerpt))
    }

    @Test(arguments: [
        "Your order will arrive Tuesday, December 1.",
        "Our winter sale ends Sunday at midnight!",
        "Your subscription renews on January 5.",
        "I'll take a look at it on Tuesday.",
        "Sounds good, talk Thursday.",
        "Booking confirmed: your package ships Friday.",
        "On Mon, Nov 30, 2026 at 9:00 AM, Maya wrote: dinner?",
        "המשלוח יגיע ביום שלישי.",
        "המבצע בתוקף עד יום ראשון.",
        "אבדוק את זה ביום שלישי.",
        "בתור מנהל אני מאשר עד יום חמישי",
        "I'll reply eventually, by Friday.",
        "I sent you the classic version on Tuesday.",
    ])
    func otherDatesStayOut(excerpt: String) {
        #expect(!isEvent(excerpt))
    }

    @Test func theSubjectNamesTheEventOfAnEmailWithOneTime() {
        #expect(isEvent("Does Thursday at 7 work?", subject: "Re: Dinner"))
        #expect(!isEvent("Does Thursday at 7 work?", subject: "Re: Dinner", times: 2))
        #expect(!isEvent("Arriving Thursday at 7", subject: "Re: Dinner"))
    }

    @Test func aTimeIsReadInItsOwnSentence() {
        let text =
            "This is a reminder of your appointment with Dr. Patel on December 8 at 10:00 AM. "
            + "Please arrive 15 minutes early."
        let time = try! #require(text.range(of: "December 8"))
        let sentence = MentionedTime.sentence(of: text, around: time)
        #expect(sentence == "This is a reminder of your appointment with Dr. Patel on December 8 at 10:00 AM.")
        #expect(EventCues.isEvent(MentionedTime(start: .now, excerpt: text, sentence: sentence), subject: "", times: 1))
    }
}
