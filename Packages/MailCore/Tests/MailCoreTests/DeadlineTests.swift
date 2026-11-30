import Testing

@testable import MailCore

/// Work gets as long as it is given and no longer, even when it doesn't stop when asked.
@Suite(.timeLimit(.minutes(1)))
struct DeadlineTests {
    @Test func workThatEndsInTimeGivesItsResult() async {
        #expect(await Deadline.run(within: .seconds(30)) { 7 } == 7)
    }

    @Test func workThatIgnoresCancellationIsLeftBehindAtTheLimit() async {
        let result = await Deadline.run(within: .milliseconds(50)) { () async -> Int in
            // A hang: it sleeps on whatever happens to it.
            let clock = ContinuousClock()
            let end = clock.now + .seconds(30)
            while clock.now < end { try? await Task.sleep(for: .milliseconds(10)) }
            return 7
        }
        #expect(result == nil)
    }

    @Test func workIsCancelledAtTheLimit() async {
        let result = await Deadline.run(within: .milliseconds(50)) { () async -> Bool in
            try? await Task.sleep(for: .seconds(30))
            return Task.isCancelled
        }
        #expect(result == nil)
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
