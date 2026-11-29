import Foundation
import GRDB
import Testing

@testable import MailStore

/// What v41 costs a database from before it, by how many label rows it holds (ADR-048): the time the first process to
/// open the store after the update spends migrating, which any other process opening it meanwhile waits out, and
/// how much the write-ahead log grows. It prints its numbers and holds them to nothing.
///
/// It runs only with `GOODMAIL_PERF` set, as the app's performance tests do, and alone
/// (`GOODMAIL_PERF=1 swift test --filter LabelUnreadMigrationCostTests`). Its sizes are timed one after another, so
/// none is timed while another is being filled.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["GOODMAIL_PERF"] != nil), .serialized)
struct LabelUnreadMigrationCostTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let labels = ["INBOX", "CATEGORY_UPDATES", "Label_1", "Label_2", "IMPORTANT"]

    private static func pool(at url: URL) throws -> DatabasePool {
        var configuration = Configuration()
        configuration.prepareDatabase(MailDatabase.prepare)
        return try DatabasePool(path: url.path, configuration: configuration)
    }

    private static func megabytes(at path: String) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0) / 1_048_576
    }

    /// A database at v40 with `threads` threads, a quarter unread, each under five labels.
    private static func fill(_ pool: DatabasePool, threads: Int) throws {
        try pool.write { db in
            try db.execute(
                sql: "INSERT INTO account (id, email, color, createdAt) VALUES ('a1', 'me@example.com', 'teal', ?)",
                arguments: [now])
        }
        for chunk in stride(from: 0, to: threads, by: 5000) {
            try pool.write { db in
                let thread = try db.makeStatement(
                    sql: """
                        INSERT INTO thread (accountID, id, subject, snippet, senderAddress, date, isUnread, messageCount)
                        VALUES ('a1', ?, 'A subject of ordinary length',
                            'A snippet of ordinary length, a line or so', 'a@example.com', ?, ?, 1)
                        """)
                let label = try db.makeStatement(
                    sql: "INSERT INTO threadLabel (accountID, threadID, labelID, date) VALUES ('a1', ?, ?, ?)")
                for index in chunk..<min(chunk + 5000, threads) {
                    // Hex of a scrambled number, as Gmail's thread IDs are: not in the order they arrive.
                    let id = String((UInt64(index) &* 0x9E37_79B9_7F4A_7C15) >> 4, radix: 16)
                    let date = now.addingTimeInterval(Double(index) * 37)
                    try thread.execute(arguments: [id, date, index % 4 == 0])
                    for name in labels { try label.execute(arguments: [id, name, date]) }
                }
            }
        }
    }

    @Test(.timeLimit(.minutes(10)), arguments: [60_000, 200_000, 500_000])
    func printsWhatTheMigrationCosts(labelRows: Int) throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "LabelUnreadMigrationCostTests-\(UUID().uuidString)")
            .appending(path: "mail.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let filled = try Self.pool(at: url)
        try MailDatabase.startIncrementalIfNew(filled)
        try MailDatabase.migrator.migrate(filled, upTo: "v40-accounts-revision")
        try Self.fill(filled, threads: labelRows / Self.labels.count)
        _ = try filled.writeWithoutTransaction { db in try db.checkpoint(.truncate) }
        try filled.close()
        let before = Self.megabytes(at: url.path)

        let reopened = try Self.pool(at: url)
        let took = try ContinuousClock().measure { try MailDatabase.migrator.migrate(reopened) }

        let seconds = Double(took.components.seconds) + Double(took.components.attoseconds) / 1e18
        print(
            """
            v41 over \(labelRows) label rows: \((seconds * 1000).rounded() / 1000) s, the log grew to \
            \(Self.megabytes(at: url.path + "-wal")) MB beside a file of \(before) MB
            """)
        try reopened.close()
    }
}
