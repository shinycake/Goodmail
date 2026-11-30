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
        ("2026-12-02T16:00:00Z", "Wed 7.30", "2026-12-02T17:30:00Z"),
        // No clock time written: as read.
        ("2026-12-03T14:00:00Z", "Thursday at 4 PM", "2026-12-03T14:00:00Z"),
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
