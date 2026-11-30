import Foundation
import MailCore

extension SmartSnoozeChoice {
    /// What the time is for: "Day before flight to Rome" with a name the model gave, "Day before the trip" with only
    /// its kind, "Day before Thu, Dec 3" with only the date. Each subject is a definite noun phrase, so the frames
    /// read right in Hebrew as in English.
    var title: String {
        let subject = name ?? kind?.subject ?? eventDate
        return switch relation {
        case .dayBefore:
            String(
                localized: "Day before \(subject)", table: "SmartSnooze", bundle: .module,
                comment: "Suggested snooze time the morning before something in the email, such as a flight")
        case .hoursBefore:
            String(
                localized: "Before \(subject)", table: "SmartSnooze", bundle: .module,
                comment: "Suggested snooze time a couple of hours before something in the email, such as a meeting")
        case .at:
            String(
                localized: "At the start of \(subject)", table: "SmartSnooze", bundle: .module,
                comment: "Suggested snooze time when something in the email starts")
        case .after:
            String(
                localized: "After \(subject)", table: "SmartSnooze", bundle: .module,
                comment: "Suggested snooze time an hour after something in the email ends")
        case .dayAfter:
            String(
                localized: "Morning after \(subject)", table: "SmartSnooze", bundle: .module,
                comment: "Suggested snooze time the morning after an all-day date in the email")
        }
    }

    /// The title with when the time is, for a sheet, which has no subtitles: "Before the event, Wed 18:30", or the time
    /// alone today, as the usual times read.
    var sheetTitle: String {
        let time =
            Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        return String(
            localized: "\(title), \(time)", table: "SmartSnooze", bundle: .module,
            comment: "Suggested snooze time in a sheet: what it is for, then when, such as Before the event, Wed 18:30")
    }

    /// The date in the email, for a time without a name or kind: the weekday and day, or for a couple of hours before,
    /// the time, after its weekday in the coming week or its date beyond, unless it is today.
    private var eventDate: String {
        switch relation {
        case .hoursBefore where Calendar.current.isDateInToday(event):
            event.formatted(date: .omitted, time: .shortened)
        case .hoursBefore where event.timeIntervalSinceNow < 6 * 24 * 3600:
            event.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        case .hoursBefore:
            event.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        case .dayBefore, .at, .after, .dayAfter:
            event.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
    }
}

extension SnoozePick.Kind {
    /// The kind as the subject of a title, for a time whose model wrote no name in the app's language.
    var subject: String {
        switch self {
        case .travel:
            String(
                localized: "the trip", table: "SmartSnooze", bundle: .module,
                comment: "Subject of a suggested snooze time: travel in the email")
        case .meeting:
            String(
                localized: "the meeting", table: "SmartSnooze", bundle: .module,
                comment: "Subject of a suggested snooze time: a meeting in the email")
        case .appointment:
            String(
                localized: "the appointment", table: "SmartSnooze", bundle: .module,
                comment: "Subject of a suggested snooze time: an appointment in the email")
        case .deadline:
            String(
                localized: "the deadline", table: "SmartSnooze", bundle: .module,
                comment: "Subject of a suggested snooze time: a deadline in the email")
        case .delivery:
            String(
                localized: "the delivery", table: "SmartSnooze", bundle: .module,
                comment: "Subject of a suggested snooze time: a delivery in the email")
        case .event:
            String(
                localized: "the event", table: "SmartSnooze", bundle: .module,
                comment: "Subject of a suggested snooze time: an event in the email")
        }
    }
}
