import Synchronization

/// How urgently a request to Apple's models is wanted.
public enum SensePriority: Equatable, Sendable {
    /// Someone is waiting for it, as with a menu that's open.
    case interactive
    /// Work done ahead for many emails, one at a time, behind anything interactive.
    case background
}

/// Admits requests to Apple's models: interactive ones at once, background ones one at a time and only while no
/// interactive one runs, so a batch of previews never holds up a menu someone opened. The system runs inference one
/// request at a time anyway, so this only decides the order.
public final class SenseLanes: Sendable {
    private let state = Mutex(State())

    public init() {}

    /// Waits for a turn, then runs `work` in it. `nil` when the caller was cancelled before its turn came.
    public func run<Result: Sendable>(
        _ priority: SensePriority, _ work: () async -> Result
    ) async -> Result? {
        guard await enter(priority) else { return nil }
        defer { leave(priority) }
        return await work()
    }

    /// How many background requests wait their turn, for tests to know one is waiting.
    public var waitingCount: Int { state.withLock { $0.waiting.count } }

    private func enter(_ priority: SensePriority) async -> Bool {
        if priority == .interactive {
            state.withLock { $0.interactive += 1 }
            return true
        }
        let ticket = state.withLock { $0.newTicket() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let admitted = state.withLock { state -> Bool? in
                    if Task.isCancelled { return false }
                    if state.mayRunBackground {
                        state.backgroundRunning = true
                        return true
                    }
                    state.waiting.append((ticket, continuation))
                    return nil
                }
                if let admitted { continuation.resume(returning: admitted) }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Bool, Never>? in
                guard let index = state.waiting.firstIndex(where: { $0.ticket == ticket }) else { return nil }
                return state.waiting.remove(at: index).continuation
            }
            waiter?.resume(returning: false)
        }
    }

    private func leave(_ priority: SensePriority) {
        let next = state.withLock { state -> CheckedContinuation<Bool, Never>? in
            switch priority {
            case .interactive: state.interactive -= 1
            case .background: state.backgroundRunning = false
            }
            guard state.mayRunBackground, !state.waiting.isEmpty else { return nil }
            state.backgroundRunning = true
            return state.waiting.removeFirst().continuation
        }
        next?.resume(returning: true)
    }

    private struct State {
        var interactive = 0
        var backgroundRunning = false
        /// Background requests waiting their turn, first come first.
        var waiting: [(ticket: Int, continuation: CheckedContinuation<Bool, Never>)] = []
        private var nextTicket = 0

        var mayRunBackground: Bool { interactive == 0 && !backgroundRunning }

        mutating func newTicket() -> Int {
            defer { nextTicket += 1 }
            return nextTicket
        }
    }
}
