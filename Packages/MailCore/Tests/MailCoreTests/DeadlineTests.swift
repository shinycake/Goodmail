import Testing

@testable import MailCore

/// Work gets as long as it is given and no longer, even when it doesn't stop when asked.
@Suite(.timeLimit(.minutes(1)))
struct DeadlineTests {
    @Test func workThatEndsInTimeGivesItsResult() async {
        #expect(await Deadline.run(within: .seconds(30)) { 7 } == 7)
    }

    @Test func aCancelledCallerStopsWaiting() async {
        let waiting = Task {
            await Deadline.run(within: .seconds(30)) { () async -> Int in
                try? await Task.sleep(for: .seconds(30))
                return 7
            }
        }
        waiting.cancel()
        #expect(await waiting.value == nil)
    }
}
