import Foundation
import KitStore
import KitRituals

public struct PersonCount: Equatable, Sendable {
    public var dates = 0, evenings = 0, appreciations = 0
    public var total: Int { dates + evenings + appreciations }
}

/// `rituals.sqlite`: personal dates, evening answers, appreciations, and what was already said when. One owner-only file, made on first use.
/// Everything about people is relationship data: it is never sent to a model and spoken with names only after a switch at the keyboard.
public final class RitualStore: @unchecked Sendable {
    public static let fileName = "rituals.sqlite"
    /// The stored name for "our" and "my".
    static let own = "Your"
    /// Numbered: entry n takes the schema from version n to n + 1. Never edit one that has shipped; add the next.
    static let migrations = ["""
    CREATE TABLE dates(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, kind TEXT NOT NULL, label TEXT NOT NULL DEFAULT '', month INTEGER NOT NULL, day INTEGER NOT NULL, year INTEGER, at REAL NOT NULL);
    CREATE TABLE appreciations(id INTEGER PRIMARY KEY AUTOINCREMENT, day TEXT NOT NULL, text TEXT NOT NULL, at REAL NOT NULL);
    CREATE TABLE evenings(day TEXT NOT NULL, question TEXT NOT NULL, text TEXT NOT NULL, category TEXT NOT NULL, at REAL NOT NULL, PRIMARY KEY(day, question));
    CREATE TABLE ritual_settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE ritual_sent(key TEXT PRIMARY KEY, day TEXT NOT NULL);
    CREATE TABLE ritual_nudges(day TEXT NOT NULL, key TEXT NOT NULL, PRIMARY KEY(day, key));
    """, """
    CREATE TABLE ritual_trash(id INTEGER PRIMARY KEY AUTOINCREMENT, source TEXT NOT NULL, row TEXT NOT NULL, batch TEXT NOT NULL, deleted_at REAL NOT NULL);
    """]

    public struct PersonalDate: Equatable, Sendable { public var id: Int, name: String, kind: String, label: String, month: Int, day: Int, year: Int? }
    public struct Appreciation: Equatable, Sendable { public var id: Int, day: String, text: String }
    /// What "forget that" takes back.
    public enum Saved: Sendable { case date(id: Int, was: PersonalDate?), evening(day: String, question: String, was: EveningAnswer?), appreciation(id: Int) }

    let db: Database
    let path: String
    public init(path: String) throws { self.path = path; db = try Database(path: path, migrations: Self.migrations) }
    public convenience init(dataDir: String) throws { try self.init(path: (dataDir as NSString).appendingPathComponent(Self.fileName)) }
    public var version: Int { db.version }

    // MARK: dates

    public func dates() throws -> [PersonalDate] {
        try db.query("SELECT id, name, kind, label, month, day, year FROM dates ORDER BY id") {
            PersonalDate(id: $0.int(0) ?? 0, name: $0.string(1) ?? "", kind: $0.string(2) ?? "", label: $0.string(3) ?? "", month: $0.int(4) ?? 0, day: $0.int(5) ?? 0, year: $0.int(6))
        }
    }

    /// The people whose dates are kept. "Our" and "my" dates name nobody.
    public func people() throws -> [String] { try dates().map(\.name).filter { $0 != Self.own } }

    /// One date per person and kind: saying it again corrects it.
    @discardableResult
    public func saveDate(name: String, kind: String, label: String, date: SpokenDate, now: Date) throws -> Saved {
        let e = try Relationships.validateDate(name: .string(name), kind: .string(kind), month: .int(date.month), day: .int(date.day), year: date.year.map { .int($0) }, label: .string(label))
        return try db.transaction {
            if let old = try dates(named: e.name, kind: kind).first {
                try db.run("UPDATE dates SET label = ?, month = ?, day = ?, year = ?, at = ? WHERE id = ?", [e.label, e.month, e.day, e.year, now, old.id])
                try forgetMarks(old.id)
                return .date(id: old.id, was: old)
            }
            try db.run("INSERT INTO dates(name, kind, label, month, day, year, at) VALUES(?,?,?,?,?,?,?)", [e.name, e.kind, e.label, e.month, e.day, e.year, now])
            return .date(id: Int(db.lastInsertRowID), was: nil)
        }
    }

    public func dates(named name: String, kind: String) throws -> [PersonalDate] {
        let want = Relationships.fold(name)
        return try dates().filter { $0.kind == kind && Relationships.fold($0.name) == want }
    }

    private func forgetMarks(_ id: Int) throws { try db.run("DELETE FROM ritual_sent WHERE key LIKE ?", ["date:\(id):%"]) }

    /// `trash` nil destroys at once (the terminal command); otherwise the rows wait there and can be restored.
    public func deleteDates(_ ids: [Int], trash: Batch? = nil) throws {
        try db.transaction { for id in ids { try remove("dates", "id = ?", [id], trash); try forgetMarks(id) } }
        try scrub()
    }

    // MARK: trash

    /// What was deleted by one sentence.
    public struct Batch: Sendable, Equatable { let id: String, at: Date; public init(at: Date) { id = UUID().uuidString; self.at = at } }
    public struct Trashed: Equatable, Sendable { var id: Int, source: String, batch: String, name: String, kind: String, text: String }
    private static let columns = ["dates": ["id", "name", "kind", "label", "month", "day", "year", "at"], "evenings": ["day", "question", "text", "category", "at"], "appreciations": ["id", "day", "text", "at"]]

    /// The one place where a row of the user's words is deleted. In a transaction of the caller.
    private func remove(_ table: String, _ filter: String, _ values: [Any?], _ trash: Batch?) throws {
        if let trash, let c = Self.columns[table] {
            let object = c.map { "'\($0)', \($0)" }.joined(separator: ", ")
            try db.run("INSERT INTO ritual_trash(source, row, batch, deleted_at) SELECT '\(table)', json_object(\(object)), ?, ? FROM \(table) WHERE \(filter)", [trash.id, trash.at] as [Any?] + values)
        }
        try db.run("DELETE FROM \(table) WHERE \(filter)", values)
    }

    public func trash() throws -> [Trashed] {
        try db.query("SELECT id, source, batch, json_extract(row, '$.name'), json_extract(row, '$.kind'), coalesce(json_extract(row, '$.text'), json_extract(row, '$.label')) FROM ritual_trash ORDER BY id DESC") {
            Trashed(id: $0.int(0) ?? 0, source: $0.string(1) ?? "", batch: $0.string(2) ?? "", name: $0.string(3) ?? "", kind: $0.string(4) ?? "", text: $0.string(5) ?? "")
        }
    }

    /// Puts rows back. One that has been said anew since then stays in the trash. Returns how many are back.
    public func restore(_ ids: [Int]) throws -> Int {
        let all = try trash().filter { ids.contains($0.id) }
        return try db.transaction {
            var n = 0
            for t in all {
                guard let c = Self.columns[t.source] else { continue }
                if t.source == "dates", try !dates(named: t.name, kind: t.kind).isEmpty { continue }
                try db.run("INSERT OR IGNORE INTO \(t.source)(\(c.joined(separator: ", "))) SELECT \(c.map { "json_extract(row, '$.\($0)')" }.joined(separator: ", ")) FROM ritual_trash WHERE id = ?", [t.id])
                if db.changes == 1 { n += 1; try db.run("DELETE FROM ritual_trash WHERE id = ?", [t.id]) }
            }
            return n
        }
    }

    /// Destroys what has been in the trash for longer than `seconds`.
    public func purgeTrash(before: Date) throws {
        let n: Int = try db.transaction { try db.run("DELETE FROM ritual_trash WHERE deleted_at < ?", [before]); return db.changes }
        if n > 0 { try scrub() }
    }

    /// Deleted text must leave the write-ahead log too (secure_delete already overwrites it in the file).
    private func scrub() throws { try db.exec("PRAGMA wal_checkpoint(TRUNCATE);") }

    // MARK: evenings and appreciations

    public func evenings() throws -> EveningStore {
        var s = EveningStore()
        for r in try db.query("SELECT day, question, text, category FROM evenings", [], { ($0.string(0) ?? "", $0.string(1) ?? "", $0.string(2) ?? "", $0.string(3) ?? "") }) {
            s.put(day: r.0, question: r.1, text: r.2, category: r.3)
        }
        return s
    }

    @discardableResult
    public func saveEvening(day: String, question: String, text: String, category: String, now: Date) throws -> Saved {
        guard Evening.keys.contains(question) else { throw RitualError("unknown question") }
        let body = try Ritual.cleanText(text, 1000, "answer"), cat = try Ritual.cleanCategory(category, default: "general")
        return try db.transaction {
            let was = try evenings().answers(day)[question]
            try db.run("INSERT OR REPLACE INTO evenings VALUES(?,?,?,?,?)", [day, question, body, cat, now])
            return .evening(day: day, question: question, was: was)
        }
    }

    /// Deletes answers older than `days` days; 0 deletes all. Returns how many.
    @discardableResult
    public func purgeEvenings(days: Int, today: CivilDate, trash: Batch? = nil) throws -> Int {
        guard days >= 0 else { return 0 }
        let cutoff = days == 0 ? "9999-12-31" : today.adding(days: -days)?.iso ?? "0000-00-00"
        let n: Int = try db.transaction {
            let n = try evenings().allRows.filter { $0.day < cutoff }.count
            try remove("evenings", "day < ?", [cutoff], trash)
            if trash == nil { try db.run("DELETE FROM ritual_trash WHERE source = 'evenings' AND json_extract(row, '$.day') < ?", [cutoff]) }
            return n
        }
        try scrub()
        return n
    }

    public func appreciations() throws -> [Appreciation] {
        try db.query("SELECT id, day, text FROM appreciations ORDER BY id") { Appreciation(id: $0.int(0) ?? 0, day: $0.string(1) ?? "", text: $0.string(2) ?? "") }
    }

    @discardableResult
    public func saveAppreciation(_ text: String, now: Date, day: String) throws -> Saved {
        let body = try Ritual.cleanText(text, 500, "text")
        return try db.transaction {
            try db.run("INSERT INTO appreciations(day, text, at) VALUES(?,?,?)", [day, body, now])
            return .appreciation(id: Int(db.lastInsertRowID))
        }
    }

    public func undo(_ s: Saved, trash: Batch? = nil) throws {
        switch s {
        case let .date(id, was?):
            try db.run("UPDATE dates SET label = ?, month = ?, day = ?, year = ? WHERE id = ?", [was.label, was.month, was.day, was.year, id]); try forgetMarks(id)
        case let .date(id, nil): try deleteDates([id], trash: trash)
        case let .evening(day, q, was?): try db.run("UPDATE evenings SET text = ?, category = ? WHERE day = ? AND question = ?", [was.text, was.category, day, q])
        case let .evening(day, q, nil): try db.transaction { try remove("evenings", "day = ? AND question = ?", [day, q], trash) }
        case let .appreciation(id): try db.transaction { try remove("appreciations", "id = ?", [id], trash) }
        }
        try scrub()
    }

    // MARK: forget a person, export

    private func rows(naming name: String) throws -> (dates: [Int], evenings: [(day: String, question: String)], appreciations: [Int]) {
        let target = try Relationships.forgetTarget(.string(name))
        return (try dates().filter { Relationships.mentions(name: target, in: $0.name) || Relationships.mentions(name: target, in: $0.label) }.map(\.id),
                Relationships.eveningsNaming(target: target, try evenings().allRows).map { ($0.day, $0.question) },
                try appreciations().filter { Relationships.mentions(name: target, in: $0.text) }.map(\.id))
    }
    public func count(naming name: String) throws -> PersonCount {
        let r = try rows(naming: name)
        return PersonCount(dates: r.dates.count, evenings: r.evenings.count, appreciations: r.appreciations.count)
    }
    public func forget(person name: String, trash: Batch? = nil) throws {
        try db.transaction {
            let r = try rows(naming: name)
            for id in r.dates { try remove("dates", "id = ?", [id], trash); try forgetMarks(id) }
            for e in r.evenings { try remove("evenings", "day = ? AND question = ?", [e.day, e.question], trash) }
            for id in r.appreciations { try remove("appreciations", "id = ?", [id], trash) }
            if trash == nil {
                let target = try Relationships.forgetTarget(.string(name))
                for t in try self.trash() where Relationships.mentions(name: target, in: t.name) || Relationships.mentions(name: target, in: t.text) { try db.run("DELETE FROM ritual_trash WHERE id = ?", [t.id]) }
            }
        }
        try scrub()
    }

    public func export(to target: String) throws {
        let d: [[String: Any]] = try dates().map { x in
            var o: [String: Any] = ["name": x.name, "kind": x.kind, "label": x.label, "month": x.month, "day": x.day]
            o["year"] = x.year; return o
        }
        let e = try evenings().allRows.map { ["day": $0.day, "question": $0.question, "text": $0.text, "category": $0.category] }
        let a = try appreciations().map { ["day": $0.day, "text": $0.text] }
        let data = try JSONSerialization.data(withJSONObject: ["schema": version, "dates": d, "evenings": e, "appreciations": a] as [String: Any], options: [.prettyPrinted, .sortedKeys])
        let dir = (target as NSString).deletingLastPathComponent
        if !dir.isEmpty { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        let fd = open(target, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RitualError("the export file could not be created") }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try h.write(contentsOf: data); try h.synchronize() } catch { unlink(target); throw error }
    }

    // MARK: settings

    func setting(_ key: String) throws -> String? { try db.query("SELECT value FROM ritual_settings WHERE key = ?", [key]) { $0.string(0) }.first ?? nil }
    func set(_ key: String, _ json: String) throws { try db.run("INSERT OR REPLACE INTO ritual_settings VALUES(?,?)", [key, json]) }

    /// Jarvis has its own weekly review, asked for by name, so the kit's weekly prompt stays off.
    static let defaults: RitualSettings = { var s = RitualSettings(); s.weeklyReviewEnabled = false; return s }()
    public func rituals() throws -> RitualSettings { try setting("rituals").map { RitualSettings.load(raw: $0) } ?? Self.defaults }
    public func updateRituals(_ key: String, _ on: Bool) throws { try db.transaction { try set("rituals", rituals().updated(.object([(key, .bool(on))])).json.dumps()) } }
    func updateRituals(evening on: Bool, time: String?) throws {
        try db.transaction { try set("rituals", rituals().updated(.object([("evening_enabled", .bool(on))] + (time.map { [("evening_time", JSON.string($0))] } ?? []))).json.dumps()) }
    }
    func proactiveRaw() throws -> String? { try setting("proactive") }

    // MARK: what was said when

    func mark(_ sent: [String: String]) throws { try db.transaction { for (k, d) in sent { try db.run("INSERT OR IGNORE INTO ritual_sent VALUES(?,?)", [k, d]) } } }

    /// True for exactly one caller per key and day, also across processes: that caller speaks.
    func claim(_ key: String, day: String) throws -> Bool {
        try db.transaction { try claimOnce(key, day: day) }
    }
    /// In a transaction of the caller.
    func claimOnce(_ key: String, day: String) throws -> Bool { try db.run("INSERT OR IGNORE INTO ritual_nudges VALUES(?,?)", [day, key]); return db.changes == 1 }
    func claimed(day: String) throws -> [String] { try db.query("SELECT key FROM ritual_nudges WHERE day = ? ORDER BY key", [day]) { $0.string(0) ?? "" } }

    /// Everything the kit's due rules read.
    func snapshot(quiet: (start: String, end: String)) throws -> RitualsSnapshot {
        var s = RitualsSnapshot()
        s.settingsRaw = try rituals().json.dumps()
        s.briefingRaw = JSON.object([("quiet_start", .string(quiet.start)), ("quiet_end", .string(quiet.end))]).dumps()
        s.dates = try dates().map { DateRecord(id: $0.id, name: $0.name, kind: $0.kind, label: $0.label, month: $0.month, day: $0.day) }
        s.eveningDays = Set(try evenings().rows.keys)
        s.appreciationWeeks = Set(try appreciations().compactMap { CivilDate.fromISO($0.day)?.weekStart })
        for (k, d) in try db.query("SELECT key, day FROM ritual_sent", [], { ($0.string(0) ?? "", $0.string(1) ?? "") }) { s.sent[k] = d }
        return s
    }
}
