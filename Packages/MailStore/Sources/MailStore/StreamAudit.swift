import GRDB
import Synchronization

/// Holds each stream to the tables it names (ADR-048), in tests. A stream that reads a table it didn't name would
/// miss that table's writes, and nothing else would say so. So a test sets an audit for its task: every stream
/// started under it also has its query run under GRDB's recording of what a query reads, when it starts and again
/// each time the test asks, as after a write that leads the query down another branch. A read outside the named
/// tables is a `Violation`, which the test reports.
///
/// It also hears from GRDB when each stream starts to follow its tables and each time a write reaches one, so a test
/// knows whether a write reached a stream without waiting for a value that may never come.
///
/// Outside a test no audit is set, and a stream only follows what it names.
final class StreamAudit: Sendable {
    /// The audit the streams started in this task answer to.
    @TaskLocal static var current: StreamAudit?

    /// A stream that read outside the tables it named, or whose reads couldn't be recorded.
    enum Violation: Hashable, Sendable, CustomStringConvertible {
        /// `read` is everything the query read, as GRDB describes a region.
        case readUndeclared(declared: Set<StoredTable>, read: String)
        case failed(declared: Set<StoredTable>, error: String)

        var description: String {
            switch self {
            case .readUndeclared(let declared, let read):
                "A stream that names \(Self.names(declared)) read \(read)"
            case .failed(let declared, let error):
                "The audit of a stream that names \(Self.names(declared)) failed: \(error)"
            }
        }

        private static func names(_ tables: Set<StoredTable>) -> String {
            tables.map(\.rawValue).sorted().joined(separator: ", ")
        }
    }

    private struct Watched {
        /// For each stream watched, runs its query again and says what it read outside its tables.
        var checks: [@Sendable () -> Violation?] = []
        var violations: Set<Violation> = []
    }

    private let watched = Mutex(Watched())

    /// An element each time a stream started under the audit begins to follow its tables. A stream's first value
    /// arrives before that, and GRDB reads a write made in between as the stream starts, whatever it follows.
    let following: AsyncStream<Void>
    private let followingBegan: AsyncStream<Void>.Continuation
    private let heard = Mutex(0)

    init() {
        (following, followingBegan) = AsyncStream.makeStream()
    }

    /// How many times a write has reached a stream started under the audit: one to a table the stream follows, or
    /// another process's, which reaches them all. Known as the write returns, since GRDB tells it from inside the
    /// commit, where the value the stream then reads arrives some time later.
    var writesHeard: Int { heard.withLock { $0 } }

    /// `observation`, a stream's own, telling the audit when it begins to follow its tables and when a write
    /// reaches it.
    func hearing<Reducer>(
        _ observation: ValueObservation<Reducer>
    ) -> ValueObservation<ValueReducers.Trace<Reducer>> {
        observation.handleEvents(
            willTrackRegion: { [followingBegan] _ in followingBegan.yield() },
            databaseDidChange: { [self] in heard.withLock { $0 += 1 } })
    }

    /// Checks what `fetch` reads in `pool` now, and again at each `violations()`.
    func watch<Value: Sendable>(
        _ fetch: @escaping @Sendable (Database) throws -> Value, declared tables: Set<StoredTable>,
        in pool: DatabasePool
    ) {
        let check: @Sendable () -> Violation? = {
            do {
                // Every table named, whole, takes in whatever a query read of it.
                let declared = try pool.read { db in
                    try tables.reduce(into: DatabaseRegion()) { $0.formUnion(try $1.region.databaseRegion(db)) }
                }
                // The first time a connection is asked about a table, SQLite opens every virtual table on it, and a
                // full-text table reads its own tables as it opens. GRDB asks for a query's sake, so it records
                // those reads as the query's, once on each connection. What a query reads itself it reads every
                // time, so a read outside the tables counts once it has outlasted every connection's first time.
                var read = try Self.region(read: fetch, in: pool)
                for _ in 0...pool.configuration.maximumReaderCount where declared.union(read) != declared {
                    read = try Self.region(read: fetch, in: pool)
                }
                return declared.union(read) == declared ? nil : .readUndeclared(declared: tables, read: "\(read)")
            } catch {
                return .failed(declared: tables, error: "\(error)")
            }
        }
        let violation = check()
        watched.withLock {
            $0.checks.append(check)
            if let violation { $0.violations.insert(violation) }
        }
    }

    /// Checks every stream watched once more, against the data as it is now, and returns every violation so far.
    func violations() -> Set<Violation> {
        let found = watched.withLock(\.checks).compactMap { $0() }
        return watched.withLock {
            $0.violations.formUnion(found)
            return $0.violations
        }
    }

    /// What one run of `fetch` reads. GRDB tells what a query reads only to an observation that finds its own tables,
    /// so one is started and stopped: it says what it will follow on the writer's queue, in work queued before
    /// `start` returns, and the empty write waits behind that.
    private static func region<Value: Sendable>(
        read fetch: @escaping @Sendable (Database) throws -> Value, in pool: DatabasePool
    ) throws -> DatabaseRegion {
        let outcome = Outcome()
        let observation = ValueObservation.tracking(fetch).handleEvents(willTrackRegion: { outcome.set(.read($0)) })
        let cancellable = observation.start(
            in: pool, scheduling: AtOnce(), onError: { outcome.set(.failed($0)) }, onChange: { _ in })
        pool.writeWithoutTransaction { _ in }
        cancellable.cancel()
        return try outcome.get()
    }

    /// What a recording has come to so far.
    private enum Recording {
        case nothingYet
        case read(DatabaseRegion)
        case failed(any Error)
    }

    /// Keeps the first thing a recording comes to: a later one comes of a write made before the observation stopped.
    private final class Outcome: Sendable {
        struct NothingRecorded: Error {}

        private let recording = Mutex(Recording.nothingYet)

        func set(_ outcome: Recording) {
            recording.withLock { recording in
                if case .nothingYet = recording { recording = outcome }
            }
        }

        func get() throws -> DatabaseRegion {
            switch recording.withLock({ $0 }) {
            case .nothingYet: throw NothingRecorded()
            case .read(let region): return region
            case .failed(let error): throw error
            }
        }
    }

    /// Reads the first value where the observation starts, and hands on every value where it is made: nothing waits
    /// for the values, only for what was read.
    private struct AtOnce: ValueObservationScheduler {
        func immediateInitialValue() -> Bool { true }
        func schedule(_ action: @escaping @Sendable () -> Void) { action() }
    }
}
