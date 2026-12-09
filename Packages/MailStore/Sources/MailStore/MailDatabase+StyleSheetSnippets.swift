import Foundation
import GRDB
import MailCore

extension MailDatabase {
    /// IMAP snippets stored before the provider waited for a mail's HTML part when its plain part is that HTML with
    /// only the tags taken out, as App Store Connect sends, which made them the page's title and style sheet. Each
    /// such thread takes the snippet of its newest message when that one is cached, read whole, or none: an empty
    /// line reads better than CSS, and the thread's next change fetches its snippet again. An older cached message's
    /// words would sit under the newest one's sender and time. The sync state stays, so push alerts carry on before
    /// the app next runs, as `repairSnippets` explains.
    static func repairStyleSheetSnippets(_ db: Database) throws {
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT thread.accountID, thread.id, thread.snippet,
                    (SELECT content FROM message
                     WHERE message.accountID = thread.accountID AND message.threadID = thread.id
                        AND message.date = thread.date
                     ORDER BY rowid DESC LIMIT 1) AS newest
                FROM thread JOIN account ON account.id = thread.accountID
                WHERE account.service IN ('icloud', 'imap') AND thread.snippet LIKE '%{%'
                """)
        let decoder = JSONDecoder()
        for row in rows {
            guard SnippetText.isStyleSheet(row["snippet"]) else { continue }
            let newest: String? = row["newest"]
            let cached = newest.flatMap { try? decoder.decode(Message.self, from: Data($0.utf8)).snippet }
            try db.execute(
                sql: "UPDATE thread SET snippet = ? WHERE accountID = ? AND id = ?",
                arguments: [
                    cached.flatMap { SnippetText.isStyleSheet($0) ? nil : $0 } ?? "", row["accountID"], row["id"],
                ])
        }
    }
}
