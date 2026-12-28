import Foundation
import KitStore

public enum VitalisError: Error, Equatable {
    case notFound, notPending, expired, invalid(String)
}

/// All health records of one user, in one owner-only SQLite file. Rows written by rules or by the model exist only through an accepted proposal.
public final class VitalisStore: @unchecked Sendable {
    public let db: Database

    static let migrations: [String] = [
    """
    CREATE TABLE entries(
      id TEXT PRIMARY KEY, kind TEXT NOT NULL, at REAL NOT NULL, tz TEXT NOT NULL, text TEXT NOT NULL,
      fields TEXT NOT NULL DEFAULT '{}', value REAL, unit TEXT, origin TEXT NOT NULL, created_at REAL NOT NULL,
      proposal_id TEXT, deleted_at REAL);
    CREATE INDEX entries_at ON entries(at);
    CREATE INDEX entries_kind ON entries(kind, at);
    CREATE TRIGGER entries_confirmed_only BEFORE INSERT ON entries
      WHEN NEW.origin IN ('rules','model') AND NEW.proposal_id IS NULL
      BEGIN SELECT RAISE(ABORT, 'rules and model rows need an accepted proposal'); END;
    CREATE TABLE medications(
      id TEXT PRIMARY KEY, name TEXT NOT NULL, dose TEXT NOT NULL DEFAULT '', schedule TEXT NOT NULL DEFAULT '',
      kind TEXT NOT NULL DEFAULT 'unknown', active INTEGER NOT NULL DEFAULT 1, times TEXT NOT NULL DEFAULT '[]',
      share INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, proposal_id TEXT);
    CREATE TABLE appointments(
      id TEXT PRIMARY KEY, title TEXT NOT NULL, at REAL NOT NULL, notes TEXT NOT NULL DEFAULT '', done INTEGER NOT NULL DEFAULT 0,
      share INTEGER NOT NULL DEFAULT 0, created_at REAL NOT NULL, proposal_id TEXT);
    CREATE INDEX appointments_at ON appointments(at);
    CREATE TABLE proposals(
      id TEXT PRIMARY KEY, batch TEXT NOT NULL, created_at REAL NOT NULL, expires_at REAL NOT NULL, source_text TEXT NOT NULL,
      target TEXT NOT NULL, entry_kind TEXT, at REAL, at_phrase TEXT NOT NULL DEFAULT '', fields TEXT NOT NULL DEFAULT '{}',
      value REAL, unit TEXT, confidence REAL NOT NULL DEFAULT 1, origin TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'pending',
      flags TEXT NOT NULL DEFAULT '[]', decided_at REAL);
    CREATE INDEX proposals_status ON proposals(status);
    CREATE TABLE prefs(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE audit(seq INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL NOT NULL, kind TEXT NOT NULL, detail TEXT NOT NULL DEFAULT '');
    """
    ]

    public init(path: String) throws { db = try Database(path: path, migrations: Self.migrations) }

    // MARK: JSON helpers
    static func json(_ d: [String: String]) -> String { String(decoding: (try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys])) ?? Data("{}".utf8), as: UTF8.self) }
    static func json(_ a: [String]) -> String { String(decoding: (try? JSONSerialization.data(withJSONObject: a)) ?? Data("[]".utf8), as: UTF8.self) }
    static func dict(_ s: String?) -> [String: String] { (s.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: String] }) ?? [:] }
    static func array(_ s: String?) -> [String] { (s.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String] }) ?? [] }

    public func audit(_ kind: String, _ detail: String = "", at: Date = Date()) {
        try? db.run("INSERT INTO audit(ts,kind,detail) VALUES(?,?,?)", [at, kind, String(detail.prefix(200))])
    }
    public func auditKinds(limit: Int = 100) -> [String] { (try? db.query("SELECT kind FROM audit ORDER BY seq DESC LIMIT ?", [limit]) { $0.string(0) ?? "" }) ?? [] }
    public func pref(_ key: String) -> String? { (try? db.query("SELECT value FROM prefs WHERE key=?", [key]) { $0.string(0) })?.first ?? nil }
    public func setPref(_ key: String, _ value: String?) throws {
        if let v = value { try db.run("INSERT INTO prefs(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [key, v]) }
        else { try db.run("DELETE FROM prefs WHERE key=?", [key]) }
    }

    // MARK: entries
    static func entry(_ r: Row) -> Entry {
        Entry(id: r.string(0) ?? "", kind: EntryKind(rawValue: r.string(1) ?? "") ?? .note, at: r.date(2) ?? Date(), tz: r.string(3) ?? "UTC", text: r.string(4) ?? "",
              fields: dict(r.string(5)), value: r.double(6), unit: r.string(7), origin: Origin(rawValue: r.string(8) ?? "") ?? .user,
              createdAt: r.date(9) ?? Date(), proposalID: r.string(10), deleted: !r.isNull(11))
    }
    static let entryCols = "id,kind,at,tz,text,fields,value,unit,origin,created_at,proposal_id,deleted_at"

    public func addEntry(_ e: Entry) throws {
        guard e.origin == .user else { throw VitalisError.invalid("only the user may write a record directly") }
        try insert(e)
    }
    func insert(_ e: Entry) throws {
        try db.run("INSERT INTO entries(\(Self.entryCols)) VALUES(?,?,?,?,?,?,?,?,?,?,?,NULL)",
                   [e.id, e.kind.rawValue, e.at, e.tz, e.text, Self.json(e.fields), e.value, e.unit, e.origin.rawValue, e.createdAt, e.proposalID])
    }
    public func entries(from: Date? = nil, to: Date? = nil, kinds: [EntryKind]? = nil, includeDeleted: Bool = false, limit: Int = 1000) throws -> [Entry] {
        var sql = "SELECT \(Self.entryCols) FROM entries WHERE 1=1"; var b: [Any?] = []
        if !includeDeleted { sql += " AND deleted_at IS NULL" }
        if let f = from { sql += " AND at>=?"; b.append(f) }
        if let t = to { sql += " AND at<?"; b.append(t) }
        if let k = kinds, !k.isEmpty { sql += " AND kind IN (\(k.map { _ in "?" }.joined(separator: ",")))"; b += k.map { $0.rawValue } }
        sql += " ORDER BY at DESC, created_at DESC LIMIT ?"; b.append(limit)
        return try db.query(sql, b, Self.entry)
    }
    public func entry(id: String) throws -> Entry? { try db.query("SELECT \(Self.entryCols) FROM entries WHERE id=?", [id], Self.entry).first }
    public func deleteEntry(id: String, at: Date = Date()) throws {
        try db.run("UPDATE entries SET deleted_at=? WHERE id=? AND deleted_at IS NULL", [at, id])
        if db.changes == 0 { throw VitalisError.notFound }
    }
    public func restoreEntry(id: String) throws {
        try db.run("UPDATE entries SET deleted_at=NULL WHERE id=? AND deleted_at IS NOT NULL", [id])
        if db.changes == 0 { throw VitalisError.notFound }
    }

    // MARK: medications
    static func med(_ r: Row) -> Medication {
        Medication(id: r.string(0) ?? "", name: r.string(1) ?? "", dose: r.string(2) ?? "", schedule: r.string(3) ?? "", kind: r.string(4) ?? "unknown",
                   active: r.bool(5), times: array(r.string(6)), shareWithJarvis: r.bool(7), createdAt: r.date(8) ?? Date())
    }
    static let medCols = "id,name,dose,schedule,kind,active,times,share,created_at"
    public func addMedication(_ m: Medication) throws { try insertMed(m, proposalID: nil) }
    func insertMed(_ m: Medication, proposalID: String?) throws {
        guard Self.validTimes(m.times) else { throw VitalisError.invalid("times must look like 08:30") }
        try db.run("INSERT INTO medications(\(Self.medCols),proposal_id) VALUES(?,?,?,?,?,?,?,?,?,?)",
                   [m.id, m.name, m.dose, m.schedule, m.kind, m.active, Self.json(m.times), m.shareWithJarvis, m.createdAt, proposalID])
    }
    public func updateMedication(_ m: Medication) throws {
        guard Self.validTimes(m.times) else { throw VitalisError.invalid("times must look like 08:30") }
        try db.run("UPDATE medications SET name=?,dose=?,schedule=?,kind=?,active=?,times=?,share=? WHERE id=?",
                   [m.name, m.dose, m.schedule, m.kind, m.active, Self.json(m.times), m.shareWithJarvis, m.id])
        if db.changes == 0 { throw VitalisError.notFound }
    }
    public func medications(activeOnly: Bool = false) throws -> [Medication] {
        try db.query("SELECT \(Self.medCols) FROM medications \(activeOnly ? "WHERE active=1" : "") ORDER BY name COLLATE NOCASE", [], Self.med)
    }
    static func validTimes(_ t: [String]) -> Bool {
        t.count <= 12 && t.allSatisfy { $0.range(of: #"^([01]\d|2[0-3]):[0-5]\d$"#, options: .regularExpression) != nil }
    }

    // MARK: appointments
    static func appt(_ r: Row) -> Appointment {
        Appointment(id: r.string(0) ?? "", title: r.string(1) ?? "", at: r.date(2) ?? Date(), notes: r.string(3) ?? "", done: r.bool(4), shareWithJarvis: r.bool(5), createdAt: r.date(6) ?? Date())
    }
    static let apptCols = "id,title,at,notes,done,share,created_at"
    public func addAppointment(_ a: Appointment) throws { try insertAppt(a, proposalID: nil) }
    func insertAppt(_ a: Appointment, proposalID: String?) throws {
        try db.run("INSERT INTO appointments(\(Self.apptCols),proposal_id) VALUES(?,?,?,?,?,?,?,?)", [a.id, a.title, a.at, a.notes, a.done, a.shareWithJarvis, a.createdAt, proposalID])
    }
    public func appointments(upcomingFrom: Date? = nil, includeDone: Bool = true) throws -> [Appointment] {
        var sql = "SELECT \(Self.apptCols) FROM appointments WHERE 1=1"; var b: [Any?] = []
        if let f = upcomingFrom { sql += " AND at>=?"; b.append(f) }
        if !includeDone { sql += " AND done=0" }
        return try db.query(sql + " ORDER BY at", b, Self.appt)
    }
    public func setAppointmentDone(id: String, done: Bool) throws {
        try db.run("UPDATE appointments SET done=? WHERE id=?", [done, id]); if db.changes == 0 { throw VitalisError.notFound }
    }
    public func updateAppointment(_ a: Appointment) throws {
        try db.run("UPDATE appointments SET title=?,at=?,notes=?,done=?,share=? WHERE id=?", [a.title, a.at, a.notes, a.done, a.shareWithJarvis, a.id])
        if db.changes == 0 { throw VitalisError.notFound }
    }
    public func deleteAppointment(id: String) throws { try db.run("DELETE FROM appointments WHERE id=?", [id]); if db.changes == 0 { throw VitalisError.notFound } }
    public func deleteMedication(id: String) throws { try db.run("DELETE FROM medications WHERE id=?", [id]); if db.changes == 0 { throw VitalisError.notFound } }

    // MARK: proposals
    static func proposal(_ r: Row) -> Proposal {
        var p = Proposal(id: r.string(0) ?? "", batch: r.string(1) ?? "", createdAt: r.date(2) ?? Date(), sourceText: r.string(4) ?? "",
                         target: ProposalTarget(rawValue: r.string(5) ?? "") ?? .entry, entryKind: r.string(6).flatMap(EntryKind.init(rawValue:)),
                         at: r.date(7), atPhrase: r.string(8) ?? "", fields: dict(r.string(9)), value: r.double(10), unit: r.string(11),
                         confidence: r.double(12) ?? 1, origin: Origin(rawValue: r.string(13) ?? "") ?? .rules,
                         status: ProposalStatus(rawValue: r.string(14) ?? "") ?? .pending, flags: array(r.string(15)))
        p.expiresAt = r.date(3) ?? p.expiresAt
        return p
    }
    static let propCols = "id,batch,created_at,expires_at,source_text,target,entry_kind,at,at_phrase,fields,value,unit,confidence,origin,status,flags"

    public func addProposals(_ ps: [Proposal]) throws {
        try db.transaction {
            for p in ps {
                try db.run("INSERT INTO proposals(\(Self.propCols)) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                           [p.id, p.batch, p.createdAt, p.expiresAt, p.sourceText, p.target.rawValue, p.entryKind?.rawValue, p.at, p.atPhrase,
                            Self.json(p.fields), p.value, p.unit, p.confidence, p.origin.rawValue, p.status.rawValue, Self.json(p.flags)])
            }
        }
    }
    public func proposals(status: ProposalStatus? = .pending, now: Date = Date()) throws -> [Proposal] {
        try expireProposals(now: now)
        if let s = status { return try db.query("SELECT \(Self.propCols) FROM proposals WHERE status=? ORDER BY created_at, rowid", [s.rawValue], Self.proposal) }
        return try db.query("SELECT \(Self.propCols) FROM proposals ORDER BY created_at, rowid", [], Self.proposal)
    }
    public func proposal(id: String) throws -> Proposal? { try db.query("SELECT \(Self.propCols) FROM proposals WHERE id=?", [id], Self.proposal).first }
    public func expireProposals(now: Date) throws {
        try db.run("UPDATE proposals SET status='expired', decided_at=?, source_text='', at_phrase='', fields='{}', value=NULL, unit=NULL WHERE status='pending' AND expires_at<=?", [now, now])
    }

    /// Accepts one proposal: creates the record in the same transaction that marks the proposal accepted. `edited` lets the user correct fields first.
    @discardableResult
    public func accept(proposalID: String, edited: Proposal? = nil, now: Date = Date(), tz: String = TimeZone.current.identifier) throws -> String {
        try db.transaction {
            guard var p = try proposal(id: proposalID) else { throw VitalisError.notFound }
            guard p.status == .pending else { throw VitalisError.notPending }
            guard p.expiresAt > now else { throw VitalisError.expired }
            if let e = edited { p.fields = e.fields; p.value = e.value; p.unit = e.unit; p.at = e.at; p.entryKind = e.entryKind ?? p.entryKind }
            let newID = UUID().uuidString
            switch p.target {
            case .entry:
                guard let kind = p.entryKind else { throw VitalisError.invalid("no kind") }
                try insert(Entry(id: newID, kind: kind, at: p.at ?? now, tz: tz, text: p.sourceText, fields: p.fields, value: p.value, unit: p.unit,
                                 origin: p.origin, createdAt: now, proposalID: p.id))
            case .medication:
                try insertMed(Medication(id: newID, name: p.fields["name"] ?? "", dose: p.fields["dose"] ?? "", schedule: p.fields["schedule"] ?? "",
                                         kind: p.fields["kind"] ?? "unknown", times: [], createdAt: now), proposalID: p.id)
            case .appointment:
                guard let at = p.at else { throw VitalisError.invalid("an appointment needs a date and time") }
                try insertAppt(Appointment(id: newID, title: p.fields["title"] ?? p.sourceText, at: at, createdAt: now), proposalID: p.id)
            }
            // The confirmed record now holds the words; the proposal keeps no second copy.
            try db.run("UPDATE proposals SET status='accepted', decided_at=?, source_text='', at_phrase='', fields='{}', value=NULL, unit=NULL WHERE id=?", [now, p.id])
            return newID
        }
    }
    public func reject(proposalID: String, now: Date = Date()) throws {
        // A proposal the user turned down must not keep their words: blank everything that carried them.
        try db.run("UPDATE proposals SET status='rejected', decided_at=?, source_text='', at_phrase='', fields='{}', value=NULL, unit=NULL WHERE id=? AND status='pending'", [now, proposalID])
        if db.changes == 0 { throw VitalisError.notPending }
    }
    public func pendingCount(now: Date = Date()) -> Int { (try? proposals(status: .pending, now: now).count) ?? 0 }

    // MARK: erase
    /// Removes every health record. Rows are overwritten (secure_delete) and the file is vacuumed.
    public func eraseEverything() throws {
        try db.transaction {
            for t in ["entries", "medications", "appointments", "proposals", "audit"] { try db.run("DELETE FROM \(t)") }
        }
        try db.exec("VACUUM;")
    }
}
