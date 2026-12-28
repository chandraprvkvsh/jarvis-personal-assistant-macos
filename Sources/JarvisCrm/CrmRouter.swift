import Foundation
import JarvisCore

/// Deals commands, matched on the whole sentence by rules (no model). A sentence that names nobody the store knows is NOT
/// captured, so "I called him" and every ordinary reminder still go the normal way.
public final class CrmRouter: UtteranceRouter, @unchecked Sendable {
    public typealias CreateReminder = @Sendable (_ title: String, _ whenText: String) async -> String?       // returns the new task id
    public typealias OpenTaskIDs = @Sendable (_ ids: [String]) async throws -> Set<String>

    let store: CrmStore
    let now: @Sendable () -> Date
    let tz: TimeZone
    let createReminder: CreateReminder
    let openTaskIDs: OpenTaskIDs
    /// The reminders' real due dates. A task listed with nil has none; one not listed is read back with the words it was set with.
    public typealias DueDates = @Sendable (_ ids: [String]) async -> [String: Date?]
    let dueDates: DueDates

    public init(store: CrmStore, timeZone: TimeZone, now: @escaping @Sendable () -> Date = { Date() },
                createReminder: @escaping CreateReminder, openTaskIDs: @escaping OpenTaskIDs,
                dueDates: @escaping DueDates = { _ in [:] }) {
        self.store = store; self.tz = timeZone; self.now = now; self.createReminder = createReminder; self.openTaskIDs = openTaskIDs; self.dueDates = dueDates
    }

    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    static func groups(_ r: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)).trimmingCharacters(in: .whitespaces) }
    }
    static func normalise(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,\t\n"))
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"^(?:(?:hey |hi |ok |okay )?jarvis,? ?)+"#, with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"^(?:please |can you |could you )+"#, with: "", options: [.regularExpression, .caseInsensitive])
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
    }

    static let addContact = rx(#"^add (?:a |an |new )*(?:contact|person|prospect)\s+(.+?)(?:\s+(?:at|from|of|with)\s+(.+?))?(?:\s+as\s+(?:the\s+|a\s+|an\s+)?(.+))?$"#)
    static let addLead = rx(#"^add (?:a |an |new )*lead\s+(?:called\s+|named\s+)?(.+)$"#)
    static let addDeal = rx(#"^(?:add|create|start|open) (?:a |an |new )*(?:deal|opportunity)(?: called| named| for| with)?\s+(.+?)(?:\s+(?:with|at|for)\s+(.+))?$"#)
    static let move = rx(#"^(?:move|advance|push)\s+(.+?)\s+to\s+(lead|contacted|call|proposal|won|lost)$"#)
    static let mark = rx(#"^mark\s+(.+?)\s+(?:as\s+)?(won|lost)$"#)
    static let weWon = rx(#"^we\s+(won|lost)\s+(?:the\s+)?(.+)$"#)
    static let logWith = rx(#"^(?:log|record)\s+(?:a\s+)?(call|email|meeting|chat)\s+with\s+(.+?)(?:\s+about\s+(.+))?$"#)
    static let iDid = rx(#"^i\s+(called|emailed|met(?: with)?|spoke (?:to|with)|talked (?:to|with)|messaged)\s+(.+?)(?:\s+about\s+(.+))?$"#)
    static let followUp = rx(#"^(?:follow up|follow-up|chase)\s+with\s+(.+?)(?:\s+((?:on|in|by|next|tomorrow|today|tonight|at|this|after)\b.*))?$"#)
    static let applied = rx(#"^i(?:'ve| have)?\s+applied\s+(?:to|for)\s+(?:the\s+)?(.+)$"#)
    static let trackApp = rx(#"^(?:track|add)\s+(?:an?\s+)?application\s+(?:to|for)\s+(?:the\s+)?(.+?)(?:\s+(?:due|deadline|by)\s+(.+))?$"#)
    static let deadline = rx(#"^(?:the\s+)?(.+?)\s+(?:application\s+)?deadline\s+(?:is|on|for)\s+(.+)$"#)
    static let setAppStatus = rx(#"^(?:mark|set)\s+(?:the\s+)?(.+?)\s+application\s+(?:as\s+)?(preparing|submitted|interview|accepted|rejected|withdrawn)$"#)
    static let pipelineQ = rx(#"^(?:what(?:'s| is) in |show (?:me )?|how(?:'s| is| are) )?(?:my )?(?:sales )?(?:pipeline|deals)(?: status| looking| doing)?$"#)
    static let followQ = rx(#"^(?:(?:who|what) do i (?:need to|have to|still need to) follow up(?: with| on)?|(?:my )?follow-?ups|who should i follow up with|who(?:'s| is) waiting on me|(?:any|what) follow-?ups(?: do i have)?(?: today)?|do i have any follow-?ups(?: today)?|who do i follow up with(?: today)?)$"#)
    static let appsQ = rx(#"^(?:(?:what|which) applications (?:are )?(?:due|open|pending|coming up)|(?:my )?applications|(?:any )?(?:application )?deadlines(?: coming up)?)$"#)
    static let whoIs = rx(#"^(?:who is|tell me about|what do i know about|when did i last (?:talk|speak) (?:to|with))\s+(.+)$"#)

    /// The phrases as the docs give them, one request and no more. The model has no tool for most of them and would make something
    /// up; for a new contact it has one that takes no role.
    public static func isFixed(_ raw: String) -> Bool {
        let t = normalise(raw)
        return [pipelineQ, followQ, appsQ, trackApp, setAppStatus, addContact, addLead, addDeal].contains { groups($0, t) != nil }
    }

    public func route(_ raw: String) async -> RoutedReply? {
        let t = Self.normalise(raw)
        guard !t.isEmpty, t.count < 300 else { return nil }
        do { if let line = try await handle(t) { return RoutedReply(lines: [line]) } }
        catch CrmError.ambiguous(let names) { return RoutedReply(lines: ["Which one: " + names.joined(separator: ", or ") + "? Say it again with the full name."]) }
        catch CrmError.notFound(let n) { return RoutedReply(lines: ["I do not know \(n) yet. Say: add contact \(n), and then the company."]) }
        catch CrmError.invalid(let m) { return RoutedReply(lines: ["I could not do that: \(m)."]) }
        catch { return RoutedReply(lines: ["The deal notes failed: \(error)."]) }
        return nil
    }

    /// nil only for a name nobody has. A name that fits several, or a store that cannot be read, goes on to `route`, which says so.
    private func known<T>(_ find: () throws -> T) throws -> T? {
        do { return try find() } catch CrmError.notFound { return nil }
    }

    func handle(_ t: String) async throws -> String? {
        let n = now()
        // queries first: whole-sentence and harmless
        if Self.pipelineQ.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return try pipelineLine() }
        if Self.followQ.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return try await followUpLine() }
        if Self.appsQ.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return try applicationsLine() }

        if let g = Self.groups(Self.addContact, t), let name = g[1] {
            let c = try store.addContact(name: name, org: g[2], role: g[3] ?? "", now: n)
            return "Noted, sir. \(c.name)\(c.orgName.map { " at \($0)" } ?? "") is in your contacts."
        }
        if let g = Self.groups(Self.addLead, t), let name = g[1] {
            let d = try store.addDeal(title: name, org: name, now: n)
            return "A new lead: \(d.title). It starts at the lead stage."
        }
        if let g = Self.groups(Self.addDeal, t), let title = g[1] {
            let d = try store.addDeal(title: title, org: g[2], now: n)
            return "Deal \(d.title) opened at the lead stage."
        }
        if let g = Self.groups(Self.move, t), let q = g[1], let st = g[2].flatMap({ DealStage(rawValue: $0.lowercased()) }) { return try moveDeal(q, st, n) }
        if let g = Self.groups(Self.mark, t), let q = g[1], let st = g[2].flatMap({ DealStage(rawValue: $0.lowercased()) }), try known({ try store.deal(named: q) }) != nil { return try moveDeal(q, st, n) }
        if let g = Self.groups(Self.weWon, t), let st = g[1].flatMap({ DealStage(rawValue: $0.lowercased()) }), let q = g[2], try known({ try store.deal(named: q) }) != nil { return try moveDeal(q, st, n) }

        if let g = Self.groups(Self.logWith, t), let kind = g[1], let who = g[2] {
            let c = try store.contact(named: who); try store.log(kind: kind.lowercased(), with: c, text: g[3] ?? "", at: n)
            return "Logged the \(kind.lowercased()) with \(c.name)."
        }
        if let g = Self.groups(Self.iDid, t), let verb = g[1], let who = g[2], let c = try known({ try store.contact(named: who) }) {    // unknown names fall through
            let kind = verb.hasPrefix("called") || verb.hasPrefix("spoke") || verb.hasPrefix("talked") ? "call" : verb.hasPrefix("emailed") ? "email" : verb.hasPrefix("met") ? "meeting" : "chat"
            try store.log(kind: kind, with: c, text: g[3] ?? "", at: n)
            return "Logged: \(kind) with \(c.name)."
        }
        if let g = Self.groups(Self.followUp, t), let who = g[1], let c = try known({ try store.contact(named: who) }) {
            let whenText = g[2] ?? "tomorrow at 9am"
            let title = "Follow up with \(c.name)\(c.orgName.map { " (\($0))" } ?? "")"
            guard let taskID = await createReminder(title, whenText) else { return "I could not set that reminder. Try: remind me to follow up with \(c.name) on Friday." }
            try store.addFollowUp(taskID: taskID, contact: c, title: title, dueText: whenText, now: n)
            return "Follow-up with \(c.name) is set for \(whenText). I will nag."
        }
        if let g = Self.groups(Self.applied, t), let prog = g[1] {
            let a = try store.application(program: prog, status: .submitted, now: n)
            return "Marked \(a.program) as submitted. Fingers crossed, sir."
        }
        if let g = Self.groups(Self.setAppStatus, t), let q = g[1], let st = g[2].flatMap({ AppStatus(rawValue: $0.lowercased()) }) {
            let a = try store.findApplication(q); _ = try store.application(program: a.program, status: st, now: n)
            return "\(a.program) is now \(st.rawValue)."
        }
        if let g = Self.groups(Self.trackApp, t), let prog = g[1] {
            let due = try g[2].map { try parseDate($0, n) }
            let a = try store.application(program: prog, status: .idea, deadline: due, now: n)
            return "Tracking \(a.program)\(a.deadline.map { ", due \(dayText($0))" } ?? "")."
        }
        if let g = Self.groups(Self.deadline, t), let prog = g[1], let when = g[2], !prog.lowercased().hasPrefix("what") {
            let due = try parseDate(when, n)
            let a = try store.application(program: prog, deadline: due, now: n)
            return "\(a.program) deadline is \(dayText(due))."
        }
        if let g = Self.groups(Self.whoIs, t), let who = g[1], let c = try known({ try store.contact(named: who) }) {
            var s = "\(c.name)\(c.orgName.map { " at \($0)" } ?? "")."
            s += c.lastContacted.map { " Last contacted \(dayText($0))." } ?? " No contact logged yet."
            let deals = try store.deals(openOnly: true).filter { $0.orgID != nil && $0.orgID == c.orgID }
            if !deals.isEmpty { s += " Open deal: " + deals.map { "\($0.title) (\($0.stage.rawValue))" }.joined(separator: ", ") + "." }
            return s
        }
        return nil
    }

    func moveDeal(_ q: String, _ st: DealStage, _ n: Date) throws -> String {
        let d = try store.deal(named: q); try store.move(deal: d, to: st, now: n)
        return st == .won ? "\(d.title) is won. Well, sir." : st == .lost ? "\(d.title) is marked lost. On to the next." : "\(d.title) moved to \(st.rawValue)."
    }

    func parseDate(_ s: String, _ n: Date) throws -> Date {
        guard let r = TimeResolver(timeZone: tz).resolve(s, now: n, kind: .by) else { throw CrmError.invalid("I could not read the date \"\(s)\"") }
        return r.date
    }
    func dayText(_ d: Date) -> String { let f = DateFormatter(); f.timeZone = tz; f.dateFormat = "EEE d MMM"; return f.string(from: d) }

    // MARK: spoken summaries
    public func pipelineLine() throws -> String {
        let open = try store.deals(openOnly: true)
        if open.isEmpty { return "No open deals. Add one: add lead, and the company name." }
        let wl = try store.wonLostSince(now().addingTimeInterval(-30 * 86400))
        let shown = open.prefix(4).map { "\($0.title) (\($0.stage.rawValue))" }.joined(separator: ", ")
        return "\(open.count) open deal\(open.count == 1 ? "" : "s"): \(shown)\(open.count > 4 ? ", and \(open.count - 4) more" : ""). Last 30 days: \(wl.won) won, \(wl.lost) lost."
    }
    public func followUpLine() async throws -> String {
        let all = try store.followUps()
        let open = try await openTaskIDs(all.map(\.taskID))
        let pending = all.filter { open.contains($0.taskID) }
        if pending.isEmpty { return "No follow-ups waiting. Either you are on top of it or nobody is writing back." }
        let dates = await dueDates(pending.map(\.taskID)), t = now()
        func due(_ id: String) -> Date { (dates[id] ?? nil) ?? .distantFuture }
        // Late ones first, so that five names never hide one of them.
        let ordered = pending.filter { due($0.taskID) < t }.sorted { due($0.taskID) < due($1.taskID) } + pending.filter { due($0.taskID) >= t }
        let names = ordered.prefix(5).map { p -> String in
            guard let known = dates[p.taskID] else { return "\(p.contactName) (\(p.dueText))" }
            guard let d = known else { return p.contactName }
            return "\(p.contactName) (\(d < t ? "overdue since \(dayText(d))" : Voice.describe(d, now: t, timeZone: tz)))"
        }
        return "\(pending.count) follow-up\(pending.count == 1 ? "" : "s"): " + names.joined(separator: ", ") + "."
    }
    public func applicationsLine() throws -> String {
        let apps = try store.applications(openOnly: true)
        if apps.isEmpty { return "No open applications. Say: track application to, and the program." }
        return apps.prefix(5).map { a in "\(a.program) \(a.status.rawValue)\(a.deadline.map { ", due \(dayText($0))" } ?? "")" }.joined(separator: "; ") + "."
    }

    /// Lines for the "my day" window.
    public func card() async -> [String] {
        var lines: [String] = []
        if let open = try? store.deals(openOnly: true), !open.isEmpty {
            let by = Dictionary(grouping: open, by: \.stage)
            lines.append("Pipeline: " + DealStage.allCases.filter(\.isOpen).compactMap { s in by[s].map { "\($0.count) \(s.rawValue)" } }.joined(separator: ", "))
        }
        if let line = try? await followUpLine(), !line.hasPrefix("No follow-ups") { lines.append(line) }
        if let apps = try? store.applications(openOnly: true).filter({ $0.deadline != nil }).prefix(3) {
            for a in apps { lines.append("\(a.program): due \(dayText(a.deadline!)) (\(a.status.rawValue))") }
        }
        return lines
    }
}
