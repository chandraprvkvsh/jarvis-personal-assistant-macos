import Foundation
import JarvisCore
import JarvisCrm
import KitAdvice
import KitStore

/// Deals, follow-ups and application deadlines from the deals store. Lead notes and logged call or meeting text are never read.
public struct CrmProvider: ComponentProvider {
    public let id = "crm_hub"
    public let category = "startup"
    let open: @Sendable () throws -> CrmStore?
    let tasks: TaskStore
    let words: DayWords
    let now: @Sendable () -> Date

    /// `open` returns nil when the file does not exist yet, so asking for advice never creates it.
    public init(open: @escaping @Sendable () throws -> CrmStore?, tasks: TaskStore, timeZone: TimeZone, now: @escaping @Sendable () -> Date = { Date() }) {
        self.open = open; self.tasks = tasks; words = DayWords(timeZone: timeZone); self.now = now
    }

    public func report(now: Date) async throws -> ComponentReport {
        guard let s = try open() else { return ComponentReport(id: id, status: .empty, asOf: now) }
        var facts: [Fact] = []

        let lastByOrg = Dictionary(try s.db.query("""
            SELECT COALESCE(i.org_id, c.org_id), MAX(i.at) FROM interactions i LEFT JOIN contacts c ON c.id=i.contact_id
            WHERE COALESCE(i.org_id, c.org_id) IS NOT NULL GROUP BY 1
            """) { ($0.string(0) ?? "", $0.date(1) ?? .distantPast) }, uniquingKeysWith: max)
        for d in try s.deals(openOnly: true) {
            var numbers = ["days_in_stage": Double(max(0, words.days(from: d.stageChangedAt, to: now)))]
            var labels = ["stage": d.stage.rawValue], names: [String: String] = [:]
            if let o = d.orgID {
                labels["org"] = "org:" + FactID.compact(o)
                if let at = lastByOrg[o] { numbers["days_since_contact"] = Double(max(0, words.days(from: at, to: now))) }
            }
            if let n = d.orgName { names["org"] = PlainText.line(n, max: 60) }
            facts.append(Fact(id: "deal:" + FactID.compact(d.id), source: id, category: category, kind: .deal, text: PlainText.line(d.title, max: 100), date: d.stageChangedAt,
                              numbers: numbers, labels: labels, names: names))
        }

        // A follow-up is a reminder that knows its contact. It is open exactly as long as its reminder is.
        struct Link { let id, task: String; let contact, contactName, org, orgName: String? }
        let links = try s.db.query("""
            SELECT f.id, f.task_id, c.id, c.name, o.id, o.name FROM followups f LEFT JOIN contacts c ON c.id=f.contact_id LEFT JOIN orgs o ON o.id=c.org_id
            ORDER BY f.created_at DESC, f.id
            """) { Link(id: $0.string(0) ?? "", task: $0.string(1) ?? "", contact: $0.string(2), contactName: $0.string(3), org: $0.string(4), orgName: $0.string(5)) }
        if !links.isEmpty {
            let openTasks = Dictionary(try await tasks.openTasks().map { ($0.id.uuidString, $0) }, uniquingKeysWith: { a, _ in a })
            for l in links {
                guard let t = openTasks[l.task] else { continue }
                let title = PlainText.line(t.title)
                var labels = ["task": "task:" + FactID.compact(l.task)], names: [String: String] = [:]
                if let c = l.contact { labels["contact"] = c }      // the store's own id: the turn backend logs against it
                if let n = l.contactName { names["contact"] = PlainText.line(n, max: 60) }
                if let o = l.org { labels["org"] = "org:" + FactID.compact(o) }
                if let n = l.orgName { names["org"] = PlainText.line(n, max: 60) }
                facts.append(Fact(id: "follow_up:" + FactID.compact(l.id), source: id, category: Sensitivity.category(of: title, default: category), kind: .followUp, text: title, date: t.due,
                                  labels: labels, names: names))
            }
        }

        for a in try s.applications(openOnly: true) {
            guard let d = a.deadline else { continue }
            facts.append(Fact(id: "deadline:" + FactID.compact(a.id), source: id, category: category, kind: .deadline, text: PlainText.line(a.program, max: 80), date: d,
                              numbers: ["days_left": Double(words.days(from: now, to: d))],
                              labels: ["status": a.status.rawValue, "next_step": a.nextStep.trimmingCharacters(in: .whitespaces).isEmpty ? "no" : "yes"]))
        }
        return ComponentReport(id: id, facts: facts, asOf: now)
    }

    public func packJSON(query: String) async throws -> JSON {
        let t = now(); let r = try await report(now: t)
        return Self.json(r.facts, words: words, now: t)
    }

    static func json(_ facts: [Fact], words: DayWords, now: Date) -> JSON {
        guard !facts.isEmpty else { return .null }
        let deals = facts.filter { $0.kind == .deal }
        let stages = Dictionary(grouping: deals) { $0.labels["stage"] ?? "" }.sorted { $0.key < $1.key }.map { ($0.key, JSON.int($0.value.count)) }
        let due = facts.filter { $0.kind == .followUp }.compactMap(\.date)
        let deadlines = facts.filter { $0.kind == .deadline }.map { f -> JSON in
            .object([("id", .string(String(f.id.dropFirst(9)))), ("title", .string(f.text)), ("stage", .string(f.labels["status"] ?? "")), ("days_left", .int(Int(f.numbers["days_left"] ?? 0)))])
        }
        return .object([
            ("summary", .object([("pipeline", .object([("open_deals", .int(deals.count)), ("stages", .object(stages))])),
                                 ("followups", .object([("overdue", .int(due.filter { $0 < now }.count)),
                                                        ("due_today", .int(due.filter { $0 >= now && words.isToday($0, now: now) }.count))]))])),
            ("deadlines", .array(deadlines)),
        ])
    }
}
