import Synchronization
import TestSupport
import Testing

@testable import MailIntents

/// The system's indexing calls can block their thread for good when its link daemon stops answering. Enough blocked
/// threads of the shared pool stop all of the app's async work, such as showing a message.
struct SpotlightHangTests {
    @Test func theSystemCallsAndTheTasksTheyStartRunOffTheSharedPool() async throws {
        let base = QueueRecordingIndex()
        let index = QueuedSpotlightIndex(base: base)
        try await index.index([])
        try await index.remove([])
        try await index.removeAll()
        #expect(base.onQueue == [true, true, true, true, true, true])
    }

    @Test(.timeLimit(.minutes(1))) func reportingAChangeNeverWaitsForSpotlight() async {
        let answer = Gate()
        let applied = Mutex<[SpotlightFollower.Update]>([])
        let follower = SpotlightFollower { update in
            applied.withLock { $0.append(update) }
            try? await answer.opened()
        }
        // None of these returns if it waits for the index, which doesn't answer yet.
        await follower.follow(.refresh)
        await follower.follow(.rebuild)
        await follower.follow(.refresh)
        answer.open()
        await follower.settled()
        // The changes reported meanwhile run once, and a rebuild isn't lost to a later refresh.
        #expect(applied.withLock { $0 } == [.refresh, .rebuild])
    }
}

/// Records whether each call, and a task it starts as the system does for each entity, ran on Spotlight's queue.
private final class QueueRecordingIndex: SpotlightIndex {
    private let recorded = Mutex<[Bool]>([])
    var onQueue: [Bool] { recorded.withLock { $0 } }

    private func record() async {
        recorded.withLock { $0.append(SpotlightExecutor.isCurrent) }
        await withTaskGroup { group in
            group.addTask {
                self.recorded.withLock { $0.append(SpotlightExecutor.isCurrent) }
            }
        }
    }

    func index(_ threads: [ThreadEntity]) async throws { await record() }
    func remove(_ identifiers: [String]) async throws { await record() }
    func removeAll() async throws { await record() }
}
