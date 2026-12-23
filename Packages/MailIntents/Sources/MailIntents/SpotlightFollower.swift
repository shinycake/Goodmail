/// Brings Spotlight up to date with bulk changes to the mail, one update at a time, without making whoever reports a
/// change wait: the system may never answer an indexing call, and a sync has to end regardless.
public actor SpotlightFollower {
    public enum Update: Sendable {
        /// Index the newest conversations again, after a sync.
        case refresh
        /// Empty the index first, after an account is removed.
        case rebuild
    }

    private enum State {
        case idle
        /// `task` runs updates until none is `waiting`. It lives as long as the app and is never cancelled.
        case following(task: Task<Void, Never>, waiting: Update?)
    }

    private var state = State.idle
    private let apply: @Sendable (Update) async -> Void

    public init(apply: @escaping @Sendable (Update) async -> Void) {
        self.apply = apply
    }

    /// Runs `update` now, or after the one running. Changes reported meanwhile run as one.
    public func follow(_ update: Update) {
        switch state {
        case .idle:
            state = .following(task: Task { await run(update) }, waiting: nil)
        case .following(let task, let waiting):
            state = .following(task: task, waiting: waiting == .rebuild ? .rebuild : update)
        }
    }

    /// Returns once every update reported so far has run.
    func settled() async {
        if case .following(let task, _) = state { await task.value }
    }

    private func run(_ first: Update) async {
        var update = first
        while true {
            await apply(update)
            guard case .following(let task, let waiting?) = state else { break }
            state = .following(task: task, waiting: nil)
            update = waiting
        }
        state = .idle
    }
}
