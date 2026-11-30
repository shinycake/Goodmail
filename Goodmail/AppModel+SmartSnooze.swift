import Foundation
import MailCore
import MailSense
import MailUI

extension AppModel {
    /// Smart snooze on Apple's models, or, in a debug build launched with `-GoodmailCannedSmartSnooze YES`, on a
    /// canned reading, since the Simulator may have no model: for UI tests and screenshots.
    static func makeSmartSnooze(engine: SenseEngine) -> SmartSnooze {
        #if DEBUG
            if UserDefaults.standard.bool(forKey: "GoodmailCannedSmartSnooze") {
                return SmartSnooze(advisor: SmartSnoozeAdvisor(reader: CannedSnoozeReader()))
            }
        #endif
        return SmartSnooze(advisor: SmartSnoozeAdvisor(reader: ModelSnoozeReader(engine: engine)))
    }
}

#if DEBUG
    /// The same reading for every email: a flight two days from now and a review the day after, as a model reads them.
    nonisolated private struct CannedSnoozeReader: SnoozeReader {
        func detected(_ email: SnoozeContext) async -> SnoozeReading {
            await read(email, reach: .onDevice).map { SnoozeReading.detected($0.reading.candidates) } ?? .empty
        }

        func read(_ email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReaderResult? {
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: .now)
            func day(_ days: Int, at hour: Int, _ minute: Int = 0) -> Date {
                calendar.date(byAdding: DateComponents(day: days, hour: hour, minute: minute), to: today)!
            }
            let flight = SnoozeCandidate(start: day(2, at: 14, 30), excerpt: "Your flight departs")
            let review = SnoozeCandidate(start: day(3, at: 15), end: day(3, at: 16), excerpt: "Design review")
            return .final(
                SnoozeReading(
                    candidates: [flight, review],
                    picks: [
                        SnoozePick(candidate: 0, moment: .before, kind: .travel, name: "flight to Rome"),
                        SnoozePick(candidate: 1, moment: .after, kind: .meeting, name: "the design review"),
                    ],
                    source: .onDevice))
        }
    }
#endif
