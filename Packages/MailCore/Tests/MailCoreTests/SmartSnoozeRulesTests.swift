import Foundation
import MailCore
import Testing

/// Smart snooze turns the dates in an email into times worth coming back at, worked out when the menu opens.
struct SmartSnoozeRulesTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Chicago")!
        return calendar
    }

    /// November 2026: the 30th is a Monday.
    private func date(_ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0, year: Int = 2026) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private var now: Date { date(11, 30, 10) }

    private func choices(
        _ candidates: [SnoozeCandidate], _ picks: [SnoozePick], avoiding fixed: [Date] = [], at now: Date? = nil
    ) -> [SmartSnoozeChoice] {
        SmartSnoozeRules.choices(
            from: SnoozeReading(candidates: candidates, picks: picks, source: .onDevice), avoiding: fixed,
            at: now ?? self.now, calendar: calendar)
    }

    private func event(_ start: Date, end: Date? = nil, allDay: Bool = false) -> SnoozeCandidate {
        SnoozeCandidate(start: start, end: end, isAllDay: allDay, excerpt: "")
    }

    @Test func aDateDaysAwayComesBackTheMorningBefore() {
        let flight = event(date(12, 3, 14, 30))
        let pick = SnoozePick(candidate: 0, moment: .before, kind: .travel, name: "flight to Rome")
        #expect(
            choices([flight], [pick]) == [
                SmartSnoozeChoice(
                    date: date(12, 2, 8), relation: .dayBefore, event: date(12, 3, 14, 30), kind: .travel,
                    name: "flight to Rome")
            ])
    }

    @Test func aDateLaterTodayComesBackTwoHoursBefore() {
        let meeting = event(date(11, 30, 16))
        let result = choices([meeting], [SnoozePick(candidate: 0, moment: .before)])
        #expect(result.map(\.date) == [date(11, 30, 14)])
        #expect(result.map(\.relation) == [.hoursBefore])
    }

    @Test func anAllDayDateComesBackTheMorningBeforeOrItsOwnMorningOnceThatHasPassed() {
        let holiday = event(date(12, 1, 0), end: date(12, 2, 0), allDay: true)
        let result = choices([holiday], [SnoozePick(candidate: 0, moment: .before)])
        // This morning at 8 has passed, so the holiday's own morning.
        #expect(result.map(\.date) == [date(12, 1, 8)])
        #expect(result.map(\.relation) == [.at])
        let later = choices([event(date(12, 4, 0), allDay: true)], [SnoozePick(candidate: 0, moment: .before)])
        #expect(later.map(\.date) == [date(12, 3, 8)])
    }

    @Test func atComesBackWhenItStartsOrTheMorningOfAnAllDayDate() {
        let sale = event(date(12, 4, 9))
        let day = event(date(12, 5, 0), allDay: true)
        let result = choices(
            [sale, day], [SnoozePick(candidate: 0, moment: .at), SnoozePick(candidate: 1, moment: .at)])
        #expect(result.map(\.date) == [date(12, 4, 9), date(12, 5, 8)])
        #expect(result.map(\.relation) == [.at, .at])
    }

    @Test func afterComesBackAnHourAfterTheEndOrTheMorningAfterTheLastDay() {
        let review = event(date(12, 1, 14), end: date(12, 1, 15))
        let call = event(date(12, 2, 11))
        let conference = event(date(12, 7, 0), end: date(12, 10, 0), allDay: true)
        let result = choices(
            [review, call, conference],
            [
                SnoozePick(candidate: 0, moment: .after), SnoozePick(candidate: 1, moment: .after),
            ])
        #expect(result.map(\.date) == [date(12, 1, 16), date(12, 2, 12)])
        #expect(result.map(\.relation) == [.after, .after])
        let multiDay = choices([conference], [SnoozePick(candidate: 0, moment: .after)])
        #expect(multiDay.map(\.date) == [date(12, 10, 8)])
        #expect(multiDay.map(\.relation) == [.dayAfter])
    }

    @Test(arguments: [
        (22, 30),  // an hour after the end is past 22:00
        (23, 0),  // an hour after the end is midnight
        (2, 0),  // ends after midnight, so its own day's morning
    ])
    func afterSomethingThatEndsLateComesBackTheNextMorning(hour: Int, minute: Int) {
        let start = date(12, 1, 19)
        let end = hour < 12 ? date(12, 2, hour, minute) : date(12, 1, hour, minute)
        let festival = event(start, end: end)
        let result = choices([festival], [SnoozePick(candidate: 0, moment: .after)])
        #expect(result.map(\.date) == [date(12, 2, 8)])
        #expect(result.map(\.relation) == [.dayAfter])
    }

    @Test(arguments: [
        (11, 29, 9),  // yesterday
        (11, 30, 10),  // now
        (11, 30, 10),  // within the half hour, as an `at` pick below
    ])
    func timesThatAreGoneOrTooCloseAreLeftOut(month: Int, day: Int, hour: Int) {
        let soon = event(date(month, day, hour, 20))
        #expect(choices([soon], [SnoozePick(candidate: 0, moment: .at)]).isEmpty)
    }

    @Test func aDateOverAYearAwayIsLeftOut() {
        let far = event(date(12, 2, 9, year: 2027))
        #expect(choices([far], [SnoozePick(candidate: 0, moment: .at)]).isEmpty)
    }

    @Test func aTimeWithinAnHourOfAUsualOneOrAnotherIsLeftOut() {
        let first = event(date(12, 1, 18, 30))
        let second = event(date(12, 1, 19))
        let third = event(date(12, 1, 9))
        let picks = [0, 1, 2].map { SnoozePick(candidate: $0, moment: .at) }
        // Tomorrow 8 AM is a usual time, so 9 AM is too close; 7 PM is too close to 6:30 PM.
        let result = choices([first, second, third], picks, avoiding: [date(12, 1, 8, 30)])
        #expect(result.map(\.date) == [date(12, 1, 18, 30)])
    }

    @Test func theMorningBeforeThatIsAlreadyAUsualTimeFallsBackToHoursBefore() {
        // On Monday at noon, Tomorrow is Tuesday at 8 AM: the morning before Wednesday evening's concert.
        let concert = event(date(12, 2, 20, 30), end: date(12, 2, 23))
        let pick = SnoozePick(candidate: 0, moment: .before, kind: .event)
        let result = choices([concert], [pick], avoiding: [date(12, 1, 8)], at: date(11, 30, 12))
        #expect(result.map(\.date) == [date(12, 2, 18, 30)])
        #expect(result.map(\.relation) == [.hoursBefore])
    }

    @Test func anAllDayDatesMorningBeforeThatIsTakenFallsBackToItsOwnMorning() {
        let due = event(date(12, 2, 0), end: date(12, 3, 0), allDay: true)
        let result = choices(
            [due], [SnoozePick(candidate: 0, moment: .before)], avoiding: [date(12, 1, 8)], at: date(11, 30, 12))
        #expect(result.map(\.date) == [date(12, 2, 8)])
        #expect(result.map(\.relation) == [.at])
    }

    @Test func aMorningBeforeThatHasPassedFallsBackToHoursBefore() {
        // Exactly 36 hours ahead, so the morning before is the pick's first time, but this morning at 8 has gone.
        let late = event(date(12, 1, 23, 59))
        let result = choices([late], [SnoozePick(candidate: 0, moment: .before)], at: date(11, 30, 11, 59))
        #expect(result.map(\.date) == [date(12, 1, 21, 59)])
        #expect(result.map(\.relation) == [.hoursBefore])
    }

    @Test func aPickWhoseEveryTimeIsTakenIsLeftOut() {
        let concert = event(date(12, 2, 20, 30))
        let result = choices(
            [concert], [SnoozePick(candidate: 0, moment: .before)], avoiding: [date(12, 1, 8), date(12, 2, 18)],
            at: date(11, 30, 12))
        #expect(result.isEmpty)
    }

    @Test func aFallenBackPickStillCountsTowardTheMost() {
        let concert = event(date(12, 2, 20, 30))
        let others = [event(date(12, 9, 9)), event(date(12, 10, 9))]
        let picks = [
            SnoozePick(candidate: 0, moment: .before), SnoozePick(candidate: 1, moment: .at),
            SnoozePick(candidate: 2, moment: .at),
        ]
        let result = choices([concert] + others, picks, avoiding: [date(12, 1, 8)], at: date(11, 30, 12))
        #expect(result.map(\.date) == [date(12, 2, 18, 30), date(12, 9, 9)])
    }

    @Test func atMostTwoAreOfferedInTheOrderPickedThenShownSoonestFirst() {
        let candidates = [event(date(12, 9, 9)), event(date(12, 3, 9)), event(date(12, 5, 9))]
        let picks = [0, 1, 2].map { SnoozePick(candidate: $0, moment: .at) }
        #expect(choices(candidates, picks).map(\.date) == [date(12, 3, 9), date(12, 9, 9)])
    }

    @Test func aPickOfADateThatIsNotThereIsIgnored() {
        let result = choices(
            [event(date(12, 3, 9))], [SnoozePick(candidate: 4, moment: .at), SnoozePick(candidate: 0, moment: .at)])
        #expect(result.map(\.date) == [date(12, 3, 9)])
    }

    @Test func theMorningBeforeKeepsToTheClockAcrossDaylightSaving() {
        // Clocks go forward on Sunday, March 14, 2027.
        let monday = event(date(3, 15, 10, year: 2027))
        let result = choices([monday], [SnoozePick(candidate: 0, moment: .before)], at: date(3, 11, 10, year: 2027))
        #expect(result.map(\.date) == [date(3, 14, 8, year: 2027)])
    }

    @Test func withoutAModelEachDateComesBackBeforeItSoonestFirst() {
        let reading = SnoozeReading.detected([event(date(12, 9, 9)), event(date(12, 3, 9))])
        #expect(reading.source == .detectorOnly)
        #expect(
            reading.picks == [SnoozePick(candidate: 1, moment: .before), SnoozePick(candidate: 0, moment: .before)])
    }
}
