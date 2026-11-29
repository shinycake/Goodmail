import Foundation
import GRDB
import Synchronization
import Testing

@testable import MailStore

/// The app and its extensions open the store each for itself, so after an update two of them can find it at the old
/// schema at once. Two handles on one file stand in for them.
struct ConcurrentMigrationTests {
    private let url = FileManager.default.temporaryDirectory
        .appending(path: "ConcurrentMigrationTests-\(UUID().uuidString)")
        .appending(path: "mail.sqlite")

    /// A handle as a process opening the store holds it. `whenKeptWaiting` runs each time it finds the write lock
    /// taken, where `MailDatabase` waits up to five seconds.
    private func handle(whenKeptWaiting: @escaping @Sendable () -> Void = {}) throws -> DatabasePool {
        var configuration = Configuration()
        configuration.prepareDatabase(MailDatabase.prepare)
        configuration.busyMode = .callback { _ in
            whenKeptWaiting()
            Thread.sleep(forTimeInterval: 0.001)
            return true
        }
        return try DatabasePool(path: url.path, configuration: configuration)
    }

    /// The first process is in the middle of v41 when the second opens the store: the second reads that v41 isn't
    /// applied, waits for the write lock, and then finds everything v41 makes already there.
    @Test(.timeLimit(.minutes(1))) func aStoreOpenedWhileAnotherProcessMigratesItStillOpens() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let first = try handle()
        try MailDatabase.startIncrementalIfNew(first)
        try MailDatabase.migrator.migrate(first, upTo: "v40-accounts-revision")

        let secondIsWaiting = DispatchSemaphore(value: 0)
        let second = try handle(whenKeptWaiting: { secondIsWaiting.signal() })
        let secondOpened = DispatchSemaphore(value: 0)
        let outcome = Mutex<Result<Void, any Error>?>(nil)

        try first.writeWithoutTransaction { db in
            // v41 as the migrator runs it, held open until the second handle is known to be waiting behind it.
            try db.execute(sql: "BEGIN IMMEDIATE")
            DispatchQueue.global().async {
                let result = Result { try MailDatabase.migrateToCurrent(second) }
                outcome.withLock { $0 = result }
                secondOpened.signal()
            }
            secondIsWaiting.wait()
            try MailDatabase.indexCountsAndNarrowTriggers(db)
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v41-counts-and-triggers')")
            try db.execute(sql: "COMMIT")
        }
        secondOpened.wait()

        try #require(outcome.withLock { $0 }).get()
        #expect(try second.read { db in try MailDatabase.migrator.hasCompletedMigrations(db) })
    }

    /// Trying again is for another process's migration, not a way past a broken one.
    @Test func aMigrationThatFailsByItselfStillFailsTheOpen() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let pool = try handle()
        try MailDatabase.migrator.migrate(pool, upTo: "v40-accounts-revision")
        // In v41's way, with v41 not applied, so every attempt meets it.
        try pool.write { db in try db.execute(sql: "CREATE INDEX thread_unread ON thread(accountID)") }

        #expect(throws: DatabaseError.self) { try MailDatabase.migrateToCurrent(pool) }
    }
}
