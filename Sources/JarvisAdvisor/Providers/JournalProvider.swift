import Foundation
import JarvisJournal
import KitAdvice

/// Notes, open decisions and spending totals from the journal. What an expense was for is never read.
public struct JournalProvider: ComponentProvider {
    public let id = "notes"
    public let category = "general"
    static let recentNotes = 50
    let open: @Sendable () throws -> JournalStore?
    let words: DayWords
    let now: @Sendable () -> Date

    /// `open` returns nil when the file does not exist yet, so asking for advice never creates it.
    public init(open: @escaping @Sendable () throws -> JournalStore?, timeZone: TimeZone, now: @escaping @Sendable () -> Date = { Date() }) {
        self.open = open; words = DayWords(timeZone: timeZone); self.now = now
    }

    public func report(now: Date) async throws -> ComponentReport {
        guard let s = try open() else { return ComponentReport(id: id, status: .empty, asOf: now) }
        var facts = try s.notes(limit: Self.recentNotes).map { n in
            Fact(id: "note:" + FactID.compact(n.id), source: id, category: Sensitivity.category(of: n.text, default: category), kind: .note, text: PlainText.line(n.text, max: 500), date: n.at)
        }
        facts += try s.decisions(openOnly: true).map { d in
            var numbers = ["age_days": Double(max(0, words.days(from: d.at, to: now)))]
            if let c = d.confidence { numbers["confidence"] = Double(c) }
            return Fact(id: "decision:" + FactID.compact(d.id), source: id, category: Sensitivity.category(of: d.text, default: category), kind: .decision, text: PlainText.line(d.text, max: 300),
                        date: d.at, numbers: numbers)
        }
        // Totals per currency: the last 7 days, and the average week of the 28 days before them.
        let week = try s.spending(since: now.addingTimeInterval(-7 * 86400))
        let before = Dictionary(try s.spending(since: now.addingTimeInterval(-35 * 86400)).map { ($0.currency, $0) }, uniquingKeysWith: { a, _ in a })
        facts += week.map { w in
            var numbers = ["amount": w.total, "entries": Double(w.count), "days": 7]
            if let b = before[w.currency], b.count > w.count {
                numbers["baseline_week"] = max(0, b.total - w.total) / 4; numbers["baseline_entries"] = Double(b.count - w.count)
            }
            return Fact(id: "spending:" + w.currency, source: id, category: "finance", kind: .spending, text: w.currency, numbers: numbers)
        }
        return ComponentReport(id: id, facts: facts, asOf: now)
    }

    public func packJSON(query: String) async throws -> JSON {
        let facts = try await report(now: now()).facts
        return facts.isEmpty ? .null : .array(facts.map { json($0) })
    }

    /// Notes carry no time in the pack, so their date is written into the line.
    func json(_ f: Fact) -> JSON {
        let text: String, on = f.date.map { words.date($0) } ?? ""
        switch f.kind {
        case .spending:
            text = "Spending in the last 7 days: \(f.text) \(Self.amount(f.numbers["amount"] ?? 0)) across \(DayWords.plural(Int(f.numbers["entries"] ?? 0), "expense"))"
        case .decision:
            text = "Decision, \(on)\(f.numbers["confidence"].map { ", \(Int($0))% sure" } ?? ""), outcome not recorded: \(f.text)"
        default: text = "Note, \(on): \(f.text)"
        }
        var o: [(String, JSON)] = [("text", .string(text)), ("category", .string(f.category))]
        if f.kind != .spending { o.insert(("id", .string(String(f.id.split(separator: ":")[1]))), at: 0) }
        return .object(o)
    }

    static func amount(_ v: Double) -> String {
        let f = NumberFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.numberStyle = .decimal; f.usesGroupingSeparator = true; f.groupingSeparator = ","; f.groupingSize = 3
        f.maximumFractionDigits = v == v.rounded() ? 0 : 2; f.minimumFractionDigits = f.maximumFractionDigits
        return f.string(from: NSNumber(value: v)) ?? String(v)
    }
}
