#if canImport(DataDetection)
    import Foundation
    import Testing

    @testable import MailCore

    /// What Apple's data detectors find, checked where they exist (on the Mac and in the Simulator).
    struct DetectedItemTests {
        let israel = TimeZone(identifier: "Asia/Jerusalem")!
        /// Monday 30 November 2026, 9:00 in Israel.
        let sent = ISO8601DateFormatter().date(from: "2026-11-30T07:00:00Z")!

        func events(in text: String) async -> [Date] {
            await DetectedItem.detect(in: text, documentDate: sent, timeZone: israel).compactMap {
                if case .event(let start, _, _) = $0 { start } else { nil }
            }
        }

        @Test func aDayAndATimeMakeAnEvent() async {
            let found = await events(in: "Dinner on Thursday at 8pm?")
            #expect(found == [ISO8601DateFormatter().date(from: "2026-12-03T18:00:00Z")!])
        }

        @Test(arguments: ["Ramen sounds great. 12:30?", "See you at 7pm"])
        func aTimeAloneMakesNone(text: String) async {
            #expect(await events(in: text).isEmpty)
        }

        @Test func twoNightsIsNotMonday() async {
            let found = await events(in: "מעולה, הזמנתי את הצימר לשני לילות. נצא ביום שישי בשבע מתל אביב.")
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = israel
            // Friday 4 December, and not Monday 7 December.
            #expect(found.map { calendar.component(.day, from: $0) } == [4])
        }

        @Test func hebrewsSpokenHourIsNotTheSeventh() async {
            let found = await events(in: "מעולה, הזמנתי את הצימר. נצא ביום שישי בשבע מתל אביב.")
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = israel
            #expect(!found.contains { calendar.component(.day, from: $0) == 7 })
        }
    }
#endif
