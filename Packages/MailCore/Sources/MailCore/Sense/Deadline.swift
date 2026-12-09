import Synchronization

/// Runs work against a time limit, and gives up on it when the limit passes even if the work ignores cancellation, as
/// a reported Foundation Models hang does: a task group would wait for its child to finish, so the work runs in a
/// task of its own instead.
public enum Deadline {
    /// `work`'s result, or `nil` when `limit` passed on `clock` first or the caller was cancelled. The work is
    /// cancelled either way; if it ignores that, it runs on to its end unwatched and its result is dropped. That is the
    /// invariant that makes the unstructured task safe: nothing waits for it, nothing reads what it returns, and it
    /// holds no lock.
    public static func run<Value: Sendable>(
        within limit: Duration, on clock: any Clock<Duration> = ContinuousClock(),
        _ work: @escaping @Sendable () async -> Value
    ) async -> Value? {
        let race = Race<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.start(continuation, work: work, limit: limit, on: clock)
            }
        } onCancel: {
            race.end(with: nil)
        }
    }

    /// The work and the timer, of which the first to end resumes the waiter, once.
    private final class Race<Value: Sendable>: Sendable {
        private struct State: ~Copyable {
            var continuation: CheckedContinuation<Value?, Never>?
            var ended = false
            var tasks: [Task<Void, Never>] = []
        }

        private let state = Mutex(State())

        func start(
            _ continuation: CheckedContinuation<Value?, Never>, work: @escaping @Sendable () async -> Value,
            limit: Duration, on clock: any Clock<Duration>
        ) {
            let ended = state.withLock { state -> Bool in
                if state.ended { return true }
                state.continuation = continuation
                return false
            }
            // Cancelled before it began.
            if ended { return continuation.resume(returning: nil) }
            let working = Task { self.end(with: await work()) }
            let timing = Task {
                try? await clock.sleep(for: limit)
                self.end(with: nil)
            }
            let late = state.withLock { state -> Bool in
                state.tasks = [working, timing]
                return state.ended
            }
            if late { for task in [working, timing] { task.cancel() } }
        }

        func end(with value: Value?) {
            let (continuation, tasks) = state.withLock {
                state -> (CheckedContinuation<Value?, Never>?, [Task<Void, Never>]) in
                guard !state.ended else { return (nil, []) }
                state.ended = true
                defer { state.continuation = nil }
                return (state.continuation, state.tasks)
            }
            for task in tasks { task.cancel() }
            continuation?.resume(returning: value)
        }
    }
}
