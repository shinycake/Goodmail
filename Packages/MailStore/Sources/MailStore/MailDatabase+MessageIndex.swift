import Foundation
public import GRDB
public import MailCore

extension MailDatabase: MessageIndexStore {
    public func record(_ entries: [MessageIndexEntry], account: AccountID) throws {
        guard !entries.isEmpty else { return }
        try write { db in
            for entry in entries {
                try MessageIndexRecord(entry, accountID: account.rawValue).save(db)
            }
        }
    }

    public func indexEntries(withKeys keys: [String], account: AccountID) throws -> [MessageIndexEntry] {
        try entries(account: account, where: .key, in: keys)
    }

    public func indexEntries(inThreads threadIDs: [String], account: AccountID) throws -> [MessageIndexEntry] {
        try entries(account: account, where: .threadID, in: threadIDs)
    }

    public func indexEntries(withInternetMessageIDs ids: [String], account: AccountID) throws -> [MessageIndexEntry] {
        try entries(account: account, where: .internetMessageID, in: ids)
    }

    public func forgetIndexEntries(withKeys keys: [String], account: AccountID) throws {
        guard !keys.isEmpty else { return }
        try write { db in
            try db.execute(
                sql: "DELETE FROM messageIndex WHERE accountID = ? AND key IN (\(BoundList.values))",
                arguments: [account.rawValue, try BoundList.argument(keys)])
        }
    }

    /// A column the index is asked by.
    private enum Lookup: String {
        case key, threadID, internetMessageID
    }

    private func entries(account: AccountID, where column: Lookup, in values: [String]) throws -> [MessageIndexEntry] {
        guard !values.isEmpty else { return [] }
        return try read { db in
            try MessageIndexRecord.fetchAll(
                db,
                sql: """
                    SELECT * FROM messageIndex
                    WHERE accountID = ? AND \(column.rawValue) IN (\(BoundList.values)) ORDER BY key
                    """,
                arguments: [account.rawValue, try BoundList.argument(values)]
            )
            .map(\.entry)
        }
    }
}

struct MessageIndexRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "messageIndex"

    var accountID: String
    var key: String
    var threadID: String
    var internetMessageID: String?

    init(_ entry: MessageIndexEntry, accountID: String) {
        self.accountID = accountID
        key = entry.key
        threadID = entry.threadID
        internetMessageID = entry.internetMessageID
    }

    var entry: MessageIndexEntry {
        MessageIndexEntry(key: key, threadID: threadID, internetMessageID: internetMessageID)
    }
}
