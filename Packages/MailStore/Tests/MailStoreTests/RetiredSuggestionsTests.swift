import Foundation
import GRDB
import Testing

@testable import MailStore

/// The Inbox's batch suggestions were removed: their tables go, from a database that had them too.
struct RetiredSuggestionsTests {
    @Test func theSuggestionTablesAreDropped() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "RetiredSuggestionsTests-\(UUID().uuidString)").appending(path: "mail.sqlite")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A database from the builds that had them, migrated as far as v48, with the tables they left.
        let queue = try DatabaseQueue(path: url.path)
        try MailDatabase.migrator.migrate(queue, upTo: "v48-triage-signals")
        try queue.write { db in
            try db.execute(sql: "CREATE TABLE threadTriage (accountID TEXT, threadID TEXT)")
            try db.execute(sql: "CREATE TABLE suggestionDismissal (accountID TEXT, threadID TEXT)")
        }
        try queue.close()
        let database = try MailDatabase(url: url)
        let tables = try database.read {
            try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(!tables.contains("threadTriage"))
        #expect(!tables.contains("suggestionDismissal"))
    }
}
