public import Foundation

/// Reads the Inbox's conversations for its suggestions in the background (ADR-058): first by rules, a batch at a time,
/// until every conversation in reach is read at its current date; then, while Apple's model may be used, by the model,
/// a few at a time. A run ends when nothing is left, when the model can't answer now (the conversation waits for the
/// next run), when the suggestions are turned off, or when it's cancelled; `BackgroundPass` says when runs go.
public struct TriageMaker: Sendable {
    /// How many conversations the rules read before what they made is kept: they're quick.
    public static let ruleBatch = 40
    /// How many the model reads before what it made is kept.
    public static let modelBatch = 8

    /// Where the maker reads conversations from and keeps what it made of them.
    public struct Store: Sendable {
        let candidates: @Sendable (_ limit: Int) async throws -> [Triage.Candidate]
        let recordRuled: @Sendable ([Triage.Ruled]) async throws -> Void
        let pending: @Sendable (_ limit: Int) async throws -> [Triage.Pending]
        let recordRead: @Sendable ([Triage.Read]) async throws -> Void

        public init(
            candidates: @escaping @Sendable (_ limit: Int) async throws -> [Triage.Candidate],
            recordRuled: @escaping @Sendable ([Triage.Ruled]) async throws -> Void,
            pending: @escaping @Sendable (_ limit: Int) async throws -> [Triage.Pending],
            recordRead: @escaping @Sendable ([Triage.Read]) async throws -> Void
        ) {
            self.candidates = candidates
            self.recordRuled = recordRuled
            self.pending = pending
            self.recordRead = recordRead
        }
    }

    /// Whether the suggestions are on, and whether Apple's model may read for them.
    public enum Use: Sendable {
        case off
        case rulesOnly
        case withModel
    }

    private let pass: BackgroundPass
    private static let log = MailLog(category: "suggestions")

    /// Markup without a time zone is read in `timeZone()`'s.
    public init(
        reader: any TriageReader, use: @escaping @Sendable () -> Use,
        timeZone: @escaping @Sendable () -> TimeZone = { .autoupdatingCurrent }, store: Store
    ) {
        pass = BackgroundPass {
            await Self.step(reader: reader, use: use(), timeZone: timeZone(), store: store)
        }
    }

    /// Runs unless a run is already going, or it's suspended.
    public func start() async { await pass.start() }
    /// Stops the run in progress, and nothing runs until `resume()`: the app is leaving the foreground.
    public func suspend() async { await pass.suspend() }
    /// The app is back in the foreground: starting runs again.
    public func resume() async { await pass.resume() }
    /// Cancels the run in progress and waits for it to end, so nothing it read is kept after: as when the suggestions
    /// are turned off and what they kept is forgotten.
    public func stop() async { await pass.stop() }
    /// Waits for the run in progress, and any it restarts, to end.
    func settled() async { await pass.settled() }

    /// Reads one batch by rules, or else by the model, and says whether another may follow.
    private static func step(reader: any TriageReader, use: Use, timeZone: TimeZone, store: Store) async
        -> BackgroundPass.Step
    {
        do {
            switch use {
            case .off: return .done
            case .rulesOnly, .withModel:
                let candidates = try await store.candidates(ruleBatch)
                if !candidates.isEmpty {
                    try await store.recordRuled(candidates.map { Triage.ruled($0, timeZone: timeZone) })
                    return .more
                }
            }
            guard case .withModel = use else { return .done }
            let pending = try await store.pending(modelBatch)
            guard !pending.isEmpty else { return .done }
            var read: [Triage.Read] = []
            for conversation in pending {
                guard !Task.isCancelled else { break }
                let outcome = await reader.triage(of: conversation.latest)
                read.append(Triage.Read(thread: conversation.thread, date: conversation.date, outcome: outcome))
                if outcome == .later { break }
            }
            try await store.recordRead(read)
            return read.count == pending.count && !read.contains { $0.outcome == .later } ? .more : .done
        } catch {
            log.error("Couldn't read the Inbox for its suggestions", error)
            return .done
        }
    }
}
