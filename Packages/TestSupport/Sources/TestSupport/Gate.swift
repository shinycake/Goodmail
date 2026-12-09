import Synchronization

/// Something a test opens once and work waits for, such as a model's answer that comes only when the test says.
public final class Gate: Sendable {
    private enum State {
        case closed(waiters: [Int: CheckedContinuation<Void, any Error>])
        case open
    }

    private let state = Mutex(State.closed(waiters: [:]))
    /// Tells the waiters apart, so a cancelled one takes only itself off.
    private let ids = Atomic(0)

    public init() {}

    /// Lets everyone waiting through, and everyone who comes later.
    public func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, any Error>] in
            guard case .closed(let waiters) = state else { return [] }
            state = .open
            return Array(waiters.values)
        }
        for waiter in waiters { waiter.resume() }
    }

    /// Returns once the gate is open, or throws `CancellationError` when the caller is cancelled first.
    public func opened() async throws {
        let id = ids.add(1, ordering: .relaxed).newValue
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // A cancellation that came before the waiter was added finds nothing to end, so the waiter checks for
                // one under the same lock the handler takes.
                let outcome = state.withLock { state -> Result<Void, any Error>? in
                    guard case .closed(var waiters) = state else { return .success(()) }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    waiters[id] = continuation
                    state = .closed(waiters: waiters)
                    return nil
                }
                if let outcome { continuation.resume(with: outcome) }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Void, any Error>? in
                guard case .closed(var waiters) = state, let waiter = waiters.removeValue(forKey: id) else {
                    return nil
                }
                state = .closed(waiters: waiters)
                return waiter
            }
            waiter?.resume(throwing: CancellationError())
        }
    }
}
