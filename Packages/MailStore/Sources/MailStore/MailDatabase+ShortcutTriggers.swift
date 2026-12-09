public import Foundation
import GRDB
public import MailCore

/// The Shortcuts triggers the reader turned on (`ShortcutTrigger`), one row each. The notification extension reads
/// them when it runs the rules on what a push brings, so they live here rather than in the app's settings.
extension MailDatabase {
    static func createShortcutTriggers(_ db: Database) throws {
        try db.create(table: "shortcutTrigger") { table in
            table.primaryKey("trigger", .text)
        }
    }

    public func shortcutTriggers() throws -> Set<ShortcutTrigger> {
        try read { db in
            // A trigger from a newer build this one doesn't know is left out, not run.
            let raw = try String.fetchAll(db, sql: "SELECT trigger FROM shortcutTrigger")
            return Set(raw.compactMap(ShortcutTrigger.init(rawValue:)))
        }
    }

    /// Makes `triggers` the ones turned on.
    public func setShortcutTriggers(_ triggers: Set<ShortcutTrigger>) throws {
        try write { db in
            try db.execute(sql: "DELETE FROM shortcutTrigger")
            for trigger in triggers {
                try db.execute(sql: "INSERT INTO shortcutTrigger (trigger) VALUES (?)", arguments: [trigger.rawValue])
            }
        }
    }
}
