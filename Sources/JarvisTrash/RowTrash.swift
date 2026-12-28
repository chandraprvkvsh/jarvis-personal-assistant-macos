import Foundation
import KitStore

/// Deleted rows of a module's own file, kept 30 days so they can be restored. Every deletion of the user's words goes through `move`.
public enum RowTrash {
    public static let table = "trash", days = 30.0
    /// `links`: rows that pointed at the deleted one, as [[table, column, id]]; deleting it clears those pointers.
    public static let migration = "CREATE TABLE trash(id TEXT PRIMARY KEY, source TEXT NOT NULL, row TEXT NOT NULL, links TEXT NOT NULL DEFAULT '[]', deleted_at REAL NOT NULL);"

    public struct Item: Sendable { public let id: String, source: String, words: String
        /// The contact a logged call belongs to.
        public let contact: String? }

    private static func columns(_ db: Database, _ t: String) throws -> [String] { try db.query("SELECT name FROM pragma_table_info(?)", [t]) { $0.string(0) ?? "" } }

    /// `links` are the tables and columns that refer to this row. Call it inside a transaction when other changes belong to it.
    public static func move(_ db: Database, from source: String, id: String, now: Date, links: [(table: String, column: String)] = []) throws {
        var refs: [[String]] = []
        for l in links { refs += try db.query("SELECT id FROM \(l.table) WHERE \(l.column) = ?", [id]) { [l.table, l.column, $0.string(0) ?? ""] } }
        let object = try columns(db, source).map { "'\($0)', \($0)" }.joined(separator: ", ")
        let json = String(decoding: try JSONEncoder().encode(refs), as: UTF8.self)
        try db.run("INSERT INTO trash(id, source, row, links, deleted_at) SELECT ?, '\(source)', json_object(\(object)), ?, ? FROM \(source) WHERE id = ?", [UUID().uuidString, json, now, id])
        try db.run("DELETE FROM \(source) WHERE id = ?", [id])
        try purge(db, now: now)
    }
    /// Newest first. `words` is what a person would name it by.
    public static func items(_ db: Database) throws -> [Item] {
        try db.query("SELECT id, source, row FROM trash ORDER BY deleted_at DESC, rowid DESC") { r in
            let o = (try? JSONSerialization.jsonObject(with: Data((r.string(2) ?? "").utf8))) as? [String: Any] ?? [:]
            let words = ["name", "title", "program", "kind", "text", "what"].compactMap { o[$0] as? String }.filter { !$0.isEmpty }.joined(separator: " ")
            return Item(id: r.string(0) ?? "", source: r.string(1) ?? "", words: words, contact: o["contact_id"] as? String)
        }
    }
    /// False when something of the same name was saved since; it then stays in the trash.
    public static func restore(_ db: Database, _ id: String) throws -> Bool {
        guard let (source, links) = try db.query("SELECT source, links FROM trash WHERE id = ?", [id], { ($0.string(0) ?? "", $0.string(1) ?? "[]") }).first else { return false }
        let c = try columns(db, source)
        // Contacts and deals have no unique name of their own to refuse a second one.
        if let name = ["contacts": "name", "deals": "title"][source],
           try !db.query("SELECT 1 FROM \(source) s JOIN trash t ON t.id = ? WHERE s.\(name) = json_extract(t.row, '$.\(name)') COLLATE NOCASE AND s.org_id IS json_extract(t.row, '$.org_id') AND s.created_at >= t.deleted_at", [id], { _ in true }).isEmpty { return false }
        try db.run("INSERT OR IGNORE INTO \(source)(\(c.joined(separator: ", "))) SELECT \(c.map { "json_extract(row, '$.\($0)')" }.joined(separator: ", ")) FROM trash WHERE id = ?", [id])
        guard db.changes == 1 else { return false }
        for l in (try? JSONDecoder().decode([[String]].self, from: Data(links.utf8))) ?? [] where l.count == 3 {
            // A row that was deleted after this one waits in the trash without its pointer.
            try db.run("UPDATE trash SET row = json_set(row, '$.\(l[1])', (SELECT json_extract(row, '$.id') FROM trash WHERE id = ?)) WHERE source = ? AND json_extract(row, '$.id') = ? AND json_extract(row, '$.\(l[1])') IS NULL", [id, l[0], l[2]])
            try db.run("UPDATE \(l[0]) SET \(l[1]) = (SELECT json_extract(row, '$.id') FROM trash WHERE id = ?) WHERE id = ? AND \(l[1]) IS NULL", [id, l[2]])
        }
        try db.run("DELETE FROM trash WHERE id = ?", [id])
        return true
    }
    public static func purge(_ db: Database, now: Date) throws { try db.run("DELETE FROM trash WHERE deleted_at < ?", [now.addingTimeInterval(-days * 86400)]) }
    /// Whether `purge` would delete anything.
    public static func hasOld(_ db: Database, now: Date) throws -> Bool { try !db.query("SELECT 1 FROM trash WHERE deleted_at < ? LIMIT 1", [now.addingTimeInterval(-days * 86400)], { _ in true }).isEmpty }
}
