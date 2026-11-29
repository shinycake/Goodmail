import Foundation
import GRDB
import MailCore

extension MailDatabase {
    /// Stored messages with their pictures placed as `MIMEPart.content()` places them now: inline where the body
    /// shows them, listed where it doesn't (`InlineImages.placed`). Messages are re-placed as they are read, so the
    /// reader was right already; this is for the queries that read the stored flag, as the "has attachments" filter
    /// does. Only messages with a part that has a `Content-ID` are read, a page at a time, as the Notification
    /// Service Extension can be the process that migrates, with little memory to spare.
    static func placeStoredPictures(_ db: Database) throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var after: Int64 = 0
        while true {
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT rowid, content FROM message
                    WHERE rowid > ? AND EXISTS (
                        SELECT 1 FROM json_each(message.content, '$.attachments') AS file
                        WHERE json_extract(file.value, '$.contentID') IS NOT NULL)
                    ORDER BY rowid LIMIT 500
                    """,
                arguments: [after])
            guard let last = rows.last else { return }
            after = last["rowid"]
            for row in rows {
                let content: String = row["content"]
                // A message this build can't read is left as it is, for a build that reads it.
                guard let stored = try? decoder.decode(StoredFiles.self, from: Data(content.utf8)),
                    let message = try? decoder.decode(Message.self, from: Data(content.utf8)),
                    message.attachments != stored.attachments
                else { continue }
                let placed = String(decoding: try encoder.encode(message), as: UTF8.self)
                try db.execute(
                    sql: "UPDATE message SET content = ?, size = size + ? WHERE rowid = ?",
                    arguments: [placed, placed.utf8.count - content.utf8.count, row["rowid"] as Int64])
            }
        }
    }
}

/// A stored message's files as they were stored, before reading the message places them again.
private struct StoredFiles: Decodable {
    let attachments: [Attachment]
}
