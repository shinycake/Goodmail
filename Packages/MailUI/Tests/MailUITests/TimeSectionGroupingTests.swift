import Foundation
import Testing

@testable import MailUI

/// Grouping a whole mailbox into its time sections, as Select All and a filter turned off do with every thread.
struct TimeSectionGroupingTests {
    /// New York keeps daylight saving time, so some of its days are 23 or 25 hours long.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = 1
        return calendar
    }()

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    /// `count` dates, newest first, from two hours after `now` back in uneven steps of up to `minutes`.
    private static func mailbox(of count: Int, before now: Date, apartAtMost minutes: Int) -> [Date] {
        var date = now.addingTimeInterval(2 * 3600)
        return (0..<count).map { index in
            defer { date.addTimeInterval(-TimeInterval(60 * (1 + (index * 7919) % minutes))) }
            return date
        }
    }

    /// The sections one thread at a time, which grouping must match.
    private static func oneByOne(_ dates: [Date], now: Date) -> [TimeSection] {
        dates.map { TimeSection.section(for: $0, now: now, calendar: calendar) }
    }

    @Test(arguments: [
        date(2026, 10, 21, 15),
        // A Sunday, the week's first day, and a month's first day.
        date(2026, 11, 1, 9),
        // The night the clocks go back, and the morning after they go forward.
        date(2026, 11, 1, 1),
        date(2026, 3, 8, 8),
        date(2026, 1, 1, 0),
        date(2026, 12, 31, 23),
    ])
    func aLongMailboxGroupsAsItWouldOneThreadAtATime(now: Date) {
        let dates = Self.mailbox(of: 5_000, before: now, apartAtMost: 2_000)
        let groups = TimeSection.group(dates, by: \.self, now: now, calendar: Self.calendar)
        #expect(groups.flatMap(\.items) == dates)
        #expect(groups.flatMap { group in group.items.map { _ in group.section } } == Self.oneByOne(dates, now: now))
        #expect(Set(groups.map(\.section)).count == groups.count, "each section shows once")
    }

    @Test func aMailboxOfOneSectionIsOneGroup() {
        let now = Self.date(2026, 10, 21, 15)
        let dates = (0..<100).map { now.addingTimeInterval(-TimeInterval($0)) }
        let groups = TimeSection.group(dates, by: \.self, now: now, calendar: Self.calendar)
        #expect(groups.map(\.section) == [.thisAfternoon])
        #expect(groups.first?.items == dates)
    }

    @Test func noThreadsMakeNoGroups() {
        let groups = TimeSection.group([Date](), by: \.self, now: .now, calendar: Self.calendar)
        #expect(groups.isEmpty)
    }

    /// The calendar is asked about a thread's day a few times for each section rather than for each thread, which took
    /// most of the time grouping 50,000 threads did.
    @Test func groupingAWholeMailboxAsksAboutFewOfItsThreads() {
        let now = Self.date(2026, 10, 21, 15)
        let dates = Self.mailbox(of: 50_000, before: now, apartAtMost: 30)
        var asked = 0
        let groups = TimeSection.group(
            dates,
            by: {
                asked += 1
                return $0
            }, now: now, calendar: Self.calendar)
        #expect(groups.reduce(0) { $0 + $1.items.count } == dates.count)
        #expect(asked < dates.count / 10)
    }
}
