import Synchronization

/// Keeps smart snooze's readings of emails, so an email is read once however many ways ask: the reader prewarming
/// it as the conversation opens, then its Snooze menu. A reading under way is shared by everyone waiting for it, and
/// stopped when the last of them stops waiting. The latest readings are kept in memory only, since they come from the
/// mail's words, and a newer message makes a new key, so none outlives the words it read.
public final class SmartSnoozeAdvisor: Sendable {
    /// How many readings are kept, the oldest forgotten first.
    public static let kept = 64

    private let reader: any SnoozeReader
    private let state = Mutex(State())

    public init(reader: some SnoozeReader) {
        self.reader = reader
    }

    /// The reading of `email`, at once when it was read before. `nil` when the caller was cancelled.
    public func reading(for email: SnoozeContext) async -> SnoozeReading? {
        let waiter = state.withLock { $0.newWaiter() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Under the lock a reading's end and a cancellation take, so neither is missed.
                let answer = state.withLock { state -> SnoozeReading?? in
                    if case .read(let reading) = state.entries[email.key] { return .some(reading) }
                    if Task.isCancelled { return .some(nil) }
                    state.wait(waiter, continuation, for: email, starting: { self.start(email, run: $0) })
                    return nil
                }
                if let answer { continuation.resume(returning: answer) }
            }
        } onCancel: {
            let left = state.withLock { $0.leave(waiter, from: email.key) }
            left?.resume(returning: nil)
        }
    }

    /// The reading of the email at `key` when one is kept, for a sheet that can't wait.
    public func keptReading(for key: SnoozeContext.Key) -> SnoozeReading? {
        state.withLock { state in
            guard case .read(let reading) = state.entries[key] else { return nil }
            return reading
        }
    }

    /// Reads `email` as run `run`, then hands the reading to everyone waiting for that run.
    private func start(_ email: SnoozeContext, run: Int) -> Task<Void, Never> {
        Task {
            let reading = await reader.read(email)
            let waiting = state.withLock { $0.finish(run, of: email.key, with: reading) }
            for continuation in waiting { continuation.resume(returning: reading) }
        }
    }

    /// Every email's reading, under one lock.
    private struct State: ~Copyable {
        enum Entry {
            /// Being read as run `run`, for the callers waiting.
            case reading(run: Int, task: Task<Void, Never>, waiters: [Int: CheckedContinuation<SnoozeReading?, Never>])
            case read(SnoozeReading)
        }

        var entries: [SnoozeContext.Key: Entry] = [:]
        /// The keys read, oldest first.
        var kept: [SnoozeContext.Key] = []
        private var nextID = 0

        mutating func newWaiter() -> Int {
            defer { nextID += 1 }
            return nextID
        }

        /// Adds a waiter to the email's reading, starting one when none is under way.
        mutating func wait(
            _ waiter: Int, _ continuation: CheckedContinuation<SnoozeReading?, Never>, for email: SnoozeContext,
            starting start: (Int) -> Task<Void, Never>
        ) {
            if case .reading(let run, let task, var waiters) = entries[email.key] {
                waiters[waiter] = continuation
                entries[email.key] = .reading(run: run, task: task, waiters: waiters)
                return
            }
            let run = newWaiter()
            entries[email.key] = .reading(run: run, task: start(run), waiters: [waiter: continuation])
        }

        /// Takes a cancelled waiter off its reading, stopping the reading when nobody else waits.
        mutating func leave(_ waiter: Int, from key: SnoozeContext.Key) -> CheckedContinuation<SnoozeReading?, Never>? {
            guard case .reading(let run, let task, var waiters) = entries[key],
                let continuation = waiters.removeValue(forKey: waiter)
            else { return nil }
            if waiters.isEmpty {
                task.cancel()
                entries[key] = nil
            } else {
                entries[key] = .reading(run: run, task: task, waiters: waiters)
            }
            return continuation
        }

        /// Keeps the reading `run` made, unless that run was stopped, and returns who waited for it.
        mutating func finish(
            _ run: Int, of key: SnoozeContext.Key, with reading: SnoozeReading?
        ) -> [CheckedContinuation<SnoozeReading?, Never>] {
            guard case .reading(run, _, let waiters) = entries[key] else { return [] }
            if let reading {
                entries[key] = .read(reading)
                kept.append(key)
                if kept.count > SmartSnoozeAdvisor.kept { entries[kept.removeFirst()] = nil }
            } else {
                entries[key] = nil
            }
            return Array(waiters.values)
        }
    }
}
