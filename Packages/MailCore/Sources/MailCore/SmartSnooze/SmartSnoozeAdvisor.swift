import Synchronization

/// Keeps smart snooze's readings of emails, so an email is read once however many ways ask: the reader reading ahead
/// as the conversation opens, then its Snooze menu. A reading under way is shared by everyone waiting for it with the
/// same reach, and stopped when the last of them stops waiting. Final readings are kept in memory only, since they
/// come from the mail's words, and a newer message makes a new key, so none outlives the words it read. A provisional
/// one is handed to its waiters and not kept, so the next ask tries the model again.
public final class SmartSnoozeAdvisor: Sendable {
    /// How many readings are kept, the oldest forgotten first.
    public static let kept = 64

    private let reader: any SnoozeReader
    private let state = Mutex(State())

    public init(reader: some SnoozeReader) {
        self.reader = reader
    }

    /// The reading of `email`, at once when a final one is kept. `nil` when the caller was cancelled.
    public func reading(for email: SnoozeContext, reach: SnoozeReach) async -> SnoozeReading? {
        let run = Run(key: email.key, reach: reach)
        let waiter = state.withLock { $0.newID() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Under the lock a reading's end and a cancellation take, so neither is missed.
                let answer = state.withLock { state -> SnoozeReading?? in
                    if let reading = state.kept[email.key] { return .some(reading) }
                    if Task.isCancelled { return .some(nil) }
                    state.wait(waiter, continuation, on: run) { self.start(email, as: $0, of: run) }
                    return nil
                }
                if let answer { continuation.resume(returning: answer) }
            }
        } onCancel: {
            let (left, stopped) = state.withLock { $0.leave(waiter, from: run) }
            // Outside the lock: cancelling runs the reader's own cancellation handlers.
            stopped?.cancel()
            left?.resume(returning: nil)
        }
    }

    /// The final reading of the email at `key` when one is kept, for a menu that shows it at once instead of its
    /// spinner.
    public func keptReading(for key: SnoozeContext.Key) -> SnoozeReading? {
        state.withLock { $0.kept[key] }
    }

    /// The detector's reading of `email` alone, neither kept nor shared: it is quick, and a model's reading would
    /// replace it.
    public func detectedReading(for email: SnoozeContext) async -> SnoozeReading {
        await reader.detected(email)
    }

    /// How many callers wait for the reading of `key` with `reach`, for tests to know they've all joined.
    public func waiting(for key: SnoozeContext.Key, reach: SnoozeReach) -> Int {
        state.withLock { state in
            guard case .some(let reading) = state.runs[Run(key: key, reach: reach)] else { return 0 }
            return reading.waiters.count
        }
    }

    /// Reads `email` as run `id`, then hands the reading to everyone waiting for that run.
    private func start(_ email: SnoozeContext, as id: Int, of run: Run) -> Task<Void, Never> {
        Task {
            let result = await reader.read(email, reach: run.reach)
            let waiting = state.withLock { $0.finish(id, of: run, with: result) }
            for continuation in waiting { continuation.resume(returning: result?.reading) }
        }
    }

    /// One email read with one reach.
    private struct Run: Hashable {
        var key: SnoozeContext.Key
        var reach: SnoozeReach
    }

    /// A reading under way, and the callers waiting for it.
    private struct Reading {
        var id: Int
        var task: Task<Void, Never>
        var waiters: [Int: CheckedContinuation<SnoozeReading?, Never>]
    }

    /// Every email's readings, under one lock.
    private struct State: ~Copyable {
        var runs: [Run: Reading] = [:]
        var kept: [SnoozeContext.Key: SnoozeReading] = [:]
        /// The keys kept, oldest first.
        private var order: [SnoozeContext.Key] = []
        private var nextID = 0

        mutating func newID() -> Int {
            defer { nextID += 1 }
            return nextID
        }

        /// Adds a waiter to the run, starting it when it isn't under way.
        mutating func wait(
            _ waiter: Int, _ continuation: CheckedContinuation<SnoozeReading?, Never>, on run: Run,
            starting start: (Int) -> Task<Void, Never>
        ) {
            if runs[run] != nil {
                runs[run]?.waiters[waiter] = continuation
                return
            }
            let id = newID()
            runs[run] = Reading(id: id, task: start(id), waiters: [waiter: continuation])
        }

        /// Takes a cancelled waiter off its run, and returns the run's task to stop when nobody else waits.
        mutating func leave(
            _ waiter: Int, from run: Run
        ) -> (CheckedContinuation<SnoozeReading?, Never>?, Task<Void, Never>?) {
            guard let continuation = runs[run]?.waiters.removeValue(forKey: waiter) else { return (nil, nil) }
            guard let reading = runs[run], reading.waiters.isEmpty else { return (continuation, nil) }
            runs[run] = nil
            return (continuation, reading.task)
        }

        /// Ends run `id`, keeping a final reading, unless the run was stopped; returns who waited for it.
        mutating func finish(
            _ id: Int, of run: Run, with result: SnoozeReaderResult?
        ) -> [CheckedContinuation<SnoozeReading?, Never>] {
            guard let reading = runs[run], reading.id == id else { return [] }
            runs[run] = nil
            if case .final(let final) = result, kept.updateValue(final, forKey: run.key) == nil {
                order.append(run.key)
                if order.count > SmartSnoozeAdvisor.kept { kept[order.removeFirst()] = nil }
            }
            return Array(reading.waiters.values)
        }
    }
}
