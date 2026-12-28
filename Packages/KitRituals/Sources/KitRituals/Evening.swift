import Foundation

public struct EveningAnswer: Equatable, Sendable {
    public var text: String, category: String
    public init(text: String, category: String) { self.text = text; self.category = category }
    var json: JSON { .object([("text", .string(text)), ("category", .string(category))]) }
}

public enum EveningSourceResult: Sendable { case value(JSON), failed }

public struct EveningStart: Equatable {
    public var day: String
    public var summary: String
    public var facts: [(String, OrderedCounts)]  // per source that returned something (in call order), counts only
    public var decisionsLogged: Int, notesAdded: Int
    public var down: [String]
    public var questions: [(key: String, text: String)]
    public var answers: [String: EveningAnswer]
    public var top3Hint: String

    public static func == (a: EveningStart, b: EveningStart) -> Bool { a.json == b.json }

    public var json: JSON {
        var f: [(String, JSON)] = facts.map { ($0.0, .object($0.1.map { ($0.0, .int($0.1)) })) }
        f.append(("decisions_logged", .int(decisionsLogged)))
        f.append(("notes_added", .int(notesAdded)))
        return .object([("day", .string(day)), ("summary", .string(summary)), ("facts", .object(f)), ("down", .array(down.map { .string($0) })),
                        ("questions", .array(questions.map { .object([("key", .string($0.key)), ("text", .string($0.text))]) })),
                        ("answers", .object(answers.map { ($0.key, $0.value.json) })), ("top3_hint", .string(top3Hint))])
    }
}

public struct EveningProposal: Equatable, Sendable {
    public var title: String, due: String
    /// Always true: the user confirms each one through `via`. This port has no way to create the task itself.
    public let needsConfirm = true
    public let via = RitualsData.Evening.QUICK_TASK
    var json: JSON { .object([("title", .string(title)), ("due", .string(due)), ("needs_confirm", .bool(true)), ("via", .string(via))]) }
}

public struct EveningLast: Equatable, Sendable {
    public var day: String?
    public var answers: [String: EveningAnswer]
    var json: JSON { .object([("day", day.map { .string($0) } ?? .null), ("answers", .object(answers.map { ($0.key, $0.value.json) }))]) }
}

public struct EveningHistoryDay: Equatable, Sendable {
    public var day: String
    public var answers: [String: EveningAnswer]
    public var withheld: Int
    var json: JSON { .object([("day", .string(day)), ("answers", .object(answers.map { ($0.key, $0.value.json) })), ("withheld", .int(withheld))]) }
}

public enum Evening {
    typealias C = RitualsData.Evening
    public static var questions: [(key: String, text: String, category: String)] { C.QUESTIONS.map { (key: $0.0, text: $0.1, category: $0.2) } }
    /// The three question keys (answers to `top3` go through `EveningStore.top3`).
    public static var keys: [String] { C.QUESTIONS.map { $0.0 } }
    public static let carryMax = RitualsData.Evening.CARRY_MAX
    static let sources: Set<String> = ["momentum", "focus_guard", "reminders", "activitywatch"]

    // MARK: normalisers (whole numbers only)

    /// {"handled", "total"}: each kept only when it is a whole number 0...99999.
    public static func reminders(_ raw: JSON?) -> OrderedCounts {
        guard let o = raw?.object else { return [] }
        _ = o
        var out: OrderedCounts = []
        for k in ["handled", "total"] { if let v = Week.int(raw?[k]) { out.append((k, v)) } }
        return out
    }

    /// {"active_minutes": n} when n is a non-zero whole number; else nothing.
    public static func activity(_ raw: JSON?) -> OrderedCounts {
        guard raw?.isObject == true else { return [] }
        if let m = Week.int(raw?["active_minutes"]), m != 0 { return [("active_minutes", m)] }
        return []
    }

    /// `_NORMALISE[sid](raw)`; nil for a source id the evening review does not read.
    public static func normalise(_ sid: String, _ raw: JSON?) -> OrderedCounts? {
        switch sid {
        case "momentum": return Week.momentum(raw)
        case "focus_guard": return Week.focus(raw)
        case "reminders": return reminders(raw)
        case "activitywatch": return activity(raw)
        default: return nil
        }
    }

    // MARK: summary

    static func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

    public static func summary(facts: [String: OrderedCounts], decisionsLogged: Int, notesAdded: Int, down: [String]) -> String {
        func get(_ sid: String, _ k: String) -> Int? { facts[sid]?.first(where: { $0.0 == k })?.1 }
        var parts: [String] = []
        if let m = facts["momentum"], !m.isEmpty {
            var bits: [String] = []
            if let f = get("momentum", "finished") { bits.append("\(plural(f, "task")) finished") }
            if let o = get("momentum", "open") { bits.append("\(o) still open") }
            parts.append("Planner: " + bits.joined(separator: ", ") + ".")
        }
        if let r = facts["reminders"], !r.isEmpty, let handled = get("reminders", "handled") {
            if let total = get("reminders", "total") { parts.append("Reminders: \(handled) of \(total) handled.") } else { parts.append("Reminders: \(handled) handled.") }
        }
        if let mins = get("activitywatch", "active_minutes"), mins != 0 {
            parts.append("Time at the computer today: \(mins / 60) h \(String(format: "%02d", mins % 60)) min.")
        }
        if let f = facts["focus_guard"], !f.isEmpty { parts.append("Focus guard: " + f.map { "\($0.0) \($0.1)" }.joined(separator: ", ") + ".") }
        var logged: [String] = []
        if decisionsLogged != 0 { logged.append(plural(decisionsLogged, "decision") + " logged") }
        if notesAdded != 0 { logged.append(plural(notesAdded, "note") + " added") }
        if !logged.isEmpty { parts.append("You " + logged.joined(separator: " and ") + " today.") }
        if parts.isEmpty { parts.append(C.LITTLE_DATA) }
        if !down.isEmpty { parts.append("These sources could not be reached: " + down.map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: ", ") + ".") }
        return parts.joined(separator: " ")
    }

    /// `Evenings.start`: today's summary and questions. Read-only. `sources` is in call order; ids the review does not read are
    /// ignored; a failed source is listed in `down`; a source that answered with nothing usable is neither a fact nor down.
    public static func start(day: CivilDate, sources: [(String, EveningSourceResult)], decisionsLogged: Int, notesAdded: Int, answers: [String: EveningAnswer]) -> EveningStart {
        var facts: [(String, OrderedCounts)] = []
        var byId: [String: OrderedCounts] = [:]
        var down: [String] = []
        for (sid, res) in sources where Self.sources.contains(sid) {
            switch res {
            case .failed: down.append(sid)
            case .value(let raw):
                let data = normalise(sid, raw) ?? []
                if !data.isEmpty { facts.append((sid, data)); byId[sid] = data }
            }
        }
        return EveningStart(day: day.iso, summary: summary(facts: byId, decisionsLogged: decisionsLogged, notesAdded: notesAdded, down: down), facts: facts,
                            decisionsLogged: decisionsLogged, notesAdded: notesAdded, down: down,
                            questions: questions.map { (key: $0.key, text: $0.text) }, answers: answers, top3Hint: RitualsData.Evening.TOP3_HINT)
    }

    /// Rows created inside the local calendar day `day` in `tz` (the `[midnight, next midnight)` window of `_count_today`).
    /// Zones whose midnight does not exist (DST at 00:00, e.g. Beirut) are not reproduced exactly.
    public static func countToday(epochs: [Int], day: CivilDate, tz: TimeZone) -> Int {
        guard let start = day.startEpoch(tz), let next = day.adding(days: 1)?.startEpoch(tz) else { return 0 }
        return epochs.filter { $0 >= start && $0 < next }.count
    }

    // MARK: calm wording (proactive/wording.is_calm)

    public static func isCalm(_ text: String) -> Bool { RxCache.get(C.CALM_BANNED).search(text) == nil }

    // MARK: prompt due time

    /// The prompt's id when it is due: enabled, not yet answered today and the local time has reached `hhmm`. Quiet hours and the
    /// daily cap are applied by the caller (`RitualsEngine`).
    public static func duePromptKey(day: CivilDate, hour: Int, minute: Int, enabled: Bool, answeredToday: Bool, hhmm: String) -> String? {
        if !enabled || answeredToday { return nil }
        guard let at = Quiet.minutes(hhmm, minutesOptional: false) else { return nil }
        if hour * 60 + minute < at { return nil }
        return "evening:\(day.iso)"
    }
}

/// A plain in-memory stand-in for `rit_evenings` (one row per day and question; a repeat answer replaces the row).
public struct EveningStore: Equatable, Sendable {
    public var rows: [String: [String: EveningAnswer]] = [:]  // day (ISO) -> question -> answer
    public init() {}

    typealias C = RitualsData.Evening

    public func answers(_ day: String) -> [String: EveningAnswer] { rows[day] ?? [:] }

    public mutating func put(day: String, question: String, text: String, category: String) { rows[day, default: [:]][question] = EveningAnswer(text: text, category: category) }

    @discardableResult
    public mutating func answer(question: String?, text: JSON?, category: JSON?, today: CivilDate) throws -> EveningLast {
        let keys = Evening.keys
        guard let q = question, keys.contains(q) else { throw RitualError("question must be one of: " + keys.joined(separator: ", ")) }
        let body = try Ritual.cleanText(text, 1000, "answer")
        let dflt = Evening.questions.first(where: { $0.key == q })!.category
        put(day: today.iso, question: q, text: body, category: try Ritual.cleanCategory(category, default: dflt))
        return last()
    }

    /// `top3`: keeps the user's tomorrow list and PROPOSES one task per line. Never creates a task: each proposal must be confirmed
    /// by the user through `EveningProposal.via`.
    public mutating func top3(_ titles: JSON?, today: CivilDate) throws -> (proposals: [EveningProposal], saved: EveningLast) {
        guard let list = titles?.array, !list.isEmpty else { throw RitualError("give at least one thing for tomorrow") }
        let clean = try list.prefix(C.TOP3).map { try Ritual.cleanText($0, 200, "item") }
        put(day: today.iso, question: "top3", text: clean.joined(separator: "; "), category: "general")
        let due = today.adding(days: 1)?.iso ?? today.iso
        return (clean.map { EveningProposal(title: $0, due: due) }, last())
    }

    public func last() -> EveningLast {
        guard let day = rows.filter({ !$0.value.isEmpty }).keys.max() else { return EveningLast(day: nil, answers: [:]) }
        return EveningLast(day: day, answers: answers(day))
    }

    public func answeredToday(_ today: CivilDate) -> Bool { !answers(today.iso).isEmpty }

    @discardableResult
    public mutating func purge(days: Int, today: CivilDate) -> Int {
        guard days > 0, let cutoff = today.adding(days: -days)?.iso else { return 0 }
        var n = 0
        for day in rows.keys where day < cutoff {
            n += rows[day]?.count ?? 0
            rows[day] = nil
        }
        return n
    }

    /// Every answer as (day, question, text, category), sorted by day then question (the forget/export view of `rit_evenings`).
    public var allRows: [(day: String, question: String, text: String, category: String)] {
        rows.keys.sorted().flatMap { d in rows[d]!.keys.sorted().map { q in (d, q, rows[d]![q]!.text, rows[d]![q]!.category) } }
    }

    /// The newest `days` (clamped to 1...30) days with answers. `modelSafe` drops private-tagged answers and counts them in `withheld`.
    public func history(days: Int = 7, modelSafe: Bool = false) -> [EveningHistoryDay] {
        let n = max(1, min(days, 30))
        return rows.filter { !$0.value.isEmpty }.keys.sorted(by: >).prefix(n).map { day in
            var ans = answers(day)
            var hidden = 0
            if modelSafe {
                let kept = ans.filter { RitualsData.Week.SAFE.contains($0.value.category) }
                hidden = ans.count - kept.count
                ans = kept
            }
            return EveningHistoryDay(day: day, answers: ans, withheld: hidden)
        }
    }

    public func carryOver(on: CivilDate?, today: CivilDate) -> String? {
        let base = on ?? today
        guard let y = base.adding(days: -1), let a = answers(y.iso)["open"], RitualsData.Week.SAFE.contains(a.category) else { return nil }
        var text = Py.split(a.text).joined(separator: " ")
        if Py.len(text) > Evening.carryMax { text = Py.rstrip(Py.slice(text, nil, Evening.carryMax - 1)) + "\u{2026}" }
        return Evening.isCalm(text) ? text : nil
    }
}

public extension CivilDate {
    /// Epoch of local midnight of this date in `tz` (`datetime.combine(d, time(), tzinfo=tz).timestamp()`).
    func startEpoch(_ tz: TimeZone) -> Int? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        guard let d = cal.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        return Int(d.timeIntervalSince1970)
    }
}
