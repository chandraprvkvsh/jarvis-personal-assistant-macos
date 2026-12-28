import Foundation
import KitStore
import JarvisTrash

public struct Note: Identifiable, Equatable, Sendable { public var id: String; public var text: String; public var at: Date }
public struct Expense: Identifiable, Equatable, Sendable { public var id: String; public var amount: Double; public var currency: String; public var what: String; public var at: Date }
public struct Decision: Identifiable, Equatable, Sendable {
    public var id: String; public var text: String; public var confidence: Int?; public var at: Date; public var outcome: Bool?; public var resolvedAt: Date?
}
public struct Calibration: Equatable, Sendable {
    public var resolved: Int; public var hits: Int; public var avgConfidence: Double?      // percent
    public var enough: Bool { resolved >= 5 }
}

/// Notes, expenses and decisions in one owner-only SQLite file. Nothing here is health data; health sentences never arrive.
public final class JournalStore: @unchecked Sendable {
    let db: Database
    static let migrations = ["""
    CREATE TABLE notes(id TEXT PRIMARY KEY, text TEXT NOT NULL, at REAL NOT NULL);
    CREATE TABLE expenses(id TEXT PRIMARY KEY, amount REAL NOT NULL, currency TEXT NOT NULL, what TEXT NOT NULL, at REAL NOT NULL);
    CREATE TABLE decisions(id TEXT PRIMARY KEY, text TEXT NOT NULL, confidence INTEGER, at REAL NOT NULL, outcome INTEGER, resolved_at REAL);
    """, RowTrash.migration]
    public init(path: String) throws { db = try Database(path: path, migrations: Self.migrations) }
    static func clean(_ s: String, max: Int = 300) -> String {
        String(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }.map(String.init).joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines).prefix(max))
    }
    @discardableResult public func addNote(_ t: String, now: Date) throws -> Note {
        let c = Self.clean(t, max: 500); guard !c.isEmpty else { throw JournalError.empty }
        let n = Note(id: UUID().uuidString, text: c, at: now); try db.run("INSERT INTO notes VALUES(?,?,?)", [n.id, n.text, n.at]); return n
    }
    public func notes(matching q: String? = nil, limit: Int = 20) throws -> [Note] {
        let like = "%" + Self.clean(q ?? "").replacingOccurrences(of: "%", with: "").replacingOccurrences(of: "_", with: "") + "%"
        return try db.query("SELECT id,text,at FROM notes WHERE text LIKE ? COLLATE NOCASE ORDER BY at DESC LIMIT ?", [like, limit]) { Note(id: $0.string(0)!, text: $0.string(1)!, at: $0.date(2) ?? Date()) }
    }
    @discardableResult public func addExpense(amount: Double, currency: String, what: String, now: Date) throws -> Expense {
        guard amount > 0, amount < 1e9 else { throw JournalError.badAmount }
        let e = Expense(id: UUID().uuidString, amount: amount, currency: currency, what: Self.clean(what, max: 80), at: now)
        try db.run("INSERT INTO expenses VALUES(?,?,?,?,?)", [e.id, e.amount, e.currency, e.what, e.at]); return e
    }
    public func spending(since: Date) throws -> [(currency: String, total: Double, count: Int)] {
        try db.query("SELECT currency, SUM(amount), COUNT(*) FROM expenses WHERE at>=? GROUP BY currency ORDER BY 2 DESC", [since]) { ($0.string(0) ?? "", $0.double(1) ?? 0, $0.int(2) ?? 0) }
    }
    @discardableResult public func addDecision(_ t: String, confidence: Int?, now: Date) throws -> Decision {
        let c = Self.clean(t, max: 300); guard !c.isEmpty else { throw JournalError.empty }
        if let k = confidence, !(1...99).contains(k) { throw JournalError.badConfidence }
        let d = Decision(id: UUID().uuidString, text: c, confidence: confidence, at: now, outcome: nil, resolvedAt: nil)
        try db.run("INSERT INTO decisions(id,text,confidence,at) VALUES(?,?,?,?)", [d.id, d.text, d.confidence, d.at]); return d
    }
    static func dec(_ r: Row) -> Decision { Decision(id: r.string(0)!, text: r.string(1)!, confidence: r.int(2), at: r.date(3) ?? Date(), outcome: r.int(4).map { $0 != 0 }, resolvedAt: r.date(5)) }
    public func decisions(openOnly: Bool = false) throws -> [Decision] {
        try db.query("SELECT id,text,confidence,at,outcome,resolved_at FROM decisions \(openOnly ? "WHERE outcome IS NULL" : "") ORDER BY at DESC LIMIT 200", [], Self.dec)
    }
    public func resolve(matching q: String, rightCall: Bool, now: Date) throws -> Decision {
        let like = "%" + Self.clean(q, max: 100) + "%"
        let m = try db.query("SELECT id,text,confidence,at,outcome,resolved_at FROM decisions WHERE outcome IS NULL AND text LIKE ? COLLATE NOCASE ORDER BY at DESC", [like], Self.dec)
        guard !m.isEmpty else { throw JournalError.noDecision(q) }
        if m.count > 1 { throw JournalError.manyDecisions(m.prefix(3).map(\.text)) }
        try db.run("UPDATE decisions SET outcome=?, resolved_at=? WHERE id=?", [rightCall ? 1 : 0, now, m[0].id])
        var d = m[0]; d.outcome = rightCall; d.resolvedAt = now; return d
    }
    public func calibration() throws -> Calibration {
        let rows = try db.query("SELECT confidence, outcome FROM decisions WHERE outcome IS NOT NULL", []) { (conf: $0.int(0), ok: ($0.int(1) ?? 0) != 0) }
        let confs = rows.compactMap(\.conf)
        return Calibration(resolved: rows.count, hits: rows.filter(\.ok).count, avgConfidence: confs.isEmpty ? nil : Double(confs.reduce(0, +)) / Double(confs.count))
    }
    public func weekCounts(since: Date) throws -> (notes: Int, decisions: Int, expenses: Int) {
        func n(_ t: String, _ col: String = "at") throws -> Int { try db.query("SELECT COUNT(*) FROM \(t) WHERE \(col)>=?", [since]) { $0.int(0) ?? 0 }.first ?? 0 }
        return (try n("notes"), try n("decisions"), try n("expenses"))
    }
}
public enum JournalError: Error, Equatable { case empty, badAmount, badConfidence, noDecision(String), manyDecisions([String]) }
