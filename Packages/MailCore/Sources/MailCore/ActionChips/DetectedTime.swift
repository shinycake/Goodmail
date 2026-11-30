import Foundation

/// Checks on what the data detectors read from a message's words.
enum DetectedTime {
    /// `start` as the words write it. The detectors can read a day right and its time wrong, as they read Hebrew's
    /// "ב־19:30" as 18:00 or 19:00, so when the words write one clock time ("19:30", "7.30") and `start` isn't it, the
    /// time becomes the written one on the same day, in the afternoon when the detectors read one. With several clock
    /// times none of which agrees there's no telling which is meant, and a wrong time in the calendar is worse than
    /// none: `nil`. Words that write no clock time, as "Thursday at 4 PM", leave `start` as it is.
    ///
    /// A date written with dots, as "5.12" or "5.12.2026", isn't a time: a pair that's part of a longer run of dotted
    /// or slashed numbers, or that names `start`'s own day and month, is left out.
    static func checked(_ start: Date, against words: String, in timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = calendar.dateComponents([.day, .month], from: start)
        let pattern = /(?:^|[^\d.\/])(\d{1,2})([:.])(\d{2})(?![\d]|[.\/]\d)/
        let written = words.matches(of: pattern).compactMap { match -> (Int, Int)? in
            guard let hour = Int(match.output.1), let minute = Int(match.output.3), hour < 24, minute < 60 else {
                return nil
            }
            if match.output.2 == ".", hour == day.day, minute == day.month { return nil }
            return (hour, minute)
        }
        guard !written.isEmpty else { return start }
        let read = calendar.dateComponents([.hour, .minute], from: start)
        guard let readHour = read.hour, let readMinute = read.minute else { return nil }
        if written.contains(where: { $0.1 == readMinute && ($0.0 == readHour || $0.0 + 12 == readHour) }) {
            return start
        }
        guard written.count == 1, let (hour, minute) = written.first else { return nil }
        let afternoon = hour < 12 && readHour >= 12
        return calendar.date(
            bySettingHour: afternoon ? hour + 12 : hour, minute: minute, second: 0, of: start)
    }

    /// Whether most of the letters are Hebrew, so the detectors read the words as Hebrew.
    static func isMostlyHebrew(_ text: String) -> Bool {
        var hebrew = 0
        var other = 0
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            if (0x0590...0x05FF).contains(scalar.value) { hebrew += 1 } else { other += 1 }
        }
        return hebrew > other
    }
}
