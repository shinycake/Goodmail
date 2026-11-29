import Dispatch
import GRDB

/// What follows the stored mail as it changes: the streams every screen, the badge and the alarms read. Both ways to
/// hold the database have them, the blocking `MailDatabase` for actors and extensions and the `OffMainDatabase` for
/// the main actor, since a stream reads on GRDB's queues and only delivers on the main queue (ADR-043).
public protocol MailFollowing: Sendable {
    /// The database the streams follow.
    var followed: FollowedStore { get }
}

extension OffMainDatabase: MailFollowing {
    public var followed: FollowedStore { blocking.followed }
}

extension MailDatabase: MailFollowing {}

/// Follows queries on the database, for the streams of `MailFollowing`; nothing else reads through it.
public struct FollowedStore: Sendable {
    private let pool: DatabasePool

    init(pool: DatabasePool) {
        self.pool = pool
    }

    /// Follows a query, delivering on the main queue until the stream is dropped. Emits now, then each time the
    /// result changes, from this process or another.
    ///
    /// `tables` is every table `fetch` can ever read (`StoredTable`). They never change, so GRDB reads the query
    /// again on a reader connection, after the write that touched one of them returned, and reads once for a burst of
    /// writes (ADR-047). A query left to find its own tables is read on the writer's queue inside every such write,
    /// which then waits for each stream in turn. The query never runs on the main thread.
    func observe<Value: Equatable & Sendable>(
        reading tables: Set<StoredTable>, _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncThrowingStream<Value, any Error> {
        let observation = ValueObservation.tracking(regions: tables.map(\.region), fetch: fetch).removeDuplicates()
        // In a test that audits its streams (`StreamAudit`); the app has none.
        guard let audit = StreamAudit.current else { return stream(of: observation) }
        audit.watch(fetch, declared: tables, in: pool)
        return stream(of: audit.hearing(observation))
    }

    /// The observation's values as a stream, read off the main thread and delivered on the main queue.
    private func stream<Reducer: ValueReducer>(
        of observation: ValueObservation<Reducer>
    ) -> AsyncThrowingStream<Reducer.Value, any Error> where Reducer.Value: Sendable {
        AsyncThrowingStream { continuation in
            let cancellable = observation.start(
                in: pool,
                scheduling: .async(onQueue: .main),
                onError: { continuation.finish(throwing: $0) },
                onChange: { continuation.yield($0) }
            )
            continuation.onTermination = { _ in cancellable.cancel() }
        }
    }
}
