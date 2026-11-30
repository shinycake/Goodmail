import Foundation

/// Checks on what the data detectors read from a message's words.
enum DetectedTime {
    /// `start` as the words write it. The detectors can read a day right and its time wrong, as they read Hebrew's
    /// "ב־19:30" as 18:00 or 19:00, so when the words write a clock time `start` isn't, the time becomes the written one
    /// on the same day. Any written time that agrees keeps `start`. Only a time that plainly is one moves it: one with a
    /// colon ("19:30") or one after "at" or "ב" ("ב־7.30"), and not the end of a range ("9-10:15"). Other dotted pairs
    /// are as often prices and dates ("12.50", "3.12"), so they only agree. With two times that could move it and none
    /// that agrees there's no telling which is meant, and a wrong time in the calendar is worse than none: `nil`.
    static func checked(_ start: Date, against words: String, in timeZone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let read = calendar.dateComponents([.month, .day, .hour, .minute], from: start)
        guard let readHour = read.hour, let readMinute = read.minute else { return nil }
        let written = WrittenTime.all(in: words).filter { time in
            // A dotted pair naming `start`'s own day and month, either way round, is its date.
            !(time.isDotted
                && [(read.day, read.month), (read.month, read.day)].contains { $0 == time.hour && $1 == time.minute })
        }
        if written.contains(where: { $0.agrees(hour: readHour, minute: readMinute) }) { return start }
        let moving = written.filter(\.moves)
        guard moving.count == 1, let time = moving.first else { return moving.isEmpty ? start : nil }
        return calendar.date(bySettingHour: time.hour(near: readHour), minute: time.minute, second: 0, of: start)
    }

    /// Whether the words the detectors matched name only a clock time ("12:30?", "at 7pm"), with no day: the day would
    /// be the message's own, which in a reply is often wrong ("Thursday" was in an earlier message), and a wrong day in
    /// the calendar is worse than none.
    static func namesOnlyATime(_ matched: String) -> Bool {
        // A time is written in digits; without any, as in Hebrew's spoken hours, this can't tell.
        guard matched.contains(where: \.isNumber) else { return false }
        var rest = matched.lowercased()
        // Only plain times: a dotted pair is as often a date ("5.12"), and digits left over name a day.
        rest.replace(
            /\d{1,2}:\d{2}(\s?(a\.?m\.?|p\.?m\.?))?(?![a-z])|\d{1,2}\s?(a\.?m\.?|p\.?m\.?)(?![a-z])/, with: " ")
        let filler: Set<Substring> = ["at", "around", "about", "by", "from", "ב", "בשעה", "בסביבות", "בערך", "סביב"]
        let words = rest.split { !$0.isLetter && !$0.isNumber }.filter { !filler.contains($0) }
        return words.isEmpty
    }

    /// Whether the detectors read Hebrew's spoken hour as a day of the month: "בשבע" is "at seven", in the feminine
    /// that counts hours, while a day is counted in the masculine ("בשבעה בדצמבר"). The detectors read "ביום שישי
    /// בשבע" as the 7th. `day` is the day of the month they read.
    static func readsAnHourAsADay(_ day: Int, in words: String) -> Bool {
        let hours = /ב[־-]?(אחת עשרה|שתים עשרה|אחת|שתיים|שתים|שלוש|ארבע|חמש|שש|שבע|תשע|עשר)(?![\p{L}])/
        let numbers = [
            "אחת": 1, "שתיים": 2, "שתים": 2, "שלוש": 3, "ארבע": 4, "חמש": 5, "שש": 6, "שבע": 7, "תשע": 9, "עשר": 10,
            "אחת עשרה": 11, "שתים עשרה": 12,
        ]
        return words.matches(of: hours).contains { numbers[String($0.output.1)] == day }
    }

    /// Whether the detectors read a Hebrew number as a weekday. Weekdays are the ordinals ("שני" is Monday and also
    /// "two"), so the detectors read "לשני לילות" ("for two nights") as Monday. A day is named on its own only after
    /// "ביום", "יום" or "ב" ("בשני"); any other prefix joined to the word ("לשני", "השלישי") makes it a number.
    /// `matched` is the detectors' match, `before` the words just before it.
    static func readsANumberAsAWeekday(_ matched: String, after before: Substring) -> Bool {
        let days: Set<String> = ["ראשון", "שני", "שלישי", "רביעי", "חמישי", "שישי"]
        guard days.contains(matched.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        guard let joined = before.last, joined.isLetter else { return false }
        return joined != "ב"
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

/// A clock time the words write, as "19:30", "7.30 pm" or "9am".
private struct WrittenTime {
    enum Meridiem { case am, pm }

    let hour: Int
    let minute: Int
    let meridiem: Meridiem?
    let isDotted: Bool
    /// Whether it can move a time the detectors read: it plainly is the time meant, not a price, a date or a range's end.
    let moves: Bool

    func agrees(hour readHour: Int, minute readMinute: Int) -> Bool {
        guard minute == readMinute else { return false }
        return switch meridiem {
        case .some: hour(near: readHour) == readHour
        case nil: hour == readHour || hour + 12 == readHour
        }
    }

    /// The hour on a 24-hour clock: as its am or pm says, or else in the afternoon when the detectors read one.
    func hour(near readHour: Int) -> Int {
        switch meridiem {
        case .am: hour % 12
        case .pm: hour % 12 + 12
        case nil: hour < 12 && readHour >= 12 ? hour + 12 : hour
        }
    }

    static func all(in words: String) -> [WrittenTime] {
        let lowered = words.lowercased()
        let clock = /(\d{1,2})([:.])(\d{2})(?![\d]|[.\/]\d)\s?(a\.?m\.?|p\.?m\.?)?/
        let bare = /(\d{1,2})\s?(a\.?m\.?|p\.?m\.?)(?![a-z])/
        var found: [WrittenTime] = []
        for match in lowered.matches(of: clock) {
            let before = lowered[..<match.range.lowerBound]
            guard !(before.last.map(isPartOfNumber) ?? false), let hour = Int(match.output.1),
                let minute = Int(match.output.3),
                hour < 24, minute < 60
            else { continue }
            let meridiem = match.output.4.map(Self.meridiem)
            if meridiem != nil, !(1...12).contains(hour) { continue }
            let isDotted = match.output.2 == "."
            let lead = Lead(before)
            guard lead != .currency else { continue }
            found.append(
                WrittenTime(
                    hour: hour, minute: minute, meridiem: meridiem, isDotted: isDotted,
                    moves: lead == .cue || (lead == .none && !isDotted)))
        }
        for match in lowered.matches(of: bare) {
            guard !(lowered[..<match.range.lowerBound].last.map(isPartOfNumber) ?? false),
                let hour = Int(match.output.1),
                (1...12).contains(hour)
            else { continue }
            found.append(
                WrittenTime(
                    hour: hour, minute: 0, meridiem: Self.meridiem(match.output.2), isDotted: false, moves: false))
        }
        return found
    }

    private static func meridiem(_ suffix: Substring) -> Meridiem { suffix.hasPrefix("a") ? .am : .pm }

    private static func isPartOfNumber(_ character: Character) -> Bool {
        character.isNumber || character == "." || character == "/" || character == ":"
    }

    /// What comes just before a written time.
    private enum Lead {
        /// "at", "@", "ב", "בשעה": the time meant.
        case cue
        /// A dash, "to" or "עד": the end of a range, which only agrees.
        case rangeEnd
        /// A currency sign: a price, not a time.
        case currency
        case none

        init(_ before: Substring) {
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            let maqaf: Set<Character> = ["־", "-"]
            if let last = trimmed.last, "$€£₪¥".contains(last) {
                self = .currency
            } else if trimmed.hasSuffix(" at") || trimmed == "at" || trimmed.hasSuffix("@")
                || trimmed.hasSuffix("בשעה") || Self.isHebrewAt(trimmed, maqaf: maqaf)
            {
                self = .cue
            } else if let last = trimmed.last,
                "-–—".contains(last) || trimmed.hasSuffix(" to")
                    || trimmed.hasSuffix(" until") || trimmed.hasSuffix("עד")
            {
                self = .rangeEnd
            } else {
                self = .none
            }
        }

        /// "ב" on its own before the time, with or without a maqaf: "ב־19:30", "ב-19:30", "ב19:30".
        private static func isHebrewAt(_ text: String, maqaf: Set<Character>) -> Bool {
            var rest = Substring(text)
            if let last = rest.last, maqaf.contains(last) { rest = rest.dropLast() }
            guard rest.last == "ב" else { return false }
            let previous = rest.dropLast().last
            return previous.map { !$0.isLetter } ?? true
        }
    }
}
