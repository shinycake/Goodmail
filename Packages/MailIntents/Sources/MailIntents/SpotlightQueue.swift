import Dispatch

/// Makes another index's calls on a queue of its own.
///
/// Indexing app entities asks the system's link daemon about each one with a synchronous call, in tasks App Intents
/// starts itself. When the daemon stops answering, those calls never return. On the shared pool a few hundred
/// conversations then block every thread, and nothing async in the app runs again: the reader stays blank. A task
/// executor preference carries to the tasks App Intents starts, so here they block this one thread at most.
struct QueuedSpotlightIndex<Base: SpotlightIndex>: SpotlightIndex {
    let base: Base

    @concurrent func index(_ threads: [ThreadEntity]) async throws {
        try await withTaskExecutorPreference(SpotlightExecutor.shared) { try await base.index(threads) }
    }

    @concurrent func remove(_ identifiers: [String]) async throws {
        try await withTaskExecutorPreference(SpotlightExecutor.shared) { try await base.remove(identifiers) }
    }

    @concurrent func removeAll() async throws {
        try await withTaskExecutorPreference(SpotlightExecutor.shared) { try await base.removeAll() }
    }
}

/// Runs tasks one at a time on a serial queue, so blocking calls can't take more than its one thread.
final class SpotlightExecutor: TaskExecutor {
    static let shared = SpotlightExecutor()

    private static let key = DispatchSpecificKey<Bool>()
    private let queue = DispatchQueue(label: "com.idanbirman.goodmail.spotlight", qos: .utility)

    private init() { queue.setSpecific(key: Self.key, value: true) }

    static var isCurrent: Bool { DispatchQueue.getSpecific(key: key) == true }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        // Unsafe because the job is unowned. Safe: the executor contract is to run each enqueued job exactly once,
        // which this does, and `shared` outlives every job.
        queue.async { unsafe job.runSynchronously(on: self.asUnownedTaskExecutor()) }
    }
}
