import Foundation
import GRDB
import MailCore

/// A list of any length, bound to a statement as one JSON argument and read back with `json_each`. A `?` for each
/// value stops at SQLite's 32,766 arguments, which a long sync's threads can pass, and makes a new statement of
/// every length.
enum BoundList {
    /// The values of a list bound with `argument(_:)`, for `column IN (…)`.
    static let values = "SELECT value FROM json_each(?)"

    /// The account and thread of each key bound with `argument(_:)`, for `(accountID, threadID) IN (…)`. Thread IDs
    /// are only unique per account, so the pair is matched, as a row value: SQLite looks each up in the primary key,
    /// where a key glued together from both columns has it compute the key for every row of the table.
    static let threadKeys = "SELECT json_extract(value, '$[0]'), json_extract(value, '$[1]') FROM json_each(?)"

    static func argument(_ values: some Sequence<String>) throws -> String {
        String(decoding: try JSONEncoder().encode(Array(values)), as: UTF8.self)
    }

    static func argument(_ threads: some Sequence<ThreadSummary.ID>) throws -> String {
        String(decoding: try JSONEncoder().encode(threads.map { [$0.accountID.rawValue, $0.threadID] }), as: UTF8.self)
    }
}
