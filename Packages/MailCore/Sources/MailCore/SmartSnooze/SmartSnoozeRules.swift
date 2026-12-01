public import Foundation

/// Turns a reading of an email into snooze times, here and now rather than in a model: Apple advises keeping date
/// arithmetic out of it, and a reading made earlier then still gives the right times when a menu opens.
public enum SmartSnoozeRules {
    /// The most times offered, so they lead the menu without crowding the usual ones.
    public static let most = 2
    /// The hour mornings start, the same as the usual snooze times'.
    static let morning = 8
    /// A date closer than this is snoozed until a couple of hours before it rather than the day before.
    static let soon: TimeInterval = 36 * 3600
    static let hoursBefore: TimeInterval = 2 * 3600
    static let hourAfter: TimeInterval = 3600
    /// From this hour to the morning, a time after something is put off to the morning: nobody wants their mail
    /// back at midnight.
    static let lateNight = 22
    /// Times closer than this are hardly a snooze, and further than this are more likely a misreading.
    static let nearest: TimeInterval = 30 * 60
    static let furthest: TimeInterval = 365 * 24 * 3600
    /// A time this close to one already offered adds nothing.
    static let apart: TimeInterval = 3600

    /// The times for `reading` at `now`, soonest first: the picks it wants most whose times are still ahead and
    /// not within an hour of `fixed` (the usual times the menu offers) or of each other. A pick whose best time is
    /// taken falls back to its next: the morning before Wednesday evening's concert is Tomorrow on a Monday, which
    /// the menu already offers, so it comes back a couple of hours before instead, and a whole day's morning before
    /// falls back to that day's own morning.
    public static func choices(
        from reading: SnoozeReading, avoiding fixed: [Date], at now: Date, calendar: Calendar = .current
    ) -> [SmartSnoozeChoice] {
        var taken = fixed
        var choices: [SmartSnoozeChoice] = []
        for pick in reading.picks where choices.count < most {
            guard reading.candidates.indices.contains(pick.candidate) else { continue }
            let candidate = reading.candidates[pick.candidate]
            let free = times(for: pick.moment, of: candidate, at: now, calendar: calendar).first { date, _ in
                date.timeIntervalSince(now) >= nearest && date.timeIntervalSince(now) <= furthest
                    && !taken.contains { abs($0.timeIntervalSince(date)) < apart }
            }
            guard let (date, relation) = free else { continue }
            taken.append(date)
            choices.append(
                SmartSnoozeChoice(
                    date: date, relation: relation, event: candidate.start, kind: pick.kind, name: pick.name))
        }
        return choices.sorted { $0.date < $1.date }
    }

    private typealias Relation = SmartSnoozeChoice.Relation

    /// The times `moment` may mean for `candidate`, best first.
    private static func times(
        for moment: SnoozePick.Moment, of candidate: SnoozeCandidate, at now: Date, calendar: Calendar
    ) -> [(Date, Relation)] {
        let start = candidate.start
        switch moment {
        case .before:
            let dayBefore = morning(of: start, days: -1, calendar: calendar).map { [($0, Relation.dayBefore)] } ?? []
            if candidate.isAllDay {
                // A whole day has no hours before it: the morning of the day itself comes next.
                return dayBefore + (morning(of: start, days: 0, calendar: calendar).map { [($0, .at)] } ?? [])
            }
            let hoursAhead = (start.addingTimeInterval(-hoursBefore), Relation.hoursBefore)
            return start.timeIntervalSince(now) >= soon ? dayBefore + [hoursAhead] : [hoursAhead]
        case .at:
            if candidate.isAllDay { return morning(of: start, days: 0, calendar: calendar).map { [($0, .at)] } ?? [] }
            return [(start, .at)]
        case .after:
            if candidate.isAllDay {
                return morning(of: lastDay(of: candidate, calendar: calendar), days: 1, calendar: calendar)
                    .map { [($0, .dayAfter)] } ?? []
            }
            let after = (candidate.end ?? start).addingTimeInterval(hourAfter)
            let hour = calendar.component(.hour, from: after)
            guard hour >= lateNight || hour < morning else { return [(after, .after)] }
            return morning(of: after, days: hour < morning ? 0 : 1, calendar: calendar).map { [($0, .dayAfter)] } ?? []
        }
    }

    /// The morning `days` days from `date`'s day, kept to the reader's calendar across daylight saving changes.
    private static func morning(of date: Date, days: Int, calendar: Calendar) -> Date? {
        calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: date)).flatMap {
            calendar.date(bySettingHour: morning, minute: 0, second: 0, of: $0)
        }
    }

    /// The last day an all-day date covers. Its end is the start of the day after, as calendars keep it.
    private static func lastDay(of candidate: SnoozeCandidate, calendar: Calendar) -> Date {
        guard let end = candidate.end, end > candidate.start else { return candidate.start }
        return calendar.startOfDay(for: end.addingTimeInterval(-1))
    }
}
