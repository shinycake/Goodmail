public import Foundation

/// Gives the conversations the list shows gists, a few at a time in the background, once their messages are stored.
/// A run ends when nothing is left to read, when the model can't answer now (the conversation comes back next run),
/// when gists are turned off, or when it's cancelled; `BackgroundPass` says when runs go.
public struct GistMaker: Sendable {
    /// The most read before what they came to is kept.
    public static let batch = 8
    /// How far back the conversations read go: older mail has been looked at already.
    public static let reach: TimeInterval = 3 * 24 * 3600

    private let pass: BackgroundPass
    private static let log = MailLog(category: "gists")

    public init(
        reader: any GistReader, isOn: @escaping @Sendable () -> Bool, now: @escaping @Sendable () -> Date = { .now },
        candidates: @escaping @Sendable (_ since: Date, _ limit: Int) async throws -> [Gist.Candidate],
        record: @escaping @Sendable ([Gist.Read]) async throws -> Void
    ) {
        pass = BackgroundPass {
            await Self.step(reader: reader, isOn: isOn, now: now, candidates: candidates, record: record)
        }
    }

    /// Runs unless a run is already going, or it's suspended.
    public func start() async { await pass.start() }
    /// Stops the run in progress, and nothing runs until `resume()`: the app is leaving the foreground.
    public func suspend() async { await pass.suspend() }
    /// The app is back in the foreground: starting runs again.
    public func resume() async { await pass.resume() }
    /// Cancels the run in progress and waits for it to end, so nothing it read is kept after: as when gists are
    /// turned off and the ones kept are forgotten.
    public func stop() async { await pass.stop() }
    /// Waits for the run in progress, and any it restarts, to end.
    func settled() async { await pass.settled() }

    /// Reads one batch, and says whether another may follow.
    private static func step(
        reader: any GistReader, isOn: @Sendable () -> Bool, now: @Sendable () -> Date,
        candidates: @Sendable (_ since: Date, _ limit: Int) async throws -> [Gist.Candidate],
        record: @Sendable ([Gist.Read]) async throws -> Void
    ) async -> BackgroundPass.Step {
        guard isOn() else { return .done }
        do {
            let batch = try await candidates(now().addingTimeInterval(-reach), Self.batch)
            guard !batch.isEmpty else { return .done }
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
            return read.count == batch.count && !read.contains { $0.outcome == .later } ? .more : .done
        } catch {
            log.error("Couldn't give the list its gists", error)
            return .done
        }
    }
}
