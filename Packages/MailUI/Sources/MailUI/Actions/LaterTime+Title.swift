public import Foundation
import MailCore

/// When a finished message goes: once the undo window closes, or at a time the writer picked.
public enum SendTime: Equatable, Sendable {
    case now
    case at(Date)
}

extension LaterTime {
    var title: String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return switch self {
        case .thisEvening:
            String(
                localized: "This Evening, \(time)", table: "Actions", bundle: .module,
                comment: "Later choice: this evening, with the time")
        case .tonight:
            String(
                localized: "Tonight, \(time)", table: "Actions", bundle: .module,
                comment: "Later choice: tonight, with the time")
        case .tomorrowMorning:
            String(
                localized: "Tomorrow, \(time)", table: "Actions", bundle: .module,
                comment: "Later choice: tomorrow morning, with the time")
        case .thisWeekend, .nextWeek:
            String(
                localized: "\(date.formatted(.dateTime.weekday(.wide))), \(time)", table: "Actions", bundle: .module,
                comment: "Later choice: a morning on another day, as weekday and time")
        }
    }

    var symbol: String {
        switch self {
        case .thisEvening, .tonight: "moon"
        case .tomorrowMorning: "sunrise"
        case .thisWeekend: "sofa"
        case .nextWeek: "briefcase"
        }
    }
}

/// How a later time reads, for a scheduled message or a snoozed thread: "Today at 9:00 PM" and "Tomorrow at
/// 8:00 AM" by name, then the weekday and date, with the year only when it isn't this one: "Wed, Dec 2, 6:30 PM".
enum ScheduledTime {
    static func text(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let nearby = [-1, 0, 1].contains {
            calendar.date(byAdding: .day, value: $0, to: now).map { calendar.isDate(date, inSameDayAs: $0) } ?? false
        }
        if nearby {
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            formatter.doesRelativeDateFormatting = true
        } else if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            formatter.setLocalizedDateFormatFromTemplate("EEEMMMdjmm")
        } else {
            formatter.setLocalizedDateFormatFromTemplate("EEEMMMdyjmm")
        }
        return formatter.string(from: date)
    }
}
