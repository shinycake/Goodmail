import Foundation
import Testing

@testable import MailCore

/// What the detectors read becomes the times a message names. The reads here are what they return on the Mac for
/// the words given.
struct DetectorTimesTests {
    let chicago = TimeZone(identifier: "America/Chicago")!

    func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    /// What the detectors read in `text`: each matched string with its start and whether it is a whole day.
    func reads(_ matches: [(String, String, isAllDay: Bool)], in text: String) -> [DetectorTime] {
        matches.map { matched, start, isAllDay in
            DetectorTime(range: text.range(of: matched)!, start: at(start), end: nil, isAllDay: isAllDay)
        }
    }

    func read(_ matched: String, in text: String, from start: String, to end: String?, isAllDay: Bool) -> DetectorTime {
        DetectorTime(range: text.range(of: matched)!, start: at(start), end: end.map(at), isAllDay: isAllDay)
    }

    /// A vet's confirmation lays the day and the time out on lines of their own, many lines apart. The detectors read
    /// the day as all of Thursday and the time as 10:30 on the day the email was sent.
    @Test func aLoneTimeBelowADayIsThatDaysTime() {
        let blank = String(repeating: "\n", count: 12)
        let text =
            "Appointment Booked For\(blank)Bun\(blank)Thursday, December 10, 2026\(blank)10:30 am\(blank)"
            + "Exam - Illness (30m)\(blank)At\(blank)Austin Vet Care at Metric"
        let read = reads(
            [
                ("Thursday, December 10, 2026", "2026-12-10T18:00:00Z", isAllDay: true),
                ("10:30 am", "2026-12-09T16:30:00Z", isAllDay: false),
            ], in: text)
        let times = DetectedItem.times(from: read, in: text, timeZone: chicago)
        #expect(times.map(\.start) == [at("2026-12-10T16:30:00Z")])
        #expect(times.map(\.isAllDay) == [false])
        #expect(times.first?.excerpt.contains("Thursday, December 10, 2026 10:30 am") == true)
    }

    @Test func aDayWithWordsBeforeTheNextTimeStaysAllDay() {
        let text = "Closed Thursday, December 10.\nOffice hours resume at 10:30 am"
        let read = reads(
            [
                ("Thursday, December 10", "2026-12-10T18:00:00Z", isAllDay: true),
                ("10:30 am", "2026-12-09T16:30:00Z", isAllDay: false),
            ], in: text)
        let times = DetectedItem.times(from: read, in: text, timeZone: chicago)
        #expect(times.map(\.start) == [at("2026-12-10T18:00:00Z")])
        #expect(times.map(\.isAllDay) == [true])
    }

    @Test func aTimeAloneIsLeftOut() {
        let text = "See you at 10:30 am"
        let read = reads([("10:30 am", "2026-12-09T16:30:00Z", isAllDay: false)], in: text)
        #expect(DetectedItem.times(from: read, in: text, timeZone: chicago).isEmpty)
    }

    @Test func aDayAndItsTimeTogetherAreAsRead() {
        let text = "Dinner Thursday at 7:30 pm?"
        let read = reads([("Thursday at 7:30 pm", "2026-12-11T01:30:00Z", isAllDay: false)], in: text)
        #expect(
            DetectedItem.times(from: read, in: text, timeZone: chicago).map(\.start) == [at("2026-12-11T01:30:00Z")])
    }

    @Test func aJoinedRangeKeepsItsLength() {
        let text = "Thursday, December 10, 2026\n10:30-11:15 am"
        let reads = [
            read("Thursday, December 10, 2026", in: text, from: "2026-12-10T18:00:00Z", to: nil, isAllDay: true),
            read("10:30-11:15 am", in: text, from: "2026-12-09T16:30:00Z", to: "2026-12-09T17:15:00Z", isAllDay: false),
        ]
        let times = DetectedItem.times(from: reads, in: text, timeZone: chicago)
        #expect(times.map(\.start) == [at("2026-12-10T16:30:00Z")])
        #expect(times.map(\.end) == [at("2026-12-10T17:15:00Z")])
    }

    @Test func severalDaysDontTakeTheTimeBelowThem() {
        let text = "December 10-12, 2026\n10:30 am"
        let reads = [
            read(
                "December 10-12, 2026", in: text, from: "2026-12-10T18:00:00Z", to: "2026-12-12T18:00:00Z",
                isAllDay: true),
            read("10:30 am", in: text, from: "2026-12-09T16:30:00Z", to: nil, isAllDay: false),
        ]
        let times = DetectedItem.times(from: reads, in: text, timeZone: chicago)
        #expect(times.map(\.isAllDay) == [true])
    }

    @Test func aTimeAboveADayIsntJoined() {
        let text = "10:30 am\nThursday, December 10, 2026"
        let reads = [
            read("10:30 am", in: text, from: "2026-12-09T16:30:00Z", to: nil, isAllDay: false),
            read("Thursday, December 10, 2026", in: text, from: "2026-12-10T18:00:00Z", to: nil, isAllDay: true),
        ]
        #expect(DetectedItem.times(from: reads, in: text, timeZone: chicago).map(\.isAllDay) == [true])
    }
}
