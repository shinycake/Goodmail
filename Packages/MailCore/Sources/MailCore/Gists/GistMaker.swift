public import Foundation

/// Gives the conversations the list shows gists, a few at a time in the background, once their messages are stored.
/// One run at a time: starting while one runs lets it carry on, and starting while a cancelled one winds down runs
/// again once it stops. A run ends when nothing is left to read, when the model can't answer now (the conversation
/// comes back next run), when gists are turned off, or when it's cancelled. While the app is away from the
/// foreground it's suspended, and starting does nothing until it resumes.
public actor GistMaker {
    /// The most read before what they came to is kept.
    public static let batch = 8
    /// How far back the conversations read go: older mail has been looked at already.
    public static let reach: TimeInterval = 3 * 24 * 3600

    private let reader: any GistReader
    private let candidates: @Sendable (_ since: Date, _ limit: Int) async throws -> [Gist.Candidate]
    private let record: @Sendable ([Gist.Read]) async throws -> Void
    private let isOn: @Sendable () -> Bool
    private let now: @Sendable () -> Date
    private static let log = MailLog(category: "gists")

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

    private var current = Run.idle

    public init(
        reader: any GistReader, isOn: @escaping @Sendable () -> Bool, now: @escaping @Sendable () -> Date = { .now },
        candidates: @escaping @Sendable (_ since: Date, _ limit: Int) async throws -> [Gist.Candidate],
        record: @escaping @Sendable ([Gist.Read]) async throws -> Void
    ) {
        self.reader = reader
        self.isOn = isOn
        self.now = now
        self.candidates = candidates
        self.record = record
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

    /// Cancels the run in progress and waits for it to end, so nothing it read is kept after: as when gists are
    /// turned off and the ones kept are forgotten.
    public func stop() async {
        if case .running(let task) = current {
            task.cancel()
            current = .stopping(task, next: .idle)
        }
        if case .stopping(let task, next: .restart) = current { current = .stopping(task, next: .idle) }
        await settled()
    }

    /// Waits for the run in progress, and any it restarts, to end.
    func settled() async {
        while true {
            switch current {
            case .idle, .suspended: return
            case .running(let task), .stopping(let task, _): await task.value
            }
        }
    }

    private func launch() {
        current = .running(
            Task {
                await run()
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

    /// Reads batches until one of the run's ends.
    private func run() async {
        do {
            while isOn(), !Task.isCancelled {
                let batch = try await candidates(now().addingTimeInterval(-Self.reach), Self.batch)
                guard !batch.isEmpty else { return }
                var read: [Gist.Read] = []
                for candidate in batch {
                    guard !Task.isCancelled else { break }
                    let outcome =
                        Gist.isWanted(messageCount: candidate.messageCount, latest: candidate.latest)
                        ? await reader.gist(of: candidate.latest) : .none
                    read.append(Gist.Read(thread: candidate.thread, date: candidate.date, outcome: outcome))
                    if outcome == .later { break }
                }
                try await record(read)
                guard read.count == batch.count, !read.contains(where: { $0.outcome == .later }) else { return }
            }
        } catch {
            Self.log.error("Couldn't give the list its gists", error)
        }
    }
}
