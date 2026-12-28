import Foundation
import KitStore
import JarvisTrash

/// What a deals sentence asks for, before anything is stored. Names are the spoken words, not yet looked up.
public enum CrmCommand: Equatable, Sendable {
    case addContact(name: String, org: String?, role: String)
    case addDeal(title: String, org: String?, lead: Bool)
    /// `sure` = "move X to won"; otherwise the wording also fits other things ("we won the match").
    case stage(String, DealStage, sure: Bool)
    case log(kind: String, who: String, about: String, sure: Bool)
    case followUp(who: String, when: String?)
    case applied(String)
    case appStatus(String, AppStatus)
    case track(String, due: String?)
    case deadline(String, String)
    case question
}

public extension CrmRouter {
    /// Reads a sentence with the router's own patterns and stores nothing. Pass it without the name, politeness and end punctuation.
    static func command(in t: String) -> CrmCommand? {
        func has(_ r: NSRegularExpression) -> Bool { r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil }
        if has(pipelineQ) || has(followQ) || has(appsQ) { return .question }
        if let g = groups(addContact, t), let n = g[1] { return .addContact(name: n, org: g[2], role: g[3] ?? "") }
        if let g = groups(addLead, t), let n = g[1] { return .addDeal(title: n, org: n, lead: true) }
        if let g = groups(addDeal, t), let n = g[1] { return .addDeal(title: n, org: g[2], lead: false) }
        if let g = groups(move, t), let q = g[1], let s = g[2].flatMap({ DealStage(rawValue: $0.lowercased()) }) { return .stage(q, s, sure: true) }
        if let g = groups(mark, t), let q = g[1], let s = g[2].flatMap({ DealStage(rawValue: $0.lowercased()) }) { return .stage(q, s, sure: false) }
        if let g = groups(weWon, t), let q = g[2], let s = g[1].flatMap({ DealStage(rawValue: $0.lowercased()) }) { return .stage(q, s, sure: false) }
        if let g = groups(logWith, t), let k = g[1], let who = g[2] { return .log(kind: k.lowercased(), who: who, about: g[3] ?? "", sure: true) }
        if let g = groups(iDid, t), let v = g[1]?.lowercased(), let who = g[2] {
            let kind = v.hasPrefix("called") || v.hasPrefix("spoke") || v.hasPrefix("talked") ? "call" : v.hasPrefix("emailed") ? "email" : v.hasPrefix("met") ? "meeting" : "chat"
            return .log(kind: kind, who: who, about: g[3] ?? "", sure: false)
        }
        if let g = groups(followUp, t), let who = g[1] { return .followUp(who: who, when: g[2]) }
        if let g = groups(applied, t), let p = g[1] { return .applied(p) }
        if let g = groups(setAppStatus, t), let q = g[1], let s = g[2].flatMap({ AppStatus(rawValue: $0.lowercased()) }) { return .appStatus(q, s) }
        if let g = groups(trackApp, t), let p = g[1] { return .track(p, due: g[2]) }
        if let g = groups(deadline, t), let p = g[1], let w = g[2], !p.lowercased().hasPrefix("what") { return .deadline(p, w) }
        return has(whoIs) ? .question : nil
    }
}

public struct Interaction: Identifiable, Equatable, Sendable {
    public var id: String, contactID: String?, contactName: String, kind: String, text: String, at: Date
}

public extension CrmStore {
    func interactions(limit: Int = 200) throws -> [Interaction] {
        try db.query("SELECT i.id,i.contact_id,COALESCE(c.name,''),i.kind,i.text,i.at FROM interactions i LEFT JOIN contacts c ON c.id=i.contact_id ORDER BY i.at DESC, i.rowid DESC LIMIT ?", [limit]) {
            Interaction(id: $0.string(0)!, contactID: $0.string(1), contactName: $0.string(2) ?? "", kind: $0.string(3) ?? "", text: $0.string(4) ?? "", at: $0.date(5) ?? Date()) }
    }
    func followUps(of c: Contact) throws -> [FollowUp] {
        let ids = Set(try db.query("SELECT id FROM followups WHERE contact_id=?", [c.id]) { $0.string(0) ?? "" })
        return try followUps().filter { ids.contains($0.id) }
    }
    func setFollowUpDue(taskID: String, text: String) throws { try db.run("UPDATE followups SET due_text=? WHERE task_id=?", [Self.clean(text, max: 60), taskID]) }
    /// Changes only what is given.
    func update(contact c: Contact, name: String? = nil, org orgName: String? = nil, role: String? = nil, now: Date) throws {
        let n = name.map { Self.clean($0, max: 80) }
        if let n, n.isEmpty { throw CrmError.invalid("a name is needed") }
        let o = try orgName.map { try org(named: $0, now: now).id } ?? c.orgID
        try db.run("UPDATE contacts SET name=?, org_id=?, role=? WHERE id=?", [n ?? c.name, o, role.map { Self.clean($0, max: 60) } ?? c.role, c.id])
    }
    /// Keeps the time of the last contact right when a logged one is dated earlier than one already known.
    func setLastContacted(_ c: Contact, _ at: Date?) throws { try db.run("UPDATE contacts SET last_contacted=? WHERE id=?", [at, c.id]) }
    func delete(contactID id: String, now: Date) throws { try RowTrash.move(db, from: "contacts", id: id, now: now, links: [("interactions", "contact_id"), ("followups", "contact_id")]) }
    func delete(dealID id: String, now: Date) throws { try RowTrash.move(db, from: "deals", id: id, now: now) }
    func delete(applicationID id: String, now: Date) throws { try RowTrash.move(db, from: "applications", id: id, now: now) }
    func delete(interactionID id: String, now: Date) throws { try RowTrash.move(db, from: "interactions", id: id, now: now) }
}
