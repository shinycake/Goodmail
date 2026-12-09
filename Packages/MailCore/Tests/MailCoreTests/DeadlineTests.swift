import MailCoreTesting
import Synchronization
import Testing

@testable import MailCore

/// Work gets as long as it is given and no longer, even when it doesn't stop when asked.
@Suite(.timeLimit(.minutes(1)))
struct DeadlineTests {
    @Test func workThatEndsInTimeGivesItsResult() async {
        #expect(await Deadline.run(within: .seconds(30)) { 7 } == 7)
    }

    /// A reported Foundation Models hang ignores cancellation; the caller gets `nil` at the limit all the same.
    @Test func workThatIgnoresCancellationIsLeftBehindAtTheLimit() async {
        let clock = ManualClock()
        let answer = Gate()
        async let result = Deadline.run(within: .seconds(5), on: clock) { () async -> Int in
            // An unstructured task doesn't hear the work's cancellation, so it waits on for the answer.
            await Task { try? await answer.opened() }.value
            return 7
        }
        await clock.sleepers(1)
        clock.advance(by: .seconds(5))
        #expect(await result == nil)
        answer.open()
    }

    @Test func workIsCancelledAtTheLimit() async throws {
        let clock = ManualClock()
        let answer = Gate()
        let stopped = Gate()
        let heardCancellation = Mutex(false)
        async let result = Deadline.run(within: .seconds(5), on: clock) { () async -> Int in
            do { try await answer.opened() } catch { heardCancellation.withLock { $0 = true } }
            stopped.open()
            return 7
        }
        await clock.sleepers(1)
        clock.advance(by: .seconds(5))
        #expect(await result == nil)
        // Work that wasn't cancelled stops here, once the answer comes, and says so.
        answer.open()
        try await stopped.opened()
        #expect(heardCancellation.withLock { $0 })
    }

    @Test func workGetsAllOfItsTime() async {
        let clock = ManualClock()
        let answer = Gate()
        async let result = Deadline.run(within: .seconds(5), on: clock) { () async -> Int in
            try? await answer.opened()
            return 7
        }
        await clock.sleepers(1)
        clock.advance(by: .seconds(5) - .nanoseconds(1))
        answer.open()
        #expect(await result == 7)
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
