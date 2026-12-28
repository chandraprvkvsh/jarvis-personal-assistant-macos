import Foundation
import KitStore
import JarvisTrash

public enum DealStage: String, CaseIterable, Sendable { case lead, contacted, call, proposal, won, lost
    public var isOpen: Bool { self != .won && self != .lost }
}
public enum AppStatus: String, CaseIterable, Sendable { case idea, preparing, submitted, interview, accepted, rejected, withdrawn
    public var isOpen: Bool { [.idea, .preparing, .submitted, .interview].contains(self) }
}

public struct Contact: Identifiable, Equatable, Sendable { public var id: String; public var name: String; public var role: String; public var orgID: String?; public var orgName: String?; public var lastContacted: Date? }
public struct Org: Identifiable, Equatable, Sendable { public var id: String; public var name: String; public var kind: String }
public struct Deal: Identifiable, Equatable, Sendable { public var id: String; public var title: String; public var orgID: String?; public var orgName: String?; public var stage: DealStage; public var stageChangedAt: Date }
public struct Application: Identifiable, Equatable, Sendable { public var id: String; public var program: String; public var status: AppStatus; public var deadline: Date?; public var nextStep: String }
public struct FollowUp: Identifiable, Equatable, Sendable { public var id: String; public var taskID: String; public var contactName: String; public var title: String; public var dueText: String; public var createdAt: Date }

public enum CrmError: Error, Equatable { case notFound(String), ambiguous([String]), invalid(String) }

/// Contacts, deals, follow-ups and applications of one deals, in their own owner-only SQLite file.
public final class CrmStore: @unchecked Sendable {
    public let db: Database
    static let migrations = ["""
    CREATE TABLE orgs(id TEXT PRIMARY KEY, name TEXT NOT NULL COLLATE NOCASE UNIQUE, kind TEXT NOT NULL DEFAULT 'prospect', created_at REAL NOT NULL);
    CREATE TABLE contacts(id TEXT PRIMARY KEY, name TEXT NOT NULL, role TEXT NOT NULL DEFAULT '', org_id TEXT REFERENCES orgs(id) ON DELETE SET NULL,
      created_at REAL NOT NULL, last_contacted REAL);
    CREATE INDEX contacts_name ON contacts(name COLLATE NOCASE);
    CREATE TABLE deals(id TEXT PRIMARY KEY, title TEXT NOT NULL, org_id TEXT REFERENCES orgs(id) ON DELETE SET NULL, stage TEXT NOT NULL DEFAULT 'lead',
      created_at REAL NOT NULL, stage_changed_at REAL NOT NULL);
    CREATE TABLE interactions(id TEXT PRIMARY KEY, contact_id TEXT REFERENCES contacts(id) ON DELETE SET NULL, org_id TEXT, kind TEXT NOT NULL,
      text TEXT NOT NULL DEFAULT '', at REAL NOT NULL);
    CREATE TABLE followups(id TEXT PRIMARY KEY, task_id TEXT NOT NULL, contact_id TEXT REFERENCES contacts(id) ON DELETE SET NULL, title TEXT NOT NULL,
      due_text TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL);
    CREATE TABLE applications(id TEXT PRIMARY KEY, program TEXT NOT NULL COLLATE NOCASE UNIQUE, status TEXT NOT NULL DEFAULT 'idea', deadline REAL,
      next_step TEXT NOT NULL DEFAULT '', created_at REAL NOT NULL, updated_at REAL NOT NULL);
    """, RowTrash.migration]

    public init(path: String) throws { db = try Database(path: path, migrations: Self.migrations) }
    static func clean(_ s: String, max: Int = 120) -> String {
        String(s.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) }.map(String.init).joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines).prefix(max))
    }

    // MARK: orgs and contacts
    @discardableResult
    public func org(named raw: String, kind: String = "prospect", now: Date = Date()) throws -> Org {
        let name = Self.clean(raw, max: 80); guard !name.isEmpty else { throw CrmError.invalid("a name is needed") }
        if let o = try db.query("SELECT id,name,kind FROM orgs WHERE name=? COLLATE NOCASE", [name], { Org(id: $0.string(0)!, name: $0.string(1)!, kind: $0.string(2)!) }).first { return o }
        let o = Org(id: UUID().uuidString, name: name, kind: kind)
        try db.run("INSERT INTO orgs(id,name,kind,created_at) VALUES(?,?,?,?)", [o.id, o.name, o.kind, now]); return o
    }
    @discardableResult
    public func addContact(name raw: String, org orgName: String? = nil, role: String = "", now: Date = Date()) throws -> Contact {
        let name = Self.clean(raw, max: 80); guard !name.isEmpty else { throw CrmError.invalid("a name is needed") }
        let o = try orgName.flatMap { Self.clean($0).isEmpty ? nil : $0 }.map { try org(named: $0, now: now) }
        if let existing = try contacts(matching: name).first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.orgID == o?.id }) { return existing }
        let id = UUID().uuidString
        try db.run("INSERT INTO contacts(id,name,role,org_id,created_at) VALUES(?,?,?,?,?)", [id, name, Self.clean(role, max: 60), o?.id, now])
        return Contact(id: id, name: name, role: role, orgID: o?.id, orgName: o?.name, lastContacted: nil)
    }
    public func contacts(matching q: String = "") throws -> [Contact] {
        let like = "%" + Self.clean(q).replacingOccurrences(of: "%", with: "").replacingOccurrences(of: "_", with: "") + "%"
        return try db.query("SELECT c.id,c.name,c.role,c.org_id,o.name,c.last_contacted FROM contacts c LEFT JOIN orgs o ON o.id=c.org_id WHERE c.name LIKE ? COLLATE NOCASE OR o.name LIKE ? COLLATE NOCASE ORDER BY c.name COLLATE NOCASE", [like, like]) {
            Contact(id: $0.string(0)!, name: $0.string(1)!, role: $0.string(2) ?? "", orgID: $0.string(3), orgName: $0.string(4), lastContacted: $0.date(5)) }
    }
    /// One contact for a spoken name. More than one match is an error that lists the choices; the user says it again more fully.
    public func contact(named q: String) throws -> Contact {
        // Whole words: "Ann" is not "Joanna", and "it" is not "Amit". "Rahul M" is still Rahul Mehta.
        func words(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let want = words(q), start = Self.clean(q).lowercased()
        let m = try contacts(matching: q).filter { want.isSubset(of: words($0.name)) || want.isSubset(of: words($0.orgName ?? "")) || want.count > 1 && $0.name.lowercased().hasPrefix(start) }
        let exact = m.filter { $0.name.caseInsensitiveCompare(Self.clean(q)) == .orderedSame }
        if exact.count == 1 { return exact[0] }
        guard !m.isEmpty else { throw CrmError.notFound(q) }
        if m.count > 1 { throw CrmError.ambiguous(m.prefix(4).map { c in c.orgName.map { o in "\(c.name) at \(o)" } ?? c.name }) }
        return m[0]
    }

    // MARK: deals
    @discardableResult
    public func addDeal(title raw: String, org orgName: String? = nil, now: Date = Date()) throws -> Deal {
        let title = Self.clean(raw, max: 100); guard !title.isEmpty else { throw CrmError.invalid("a title is needed") }
        let o = try orgName.flatMap { Self.clean($0).isEmpty ? nil : $0 }.map { try org(named: $0, now: now) }
        let id = UUID().uuidString
        try db.run("INSERT INTO deals(id,title,org_id,stage,created_at,stage_changed_at) VALUES(?,?,?,?,?,?)", [id, title, o?.id, DealStage.lead.rawValue, now, now])
        return Deal(id: id, title: title, orgID: o?.id, orgName: o?.name, stage: .lead, stageChangedAt: now)
    }
    static func deal(_ r: Row) -> Deal { Deal(id: r.string(0)!, title: r.string(1)!, orgID: r.string(2), orgName: r.string(3), stage: DealStage(rawValue: r.string(4) ?? "") ?? .lead, stageChangedAt: r.date(5) ?? Date()) }
    public func deals(openOnly: Bool = false) throws -> [Deal] {
        try db.query("SELECT d.id,d.title,d.org_id,o.name,d.stage,d.stage_changed_at FROM deals d LEFT JOIN orgs o ON o.id=d.org_id \(openOnly ? "WHERE d.stage NOT IN ('won','lost')" : "") ORDER BY d.stage_changed_at DESC", [], Self.deal)
    }
    public func deal(named q: String) throws -> Deal {
        let like = "%" + Self.clean(q) + "%"
        let m = try db.query("SELECT d.id,d.title,d.org_id,o.name,d.stage,d.stage_changed_at FROM deals d LEFT JOIN orgs o ON o.id=d.org_id WHERE d.title LIKE ? COLLATE NOCASE OR o.name LIKE ? COLLATE NOCASE", [like, like], Self.deal)
        let exact = m.filter { $0.title.caseInsensitiveCompare(Self.clean(q)) == .orderedSame || $0.orgName?.caseInsensitiveCompare(Self.clean(q)) == .orderedSame }
        if exact.count == 1 { return exact[0] }
        guard !m.isEmpty else { throw CrmError.notFound(q) }
        if m.count > 1 { throw CrmError.ambiguous(m.prefix(4).map { $0.title }) }
        return m[0]
    }
    public func move(deal d: Deal, to stage: DealStage, now: Date = Date()) throws {
        try db.run("UPDATE deals SET stage=?, stage_changed_at=? WHERE id=?", [stage.rawValue, now, d.id])
    }
    public func wonLostSince(_ since: Date) throws -> (won: Int, lost: Int) {
        let r = try db.query("SELECT stage, COUNT(*) FROM deals WHERE stage IN ('won','lost') AND stage_changed_at>=? GROUP BY stage", [since]) { ($0.string(0) ?? "", $0.int(1) ?? 0) }
        return (r.first { $0.0 == "won" }?.1 ?? 0, r.first { $0.0 == "lost" }?.1 ?? 0)
    }

    // MARK: interactions and follow-ups
    public func log(kind: String, with c: Contact, text: String = "", at: Date) throws {
        try db.run("INSERT INTO interactions(id,contact_id,org_id,kind,text,at) VALUES(?,?,?,?,?,?)", [UUID().uuidString, c.id, c.orgID, kind, Self.clean(text, max: 300), at])
        try db.run("UPDATE contacts SET last_contacted=? WHERE id=?", [at, c.id])
    }
    public func addFollowUp(taskID: String, contact c: Contact, title: String, dueText: String, now: Date) throws {
        try db.run("INSERT INTO followups(id,task_id,contact_id,title,due_text,created_at) VALUES(?,?,?,?,?,?)", [UUID().uuidString, taskID, c.id, Self.clean(title), Self.clean(dueText, max: 60), now])
    }
    public func followUps() throws -> [FollowUp] {
        try db.query("SELECT f.id,f.task_id,COALESCE(c.name,''),f.title,f.due_text,f.created_at FROM followups f LEFT JOIN contacts c ON c.id=f.contact_id ORDER BY f.created_at DESC LIMIT 200", []) {
            FollowUp(id: $0.string(0)!, taskID: $0.string(1)!, contactName: $0.string(2)!, title: $0.string(3)!, dueText: $0.string(4)!, createdAt: $0.date(5) ?? Date()) }
    }

    // MARK: applications
    static func app(_ r: Row) -> Application { Application(id: r.string(0)!, program: r.string(1)!, status: AppStatus(rawValue: r.string(2) ?? "") ?? .idea, deadline: r.date(3), nextStep: r.string(4) ?? "") }
    @discardableResult
    public func application(program raw: String, status: AppStatus? = nil, deadline: Date? = nil, nextStep: String? = nil, now: Date = Date()) throws -> Application {
        let p = Self.clean(raw, max: 80); guard !p.isEmpty else { throw CrmError.invalid("a program name is needed") }
        if let ex = try db.query("SELECT id,program,status,deadline,next_step FROM applications WHERE program=? COLLATE NOCASE", [p], Self.app).first {
            try db.run("UPDATE applications SET status=?, deadline=?, next_step=?, updated_at=? WHERE id=?",
                       [(status ?? ex.status).rawValue, deadline ?? ex.deadline, nextStep.map { Self.clean($0) } ?? ex.nextStep, now, ex.id])
            return Application(id: ex.id, program: ex.program, status: status ?? ex.status, deadline: deadline ?? ex.deadline, nextStep: nextStep ?? ex.nextStep)
        }
        let id = UUID().uuidString
        try db.run("INSERT INTO applications(id,program,status,deadline,next_step,created_at,updated_at) VALUES(?,?,?,?,?,?,?)", [id, p, (status ?? .idea).rawValue, deadline, Self.clean(nextStep ?? ""), now, now])
        return Application(id: id, program: p, status: status ?? .idea, deadline: deadline, nextStep: nextStep ?? "")
    }
    public func applications(openOnly: Bool = false) throws -> [Application] {
        try db.query("SELECT id,program,status,deadline,next_step FROM applications \(openOnly ? "WHERE status IN ('idea','preparing','submitted','interview')" : "") ORDER BY deadline IS NULL, deadline", [], Self.app)
    }
    public func findApplication(_ q: String) throws -> Application {
        let m = try db.query("SELECT id,program,status,deadline,next_step FROM applications WHERE program LIKE ? COLLATE NOCASE", ["%" + Self.clean(q) + "%"], Self.app)
        guard !m.isEmpty else { throw CrmError.notFound(q) }
        if m.count > 1 { throw CrmError.ambiguous(m.map { $0.program }) }
        return m[0]
    }
}
