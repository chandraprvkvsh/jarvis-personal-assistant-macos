import Foundation
import KitStore
import JarvisTrash

/// Remembers what every row looked like before a change, so one spoken request can be taken back exactly, whatever code made it.
/// Temporary triggers on one connection fill temporary tables; both live in memory and end with the process. Only changes made inside
/// `record` through that connection are kept. A row that somebody changed afterwards is never overwritten: `undo` throws instead.
final class RowLedger {
    enum Failure: Error { case changedSince }
    private let db: Database
    private let tables: [(name: String, columns: String)]
    private var step = 0
    private static let kept = 50

    init(_ db: Database) throws {
        self.db = db
        try db.exec("PRAGMA temp_store=MEMORY; CREATE TEMP TABLE IF NOT EXISTS ledger_step(n INTEGER NOT NULL);")
        try db.exec("DELETE FROM ledger_step; INSERT INTO ledger_step VALUES(0);")
        let names = try db.query("SELECT name FROM main.sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'") { $0.string(0) ?? "" }
        tables = try names.map { t in
            let cols = try db.query("SELECT name FROM pragma_table_info(?)", [t]) { "\"\($0.string(0) ?? "")\"" }
            return (t, cols.joined(separator: ","))
        }
        for (t, cols) in tables {
            func row(_ side: String) -> String { cols.split(separator: ",").map { "\(side).\($0)" }.joined(separator: ",") }
            try db.exec("CREATE TEMP TABLE ledger_\(t) AS SELECT 0 AS lg_n, 0 AS lg_step, '' AS lg_op, * FROM main.\(t) WHERE 0;")
            for (event, op, side) in [("INSERT", "i", "NEW"), ("UPDATE", "u", "OLD"), ("DELETE", "d", "OLD")] {
                try db.exec("""
                CREATE TEMP TRIGGER ledger_\(t)_\(op) AFTER \(event) ON main.\(t) WHEN (SELECT n FROM ledger_step) > 0 BEGIN
                  INSERT INTO ledger_\(t)(lg_n,lg_step,lg_op,\(cols)) SELECT (SELECT COALESCE(MAX(lg_n),0)+1 FROM ledger_\(t)), n, '\(op)', \(row(side)) FROM ledger_step;
                END;
                """)
            }
        }
    }

    /// Runs `body` and returns the number of the step to undo, or nil when it changed nothing. When `body` throws, what it did is taken back.
    func record<T>(_ body: () throws -> T) throws -> (T, Int?) {
        step += 1
        let mine = step
        try db.run("UPDATE ledger_step SET n=?", [mine])
        let out: T
        do { out = try db.transaction(body) } catch { try? db.run("UPDATE ledger_step SET n=0"); throw error }
        try db.run("UPDATE ledger_step SET n=0")
        var changed = false
        for (t, cols) in tables {
            guard try !ids(t, mine).isEmpty else { continue }
            changed = true
            try db.run("INSERT INTO ledger_\(t)(lg_n,lg_step,lg_op,\(cols)) SELECT 0, ?, 'after', \(cols) FROM main.\(t) WHERE id IN (SELECT id FROM ledger_\(t) WHERE lg_step=?)", [mine, mine])
            try db.run("DELETE FROM ledger_\(t) WHERE lg_step<=?", [mine - Self.kept])
        }
        return (out, changed ? mine : nil)
    }

    private func ids(_ t: String, _ step: Int) throws -> [String] {
        try db.query("SELECT DISTINCT id FROM ledger_\(t) WHERE lg_step=? AND lg_op<>'after'", [step]) { $0.string(0) ?? "" }
    }

    /// Throws when a row of that step is no longer as the step left it.
    func check(_ step: Int) throws {
        for (t, cols) in tables where try !ids(t, step).isEmpty {
            let now = "SELECT \(cols) FROM main.\(t) WHERE id IN (SELECT id FROM ledger_\(t) WHERE lg_step=?1)", after = "SELECT \(cols) FROM ledger_\(t) WHERE lg_step=?1 AND lg_op='after'"
            for (a, b) in [(now, after), (after, now)] where try !db.query("\(a) EXCEPT \(b)", [step], { _ in true }).isEmpty { throw Failure.changedSince }
        }
    }

    /// Puts every row of that step back, or none.
    func undo(_ step: Int, now: Date) throws {
        try db.transaction {
            try db.exec("PRAGMA defer_foreign_keys=ON;")
            var touched: [(String, String, [String])] = []
            for (t, cols) in tables {
                let ids = try ids(t, step)
                guard !ids.isEmpty else { continue }
                touched.append((t, cols, ids))
            }
            try check(step)
            for (t, cols, ids) in touched {
                for id in ids {
                    let first = "FROM ledger_\(t) WHERE lg_step=?1 AND id=?2 AND lg_op<>'after' ORDER BY lg_n LIMIT 1"
                    let created = try db.query("SELECT lg_op \(first)", [step, id]) { $0.string(0) == "i" }.first ?? true
                    let exists = try !db.query("SELECT 1 FROM main.\(t) WHERE id=?", [id], { _ in true }).isEmpty
                    if created {
                        // Taking back something that was just logged is a deletion as well.
                        // What came out of the trash goes back as the row it was there, links and all, which this step's record of the trash does; a second copy would be found first.
                        let restored = try t != RowTrash.table && tables.contains { $0.name == RowTrash.table }
                            && !db.query("SELECT 1 FROM ledger_\(RowTrash.table) WHERE lg_step=?1 AND lg_op='d' AND source=?2 AND json_extract(row,'$.id')=?3", [step, t, id], { _ in true }).isEmpty
                        if t == RowTrash.table || restored { try db.run("DELETE FROM main.\(t) WHERE id=?", [id]) } else { try RowTrash.move(db, from: t, id: id, now: now) }
                    }
                    else if exists { try db.run("UPDATE main.\(t) SET (\(cols)) = (SELECT \(cols) \(first)) WHERE id=?2", [step, id]) }
                    else { try db.run("INSERT INTO main.\(t)(\(cols)) SELECT \(cols) \(first)", [step, id]) }
                }
            }
        }
        for (t, _) in tables { try db.run("DELETE FROM ledger_\(t) WHERE lg_step=?", [step]) }
    }
}
