import Foundation
import Testing

@testable import MailCore

/// A detected time is checked against the clock time its words write.
struct DetectedTimeTests {
    let israel = TimeZone(identifier: "Asia/Jerusalem")!

    func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    @Test(arguments: [
        // Read as 18:00 or 19:00 from "ב־19:30": the written time, on the same day.
        ("2026-12-02T16:00:00Z", "ביום רביעי ב־19:30", "2026-12-02T17:30:00Z"),
        ("2026-12-02T17:00:00Z", "ביום רביעי ב־19:30", "2026-12-02T17:30:00Z"),
        // Agrees, in 24-hour or 12-hour form.
        ("2026-12-02T17:30:00Z", "Wednesday at 7:30 PM", "2026-12-02T17:30:00Z"),
        // A morning written as 7.30 that the detectors read in the evening stays in the evening.
        ("2026-12-02T16:00:00Z", "Wed at 7.30", "2026-12-02T17:30:00Z"),
        // An am or pm says which half of the day: 12:30 AM is just after midnight.
        ("2026-12-02T22:30:00Z", "Thursday 12:30 AM", "2026-12-02T22:30:00Z"),
        ("2026-12-03T10:30:00Z", "Thursday 12:30 AM", "2026-12-02T22:30:00Z"),
        ("2026-12-02T15:00:00Z", "Wednesday 7:30 pm", "2026-12-02T17:30:00Z"),
        // Prices aren't times.
        ("2026-12-03T18:00:00Z", "Dinner Thursday at 8 PM, $9.50 a head", "2026-12-03T18:00:00Z"),
        ("2026-12-03T18:00:00Z", "Dinner Thursday at 8 PM, the menu is 12.50", "2026-12-03T18:00:00Z"),
        // Nor are dotted dates other than the day's own, or the day's own written month first.
        ("2026-12-04T18:00:00Z", "Moved from 3.12 to Friday at 8pm", "2026-12-04T18:00:00Z"),
        ("2026-12-05T18:00:00Z", "Party 12.05 at 8pm", "2026-12-05T18:00:00Z"),
        // A range's end leaves its start alone.
        ("2026-12-03T07:00:00Z", "Thursday 9am-10.15am", "2026-12-03T07:00:00Z"),
        ("2026-12-03T07:00:00Z", "Thursday 9am–10:15am", "2026-12-03T07:00:00Z"),
        ("2026-12-03T07:00:00Z", "Thursday 9:00 to 10:15", "2026-12-03T07:00:00Z"),
        // No clock time written: as read.
        ("2026-12-03T14:00:00Z", "Thursday at 4 PM", "2026-12-03T14:00:00Z"),
        // Dates written with dots or slashes aren't times.
        ("2026-12-05T10:00:00Z", "נתראה ב־5.12", "2026-12-05T10:00:00Z"),
        ("2026-12-05T10:00:00Z", "Saturday 5.12.2026 at noon", "2026-12-05T10:00:00Z"),
        ("2026-12-05T10:00:00Z", "on 05/12/26", "2026-12-05T10:00:00Z"),
        // A date and a time together: the time counts.
        ("2026-12-05T10:00:00Z", "ב־5.12 בשעה 20:00", "2026-12-05T18:00:00Z"),
    ])
    func readsTheWrittenTime(read: String, words: String, checked: String) {
        #expect(DetectedTime.checked(at(read), against: words, in: israel) == at(checked))
    }

    @Test func severalTimesNoneOfWhichAgreesSayNothing() {
        #expect(DetectedTime.checked(at("2026-12-02T16:00:00Z"), against: "19:30 or 20:15", in: israel) == nil)
    }

    @Test(arguments: [("היי, נפגשים ב־19:30?", true), ("Coffee on Thursday?", false), ("Re: שלום", true)])
    func hebrewText(text: String, isHebrew: Bool) {
        #expect(DetectedTime.isMostlyHebrew(text) == isHebrew)
    }
}
