import Foundation

public typealias OrderedCounts = [(String, Int)]

public struct WeekFacts {
    public var momentum: OrderedCounts = []
    public var focusGuard: OrderedCounts = []
    public var balance: OrderedCounts = []
    public var decisionsLogged: Int = 0
    public init() {}
}

public enum Week {
    typealias C = RitualsData.Week
    static var safe: [String] { C.SAFE }

    public static func weekStart(of d: CivilDate) -> String { d.weekStart }

    /// A small whole number (0...99999), else nil. JSON bools and floats are not whole numbers.
    public static func int(_ v: JSON?) -> Int? {
        if let i = v?.int, (0...99_999).contains(i) { return i }
        return nil
    }

    static func count(_ raw: [(String, JSON)], _ keys: [String]) -> Int? {
        for k in keys {
            let v = raw.last(where: { $0.0 == k })?.1
            if let a = v?.array { return min(a.count, 99_999) }
            if let n = int(v) { return n }
        }
        return nil
    }

    public static func momentum(_ raw: JSON?) -> OrderedCounts {
        guard let o = raw?.object else { return [] }
        var out: OrderedCounts = []
        if let n = count(o, ["completed_count", "completed"]) { out.append(("finished", n)) }
        if let n = count(o, ["open_count", "tasks"]) { out.append(("open", n)) }
        if let n = count(o, ["stale_count"]) { out.append(("stale", n)) }
        return out
    }

    static func put(_ list: inout [(String, JSON)], _ k: String, _ v: JSON) {
        if let i = list.firstIndex(where: { $0.0 == k }) { list[i].1 = v } else { list.append((k, v)) }
    }

    static func labelOK(_ s: String) -> Bool { RxCache.get(C.LABEL).search(s) != nil }

    public static func focus(_ raw: JSON?) -> OrderedCounts {
        guard let o = raw?.object else { return [] }
        var flat: [(String, JSON)] = []
        for (k, v) in o where !v.isObject { put(&flat, k, v) }
        if let nested = o.last(where: { $0.0 == "counts" })?.1.object { for (k, v) in nested { put(&flat, k, v) } }
        var out: [(String, JSON)] = []
        for (k, v) in flat {
            let label = k.replacingOccurrences(of: "_", with: " ").lowercased()
            if let n = int(v), n != 0, labelOK(label) { put(&out, label, .int(n)) }
        }
        return out.prefix(6).map { ($0.0, $0.1.int ?? 0) }
    }

    /// Planner Balance rows for the startup and general areas only; body and relationship rows stay private.
    /// `raw` is an attribute bag: either {"week": {"rows": [...]}} or {"rows": [...]}.
    public static func balance(_ raw: JSON?) -> OrderedCounts {
        var weekJSON: JSON? = raw
        if let r = raw, r.isObject, let w = r["week"] { weekJSON = w }
        guard let rows = weekJSON?["rows"]?.array else { return [] }
        var out: [(String, JSON)] = []
        for r in rows.prefix(12) {
            guard r.isObject else { continue }
            let cat = r["category"]?.string
            let available = r["available"]?.truthy ?? true
            guard let c = cat, safe.contains(c), available else { continue }
            let done = int(r["done"]), target = int(r["target"])
            let label = (r["metric"]?.pyStr ?? "").replacingOccurrences(of: "_", with: " ").lowercased()
            if let d = done, labelOK(label) {
                put(&out, label, .int(d))
                if let t = target, t != 0 { put(&out, label + " target", .int(t)) }
            }
        }
        return out.map { ($0.0, $0.1.int ?? 0) }
    }

    public static func summary(_ f: WeekFacts, down: [String], last: String?) -> String {
        var parts: [String] = []
        if !f.momentum.isEmpty {
            var bits: [String] = []
            for (k, v) in f.momentum {
                switch k {
                case "finished": bits.append("\(v) task\(v == 1 ? "" : "s") finished")
                default: break
                }
            }
            if let v = f.momentum.first(where: { $0.0 == "open" })?.1 { bits.append("\(v) still open") }
            if let v = f.momentum.first(where: { $0.0 == "stale" })?.1 { bits.append("\(v) waiting over 14 days") }
            parts.append("Planner: " + bits.joined(separator: ", ") + ".")
        }
        for (items, label) in [(f.focusGuard, "Focus guard"), (f.balance, "Balance")] where !items.isEmpty {
            parts.append("\(label): " + items.map { "\($0.0) \($0.1)" }.joined(separator: ", ") + ".")
        }
        if f.decisionsLogged != 0 { parts.append("You logged \(f.decisionsLogged) decision\(f.decisionsLogged == 1 ? "" : "s") in your journal.") }
        if parts.isEmpty { parts.append("I have little data for this week from my sources.") }
        if !down.isEmpty {
            let names = down.map { d in C.LABELS.first(where: { $0.0 == d })?.1 ?? d }
            parts.append("These sources could not be reached: " + names.joined(separator: ", ") + ".")
        }
        if let l = last, !l.isEmpty { parts.append("Last week you committed to: \(l)") }
        return parts.joined(separator: " ")
    }

    public struct Answer: Equatable { public var question: String, text: String, category: String }

    public static func validateAnswer(question: String?, text: JSON?, category: JSON?) throws -> Answer {
        let keys = C.QUESTIONS.map { $0.0 }
        guard let q = question, keys.contains(q) else { throw RitualError("question must be one of: " + keys.joined(separator: ", ")) }
        let body = try Ritual.cleanText(text, 1000, "answer")
        let dflt = C.QUESTIONS.first(where: { $0.0 == q })!.2
        return Answer(question: q, text: body, category: try Ritual.cleanCategory(category, default: dflt))
    }
}
