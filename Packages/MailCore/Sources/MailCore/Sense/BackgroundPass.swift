/// Runs a background pass over stored mail a step at a time, one run at a time, as the list's gists and the Inbox's
/// suggestions are made. Starting while a run goes lets it carry on, and starting while a cancelled one winds down
/// runs again once it stops. A run ends when a step says it's done or when it's cancelled. While the app is away from
/// the foreground it's suspended, and starting does nothing until it resumes.
public actor BackgroundPass {
    /// What a step leaves for the run.
    public enum Step: Sendable {
        /// Step again: there may be more to do.
        case more
        /// The run ends: nothing is left, or nothing can be done now.
        case done
    }

    private enum Run {
        case idle
        case running(Task<Void, Never>)
        /// Cancelled and winding down, then `next`.
        case stopping(Task<Void, Never>, next: Next)
        /// The app is away from the foreground: nothing runs until it resumes.
        case suspended
    }

    /// What follows a run that's winding down.
    private enum Next {
        case idle
        case restart
        case suspended
    }

    /// Runs off the pass's actor, so starting or suspending never waits behind a step's work.
    private let step: @Sendable @concurrent () async -> Step
    private var current = Run.idle

    public init(step: @escaping @Sendable @concurrent () async -> Step) {
        self.step = step
    }

    /// Runs unless a run is already going, or it's suspended.
    public func start() {
        switch current {
        case .idle: launch()
        case .running, .suspended, .stopping(_, next: .restart), .stopping(_, next: .suspended): break
        case .stopping(let task, next: .idle): current = .stopping(task, next: .restart)
        }
    }

    /// Stops the run in progress, if any, and nothing runs until `resume()`: the app is leaving the foreground.
    public func suspend() {
        switch current {
        case .idle, .suspended: current = .suspended
        case .running(let task), .stopping(let task, _):
            task.cancel()
            current = .stopping(task, next: .suspended)
        }
    }

    /// The app is back in the foreground: starting runs again.
    public func resume() {
        switch current {
        case .suspended: current = .idle
        case .stopping(let task, next: .suspended): current = .stopping(task, next: .idle)
        case .idle, .running, .stopping: break
        }
    }

    /// Cancels the run in progress and waits for it to end, so nothing it did is kept after: as when a feature is
    /// turned off and what it kept is forgotten.
    public func stop() async {
        if case .running(let task) = current {
            task.cancel()
            current = .stopping(task, next: .idle)
        }
        if case .stopping(let task, next: .restart) = current { current = .stopping(task, next: .idle) }
        await settled()
    }

    /// Waits for the run in progress, and any it restarts, to end.
    public func settled() async {
        while true {
            switch current {
            case .idle, .suspended: return
            case .running(let task), .stopping(let task, _): await task.value
            }
        }
    }

    private func launch() {
        current = .running(
            Task { [step] in
                while !Task.isCancelled, await step() == .more {}
                finished()
            })
    }

    private func finished() {
        switch current {
        case .idle, .running, .suspended, .stopping(_, next: .idle): current = .idle
        case .stopping(_, next: .suspended): current = .suspended
        case .stopping(_, next: .restart): launch()
        }
    }
}
