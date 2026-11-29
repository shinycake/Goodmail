import GRDB

@testable import MailStore

/// The plan SQLite makes for each statement some work runs, as `EXPLAIN QUERY PLAN` tells it: what holds a query to
/// the index it was written for, whatever the code that builds it looks like.
struct QueryPlan: CustomStringConvertible {
    /// The statement, with its arguments in place.
    let sql: String
    /// One line for each step.
    let steps: [String]

    var description: String { ([sql] + steps.map { "    " + $0 }).joined(separator: "\n") }

    /// Whether a step reads every row of `table` or of one of its indexes other than `index`.
    func scans(_ table: String, exceptThrough index: String? = nil) -> Bool {
        steps.contains { step in
            (step == "SCAN \(table)" || step.hasPrefix("SCAN \(table) "))
                && index.map { !step.hasSuffix("INDEX \($0)") } != false
        }
    }

    /// Whether SQLite sorts or groups in a table of its own, where an index would have had the rows in order.
    var sorts: Bool { steps.contains { $0.contains("TEMP B-TREE") } }

    /// Whether a step reads `table` through `index`.
    func reads(_ table: String, through index: String) -> Bool {
        steps.contains { step in
            (step.hasPrefix("SCAN \(table) ") || step.hasPrefix("SEARCH \(table) ")) && step.contains("INDEX \(index)")
        }
    }

    /// The plans of the statements `work` runs on `db` that read or change rows, in order.
    static func plans(_ db: Database, of work: () throws -> Void) throws -> [QueryPlan] {
        try statements(db, of: work, as: \.expandedSQL).map { sql in
            QueryPlan(sql: sql, steps: try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql).map { $0["detail"] })
        }
    }

    /// The statements `work` runs on `db` that read or change rows, as written, with a `?` for each argument.
    static func texts(_ db: Database, of work: () throws -> Void) throws -> [String] {
        try statements(db, of: work, as: \.sql)
    }

    private static func statements(
        _ db: Database, of work: () throws -> Void, as text: @escaping (Database.TraceEvent.Statement) -> String
    ) throws -> [String] {
        var statements: [String] = []
        db.trace(options: .statement) { event in
            if case .statement(let statement) = event { statements.append(text(statement)) }
        }
        defer { db.trace(options: []) }
        try work()
        return statements.filter { ["SELECT", "DELETE", "UPDATE", "INSERT"].contains(where: $0.hasPrefix) }
    }
}
