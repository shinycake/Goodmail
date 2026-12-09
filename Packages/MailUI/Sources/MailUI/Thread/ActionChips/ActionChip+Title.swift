import Foundation
import MailCore

extension ActionChip {
    /// What the chip says: short, since several share a row.
    var title: String {
        switch self {
        case .copyCode(let code):
            // The code itself, as the Mac's Messages alerts show it, so the reader sees it's the one they're asked for.
            // A code is one run of digits and Latin capitals, which keeps its order in a Hebrew line without marks.
            String(
                localized: "Copy \(code)", table: "ActionChips", bundle: .module,
                comment: "Chip: copies a sign-in code from the message, as 'Copy 482913'")
        case .track:
            String(
                localized: "Track Package", table: "ActionChips", bundle: .module,
                comment: "Chip under a message's subject: opens the carrier's tracking page")
        case .checkIn:
            // The calendar chip beside it names the flight, so two fit on one row on a phone.
            String(
                localized: "Check In", table: "ActionChips", bundle: .module,
                comment: "Chip: opens the airline's, hotel's or host's online check-in page")
        case .calendar(let entry), .inCalendar(let entry):
            // Each part isolated, so a flight's Latin code and a Hebrew date each keep their own order; the Hebrew
            // pattern starts with a right-to-left mark, since isolates alone don't set the line's direction.
            String(
                localized: "\u{2068}\(entry.shortName)\u{2069} · \u{2068}\(entry.when)\u{2069}", table: "ActionChips",
                bundle: .module,
                comment:
                    "Calendar chip: what it is, then when, as 'LY 8 · Thu 09:40'. Keep the invisible marks around each."
            )
        case .directions(let place):
            place.name.map {
                String(
                    localized: "Directions to \u{2068}\($0)\u{2069}", table: "ActionChips", bundle: .module,
                    comment:
                        "Chip: finds the place in Maps; the argument is its name, as a hotel's. Keep the invisible marks around it."
                )
            }
                ?? String(
                    localized: "Directions", table: "ActionChips", bundle: .module,
                    comment: "Chip: finds the booking's address in Maps")
        }
    }

    /// Whether the chip shows something already done rather than offers it: it's drawn plain, so the eye passes over
    /// it to what's still to do.
    var isDone: Bool {
        switch self {
        case .inCalendar: true
        case .copyCode, .track, .checkIn, .calendar, .directions: false
        }
    }

    var symbol: String {
        switch self {
        case .copyCode: "doc.on.doc"
        case .track: "shippingbox"
        case .checkIn: "checkmark.circle"
        case .calendar: "calendar.badge.plus"
        case .inCalendar: "calendar.badge.checkmark"
        case .directions: "map"
        }
    }

    /// VoiceOver says what a tap does, since a calendar chip's title is only what and when.
    var accessibilityLabel: String {
        switch self {
        case .copyCode(let code):
            // Digit by digit, as the reader will type or check it.
            String(
                localized: "Copy Code \(code.map(String.init).joined(separator: " "))", table: "ActionChips",
                bundle: .module,
                comment: "Accessibility label of the chip that copies a sign-in code; the argument is the code")
        case .calendar(let entry):
            String(
                localized: "Add to Calendar: \(entry.title), \(entry.fullWhen)", table: "ActionChips",
                bundle: .module,
                comment: "Accessibility label of a calendar chip; the arguments are the event and its date and time")
        case .inCalendar(let entry):
            String(
                localized: "In Calendar: \(entry.title), \(entry.fullWhen)", table: "ActionChips", bundle: .module,
                comment:
                    "Accessibility label of a calendar chip for an event the reader already added from it; a tap opens Calendar on its day. The arguments are the event and its date and time"
            )
        case .track(let parcel):
            [title, parcel.carrier].compactMap(\.self).joined(separator: ", ")
        case .checkIn(let booking):
            switch booking.kind {
            case .flight(let code):
                String(
                    localized: "Check In for \(code)", table: "ActionChips", bundle: .module,
                    comment: "Accessibility label of the check-in chip; the argument is the flight, as LY 8")
            case .stay, .table, .event, .car, .train, .bus:
                title
            }
        case .directions:
            title
        }
    }

    var accessibilityIdentifier: String {
        switch self {
        case .copyCode: "chip-copy-code"
        case .track: "chip-track"
        case .checkIn: "chip-check-in"
        case .calendar: "chip-calendar"
        case .inCalendar: "chip-in-calendar"
        case .directions: "chip-directions"
        }
    }
}

extension CalendarEntry {
    /// What the event is, in a word or two: the flight, the train, or the booking's name.
    fileprivate var shortName: String {
        switch source {
        case .booking(.flight(let code)): code
        case .booking(.train(let number?)), .booking(.bus(let number?)): number
        case .booking, .mentioned:
            title.count > 24 ? title.prefix(23).trimmingCharacters(in: .whitespaces) + "…" : title
        }
    }

    /// In the time zone it happens in, so a flight shows the departure time on the boarding pass.
    private var style: Date.FormatStyle {
        var style = Date.FormatStyle.dateTime
        style.timeZone = timeZone ?? .autoupdatingCurrent
        return style
    }

    /// "Thu 9:40 AM" in the coming week, "Mar 14, 9:40 AM" after it, or "Mar 14" for a whole day.
    fileprivate var when: String {
        let thisWeek = start.timeIntervalSinceNow < 6 * 24 * 3600
        return switch (isAllDay, thisWeek) {
        case (true, _): start.formatted(style.month(.abbreviated).day())
        case (false, true): start.formatted(style.weekday(.abbreviated).hour().minute())
        case (false, false): start.formatted(style.month(.abbreviated).day().hour().minute())
        }
    }

    fileprivate var fullWhen: String {
        isAllDay
            ? start.formatted(style.weekday(.wide).month(.wide).day())
            : start.formatted(style.weekday(.wide).month(.wide).day().hour().minute())
    }
}
