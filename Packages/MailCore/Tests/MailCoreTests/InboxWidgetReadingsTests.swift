import Foundation
import MailCore
import Testing

/// The Inbox widget spends few of its day's reloads on itself: an hourly backstop, and retries that space out while
/// the store stays shut.
struct InboxWidgetReadingsTests {
    private let minute: TimeInterval = 60

    @Test func aStoreThatWasReadIsReadAgainInAnHour() {
        var readings = InboxWidgetReadings()
        #expect(readings.refresh(after: .read) == .after(60 * minute))
        #expect(readings.failedInARow == 0)
    }

    @Test func aStoreThatStaysShutIsTriedLessAndLessOften() {
        var readings = InboxWidgetReadings()
        let waits = (0..<7).map { _ in readings.refresh(after: .unreadable) }
        #expect(waits == [5, 10, 20, 40, 60, 60, 60].map { .after($0 * minute) }, "never rarer than the backstop")
    }

    @Test func theCountOutlivesTheWidgetsProcess() {
        var first = InboxWidgetReadings()
        _ = first.refresh(after: .unreadable)
        _ = first.refresh(after: .unreadable)
        var next = InboxWidgetReadings(failedInARow: first.failedInARow)
        #expect(next.refresh(after: .unreadable) == .after(20 * minute))
    }

    @Test func oneGoodReadingStartsTheRetriesOver() {
        var readings = InboxWidgetReadings(failedInARow: 3)
        #expect(readings.refresh(after: .read) == .after(60 * minute))
        #expect(readings.refresh(after: .unreadable) == .after(5 * minute))
    }

    @Test func withNoStoreThereIsNothingToReadAgain() {
        var readings = InboxWidgetReadings(failedInARow: 2)
        #expect(readings.refresh(after: .noStore) == .never)
        #expect(readings.failedInARow == 0)
    }

    @Test func aCountThatWasNeverKeptStartsFromNone() {
        var readings = InboxWidgetReadings(failedInARow: -4)
        #expect(readings.refresh(after: .unreadable) == .after(5 * minute))
    }
}
