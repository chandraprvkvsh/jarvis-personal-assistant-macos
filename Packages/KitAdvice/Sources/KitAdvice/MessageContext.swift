import Foundation

public enum MessageContext {
    typealias D = RuleData.MessageContext
    public static let sourceNames: [String: String] = Dictionary(D.SOURCE_NAMES, uniquingKeysWith: { a, _ in a })
    static let balancePrivate: [String: String] = Dictionary(D._BALANCE_PRIVATE, uniquingKeysWith: { a, _ in a })
    static let privateCats: Set<String> = RuleData.ContextPack.PRIVATE

    /// (group key, singular, plural). Health and relationship summaries are named one by one.
    static func noun(_ source: String, _ ref: String, _ category: String) -> (String, String, String) {
        if source == "balance" && privateCats.contains(category) {
            let label = balancePrivate[ref] ?? "your \(category) summary"
            return ("balance:\(ref)", label, label)
        }
        // message_context._noun: sources whose private items are named as "your <category> note summary" (kept by hand)
        if ["memory", "profile", "notes", "vault", "calendar", "plugins", "rituals"].contains(source) && privateCats.contains(category) {
            let label = "your \(category) note summary"
            return ("\(source):\(category)", label, label)
        }
        for row in D._NOUNS where row[0] == source && ref.hasPrefix(row[1]) {
            return ("\(row[0]):\(row[1])", row[2], row[3])
        }
        return (source, source, source)
    }

    static func plural(_ n: Int, _ one: String, _ many: String) -> String { one == many ? one : "\(n) \(n == 1 ? one : many)" }

    /// "I used: 3 tasks, 2 goals, your sleep summary; withheld: 4 health items".
    public static func ownerView(used: [(source: String, ref: String, category: String)], withheld: [(String, Int)],
                                 down: [String] = [], stale: Int = 0) -> String {
        var keys: [String] = []
        var groups: [String: (Int, String, String)] = [:]
        for it in used {
            let (key, one, many) = noun(it.source, it.ref, it.category)
            if let g = groups[key] { groups[key] = (g.0 + 1, g.1, g.2) } else { groups[key] = (1, one, many); keys.append(key) }
        }
        let parts = keys.map { k -> String in let g = groups[k]!; return plural(g.0, g.1, g.2) }
        var out = parts.isEmpty ? "I used nothing from your data" : "I used: " + parts.joined(separator: ", ")
        let held = withheld.filter { $0.1 > 0 }.sorted { Py.less($0.0, $1.0) }
        if !held.isEmpty {
            out += "; withheld: " + held.map { "\($0.1) \($0.0) item\($0.1 == 1 ? "" : "s")" }.joined(separator: ", ")
        }
        if !down.isEmpty { out += "; not reachable right now: " + down.map { sourceNames[$0] ?? $0 }.joined(separator: ", ") }
        if stale > 0 { out += "; \(stale) item\(stale == 1 ? "" : "s") older than a week" }
        return out + "."
    }
}

public enum PipelineText {
    static func n(_ v: JSON?) -> Int { if let i = v?.int, i > 0 { return i }; return 0 }
    static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String { n == 1 ? "\(n) \(one)" : "\(n) \(many ?? one + "s")" }
    static func daysPhrase(_ n: Int) -> String { n <= 0 ? "today" : n == 1 ? "tomorrow" : "in \(n) days" }

    /// Python `isinstance(v, int)` (bools count: True == 1).
    static func pyInt(_ v: JSON?) -> Int? {
        switch v { case let .int(i)?: return i; case let .bool(b)?: return b ? 1 : 0; default: return nil }
    }

    public static func lines(_ summary: JSON?, limit: Int = 6) -> [String] {
        guard let summary = summary, summary.isObject else { return [] }
        var out: [String] = []
        let pipe = (summary["pipeline"]?.isObject ?? false) ? summary["pipeline"]! : .object([])
        // pipe.get("open_deals", summary.get("open_deals", summary.get("deals")))
        let openRaw: JSON? = pipe["open_deals"] ?? (summary["open_deals"] ?? summary["deals"])
        let openDeals = n(openRaw)
        let stages = (pipe["stages"]?.isObject ?? false) ? pipe["stages"]! : .object([])
        if openDeals > 0 {
            var parts: [String] = []
            for st in RuleData.PipelineText._STAGES {
                let c = n(stages[st[0]])
                if c > 0 { parts.append("\(c) \(c == 1 ? st[1] : st[2])") }
            }
            out.append(plural(openDeals, "open deal") + (parts.isEmpty ? "" : " (\(parts.joined(separator: ", ")))"))
        }
        let moved = n(pipe["moved_forward_this_week"])
        if moved > 0 { out.append("\(plural(moved, "deal")) moved forward this week") }
        let fu = (summary["followups"]?.isObject ?? false) ? summary["followups"]! : .object([])
        let overdue = n(fu["overdue"]), today = n(fu["due_today"])
        if overdue > 0 || today > 0 {
            let bits = (overdue > 0 ? ["\(overdue) overdue"] : []) + (today > 0 ? ["\(today) due today"] : [])
            out.append("\(plural(overdue + today, "follow-up")): " + bits.joined(separator: ", "))
        }
        if let o = summary["outreach"], o.isObject, n(o["sent_this_week"]) > 0 || n(o["replies_this_week"]) > 0 {
            let sent = n(o["sent_this_week"]), rep = n(o["replies_this_week"])
            out.append("Outreach this week: \(plural(sent, "message")) sent, \(plural(rep, "reply", "replies"))")
        }
        if let apps = summary["applications"], apps.isObject, let ups = apps["upcoming_deadlines"]?.array {
            let dated = ups.filter { $0.isObject && pyInt($0["days_left"]) != nil && ($0["program"]?.truthy ?? false) }
            if !dated.isEmpty {
                var first = dated[0]
                for u in dated.dropFirst() where pyInt(u["days_left"])! < pyInt(first["days_left"])! { first = u }
                let d = pyInt(first["days_left"])!
                let when = d <= 0 ? "today" : daysPhrase(d)
                out.append("\(Py.prefix(first["program"]!.pyStr, 60)) application deadline \(when)")
            }
        }
        if let leads = summary["leads"], leads.isObject, n(leads["awaiting_review"]) > 0 {
            out.append("\(plural(n(leads["awaiting_review"]), "lead")) awaiting your review")
        }
        return Array(out.prefix(limit))
    }
}
