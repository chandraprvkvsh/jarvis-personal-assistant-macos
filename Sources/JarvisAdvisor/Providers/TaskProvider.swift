import Foundation
import JarvisCore
import KitAdvice

/// Reminders and tasks, read from the task store in process. Notes, evidence and event payloads are never read.
public struct TaskProvider: ComponentProvider {
    public let id = "momentum"
    public let category = "general"
    let store: TaskStore
    let words: DayWords
    let now: @Sendable () -> Date

    public init(store: TaskStore, timeZone: TimeZone, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; words = DayWords(timeZone: timeZone); self.now = now
    }

    public func report(now: Date) async throws -> ComponentReport {
        var facts: [Fact] = []
        for t in try await store.openTasks() {
            let state = try await store.state(for: t.id)
            var numbers: [String: Double] = ["slips": Double(t.slipCount), "priority": Double(t.priority), "ignored": Double(state?.ignoredCount ?? 0),
                                             "age_days": Double(max(0, words.days(from: t.createdAt, to: now)))]
            if let s = t.snoozedUntil { numbers["snoozed_until"] = s.timeIntervalSince1970 }
            var labels = ["deadline": t.kind == .by ? "by" : "at"]
            if t.recurrence != nil { labels["recurring"] = "yes" }
            let title = PlainText.line(t.title)
            facts.append(Fact(id: "task:" + FactID.compact(t.id.uuidString), source: id, category: Sensitivity.category(of: title, default: category), kind: .task,
                              text: title, date: t.due, numbers: numbers, labels: labels))
        }
        return ComponentReport(id: id, facts: Self.byUrgency(facts), asOf: now)
    }

    public func packJSON(query: String) async throws -> JSON {
        let t = now(); let r = try await report(now: t)
        return Self.json(r.facts, words: words, now: t)
    }

    /// Dated tasks by date (so what is overdue leads), then undated ones, oldest first.
    static func byUrgency(_ facts: [Fact]) -> [Fact] {
        facts.sorted { a, b in
            switch (a.date, b.date) {
            case let (x?, y?): return x != y ? x < y : a.id < b.id
            case (_?, nil): return true
            case (nil, _?): return false
            default: let x = a.numbers["age_days"] ?? 0, y = b.numbers["age_days"] ?? 0; return x != y ? x > y : a.id < b.id
            }
        }
    }

    /// `ContextPack` keeps only the date of `due_date`, so the time and the number of moves go into the title line.
    static func json(_ facts: [Fact], words: DayWords, now: Date) -> JSON {
        guard !facts.isEmpty else { return .null }
        let stale = facts.filter { ($0.numbers["age_days"] ?? 0) > 14 }.count
        return .object([("tasks", .array(facts.map { f in .object([("id", .string(String(f.id.dropFirst(5)))), ("title", .string(line(f, words: words, now: now)))]) })),
                        ("stale_count", .int(stale))])
    }

    /// A title that touches private life goes to the model as "A private reminder", whatever the consent says.
    static func line(_ f: Fact, words: DayWords, now: Date) -> String {
        var bits: [String] = []
        if let d = f.date { bits.append(words.due(d, now: now)) }
        if let s = f.numbers["slips"], s > 0 { bits.append("moved \(DayWords.plural(Int(s), "time"))") }
        let title = Sensitivity.isPrivate(f.category) ? "A private reminder" : String(f.text.prefix(120))
        return title + (bits.isEmpty ? "" : " (\(bits.joined(separator: ", ")))")
    }
}

/// What the task history says about focus: counts only, no titles.
public struct HistoryProvider: ComponentProvider {
    public let id = "focus_guard"
    public let category = "general"
    let store: TaskStore
    let words: DayWords
    let now: @Sendable () -> Date

    public init(store: TaskStore, timeZone: TimeZone, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store; words = DayWords(timeZone: timeZone); self.now = now
    }

    public func report(now: Date) async throws -> ComponentReport {
        let all = try await store.allTasks()
        guard !all.isEmpty else { return ComponentReport(id: id, status: .empty, asOf: now) }
        let open = all.filter { $0.status == .open }
        let doneDays = all.compactMap { $0.status == .done ? $0.completedAt : nil }.filter { $0 <= now }.map { words.days(from: $0, to: now) }
        // Completions per day over the 14 full days before today. Today is left out: it is not over yet.
        let perDay = (1...14).map { d in doneDays.filter { $0 == d }.count }.sorted()
        let median = (perDay[6] + perDay[7]) / 2
        let rows: [(String, String, Int)] = [
            ("open", "open", open.count),
            ("overdue", "overdue", open.filter { ($0.due ?? .distantFuture) < now }.count),
            ("due_today", "due later today", open.filter { t in t.due.map { $0 >= now && words.isToday($0, now: now) } ?? false }.count),
            ("done_today", "done today", doneDays.filter { $0 == 0 }.count),
            ("done_last_week", "done in the last 7 days", doneDays.filter { $0 < 7 }.count),
            ("moved_twice_or_more", "moved twice or more", open.filter { $0.slipCount >= 2 }.count),
            ("usual_day", "usually done in a day", median),
        ]
        return ComponentReport(id: id, status: .ready, facts: rows.map {
            Fact(id: "count:" + $0.0, source: id, category: category, kind: .count, text: $0.1, numbers: ["n": Double($0.2)])
        }, asOf: now)
    }

    public func packJSON(query: String) async throws -> JSON {
        let facts = try await report(now: now()).facts
        guard !facts.isEmpty else { return .null }
        return .object([("counts", .object(facts.map { (String($0.id.dropFirst(6)), .int(Int($0.numbers["n"] ?? 0))) }))])
    }
}

public struct MemoryProvider: ComponentProvider {
    public let id = "memory"
    public let category = ConsentCategories.unclassified
    let store: TaskStore
    public init(store: TaskStore) { self.store = store }

    public func report(now: Date) async throws -> ComponentReport {
        ComponentReport(id: id, facts: try await store.memories().map { m in
            let text = PlainText.line(m.text, max: 500)
            return Fact(id: "memory:" + FactID.compact(m.id.uuidString), source: id, category: Sensitivity.category(of: m.text, default: "general"), kind: .memory, text: text, date: m.createdAt)
        }, asOf: now)
    }
    public func packJSON(query: String) async throws -> JSON {
        let facts = try await report(now: Date()).facts
        return facts.isEmpty ? .null : .array(facts.map { f in
            .object([("id", .string(String(f.id.dropFirst(7)))), ("text", .string(f.text)), ("category", .string(f.category)),
                     ("ts", .int(Int(f.date?.timeIntervalSince1970 ?? 0)))])
        })
    }
}
