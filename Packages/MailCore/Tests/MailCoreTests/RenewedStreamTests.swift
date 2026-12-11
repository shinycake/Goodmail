import MailCore
import Synchronization
import TestSupport
import Testing

/// A stream made again on a clock, for answers that change with the time.
struct RenewedStreamTests {
    @Test(.timeLimit(.minutes(1))) func itIsMadeAgainAtEachSpan() async throws {
        let clock = ManualClock()
        let made = Mutex(0)
        let stream = renewed(every: .seconds(60), on: clock) {
            let count = made.withLock { made in
                made += 1
                return made
            }
            return AsyncThrowingStream { $0.yield(count) }
        }
        var values = stream.makeAsyncIterator()
        #expect(try await values.next() == 1)
        await clock.sleepers(1)
        clock.advance(by: .seconds(60))
        #expect(try await values.next() == 2)
    }

    @Test(.timeLimit(.minutes(1))) func itEndsWhenTheStreamDoes() async throws {
        let clock = ManualClock()
        let stream = renewed(every: .seconds(60), on: clock) {
            AsyncThrowingStream { continuation in
                continuation.yield(1)
                continuation.finish()
            }
        }
        var values = stream.makeAsyncIterator()
        #expect(try await values.next() == 1)
        #expect(try await values.next() == nil)
    }
}
