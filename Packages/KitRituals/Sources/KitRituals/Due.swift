import Foundation
import KitAdvice

public struct DecisionRecord: Equatable, Sendable {
    public var id: Int, decision: String, checkBack: String, category: String, outcome: String?, premortemId: Int?
    public init(id: Int, decision: String, checkBack: String, category: String, outcome: String?, premortemId: Int?) {
        self.id = id; self.decision = decision; self.checkBack = checkBack; self.category = category; self.outcome = outcome; self.premortemId = premortemId
    }
}
public struct PremortemRecord: Equatable, Sendable {
    public var id: Int, decision: String, checkBack: String, category: String, status: String
    public init(id: Int, decision: String, checkBack: String, category: String, status: String) {
        self.id = id; self.decision = decision; self.checkBack = checkBack; self.category = category; self.status = status
    }
}

/// Everything `due_today` reads. Raw JSON text for the two settings rows (nil = no row), like the settings table.
public struct RitualsSnapshot: Sendable {
    public var settingsRaw: String?
    public var briefingRaw: String?
    public var premortems: [PremortemRecord] = []
    public var decisions: [DecisionRecord] = []
    public var dates: [DateRecord] = []
    public var ifthens: [IfThenRecord] = []
    public var activity: [ActivityRow] = []
    public var commitmentWeeks: Set<String> = []  // week starts (Monday) that already have a commitment answer
    public var appreciationWeeks: Set<String> = []  // week starts with an appreciation entry
    public var sent: [String: String] = [:]  // rit_sent: key -> day
    public var eveningDays: Set<String> = []  // days (ISO) on which the user answered an evening question (rit_evenings)
    public init() {}
}

public struct RitualsEngine: Sendable {
    public var snapshot: RitualsSnapshot
    public var tz: TimeZone
    /// The announcer's interruption budget, when wired: kind -> may I notify now.
    public var budgetOK: (@Sendable (String) -> Bool)?
    typealias G = RitualsData.Service

    public var safetyRegion: String = AdviceCrisis.unsetRegion

    public init(snapshot: RitualsSnapshot, tz: TimeZone, budgetOK: (@Sendable (String) -> Bool)? = nil) {
        self.snapshot = snapshot; self.tz = tz; self.budgetOK = budgetOK
    }

    struct Candidate {
        var prompt: RitualPrompt
        var marks: [String] = []
        var surfaced: [Int] = []
        var screenHit: TextGuard.Hit? = nil
    }

    func screened(_ c: Candidate) -> Candidate {
        guard let hit = TextGuard.screen([c.prompt.text]) else { return c }
        var out = c
        out.prompt.text = hit.kind == "crisis" ? TextGuard.cardText(region: safetyRegion) : RitualsData.Route.SCREENED_LINE
        out.screenHit = hit
        return out
    }

    public func screenHits(epoch: Double) -> [(id: String, hit: TextGuard.Hit)] {
        choose(epoch: epoch, respectQuiet: false, cap: false).compactMap { c in c.screenHit.map { (c.prompt.id, $0) } }
    }

    static func generic(_ kind: String) -> String { G.GENERIC.first(where: { $0.0 == kind })?.1 ?? "" }

    // MARK: quiet hours

    func inQuiet(hour: Int, minute: Int) -> Bool {
        var start = "22:00", end = "07:00"
        if let raw = snapshot.briefingRaw, let j = try? JSON.parse(raw), j.isObject {
            if let s = j["quiet_start"] { start = s.pyStr }
            if let e = j["quiet_end"] { end = e.pyStr }
        }
        var a = 22 * 60, b = 7 * 60
        if let x = Quiet.minutes(start), let y = Quiet.minutes(end) { a = x; b = y }  // unreadable window: the defaults
        let m = hour * 60 + minute
        return a <= b ? (a <= m && m < b) : (m >= a || m < b)
    }

    // MARK: candidates

    func redact(_ s: RitualSettings, _ category: String, _ full: String, _ generic: String) -> String {
        Ritual.privateCategories.contains(category) && !s.speakPrivate ? generic : full
    }

    func standing(_ s: RitualSettings, _ today: CivilDate, safeOnly: Bool, hour: Int, minute: Int) -> [Candidate] {
        var out: [Candidate] = []
        let day = today.iso
        if let ekey = Evening.duePromptKey(day: today, hour: hour, minute: minute, enabled: s.eveningEnabled, answeredToday: snapshot.eveningDays.contains(day), hhmm: s.eveningTime),
           snapshot.sent[ekey] == nil {
            out.append(Candidate(prompt: RitualPrompt(kind: "evening", text: RitualsData.Service.EVENING_PROMPT, priority: 2, category: "general", id: ekey), marks: [ekey]))
        }
        if s.weeklyReviewEnabled && today.weekday >= s.reviewWeekday && !snapshot.commitmentWeeks.contains(today.weekStart) {
            let key = "weekly_review:\(day)"
            if snapshot.sent[key] == nil {
                out.append(Candidate(prompt: RitualPrompt(kind: "weekly_review", text: "Your weekly review is ready: a short summary and three questions.",
                                                          priority: 2, category: "general", id: key), marks: [key]))
            }
        }
        out += decisionPrompts(s, today, cats: safeOnly ? RitualsData.Week.SAFE : nil)
        return out
    }

    func decisionPrompts(_ s: RitualSettings, _ today: CivilDate, cats: [String]?) -> [Candidate] {
        var out: [Candidate] = []
        let iso = today.iso
        struct Row { var id: Int, decision: String, checkBack: String, category: String }
        let tables: [(kind: String, prefix: String, rows: [Row])] = [
            ("decision.review", "decision", snapshot.decisions.filter { $0.outcome == nil }.map { Row(id: $0.id, decision: $0.decision, checkBack: $0.checkBack, category: $0.category) }),
            ("premortem.checkback", "premortem", snapshot.premortems.filter { p in
                p.status == "open" && !snapshot.decisions.contains(where: { $0.premortemId == p.id })
            }.map { Row(id: $0.id, decision: $0.decision, checkBack: $0.checkBack, category: $0.category) }),
        ]
        for t in tables {
            var rows = t.rows.filter { $0.checkBack <= iso }
            if let cats { rows = rows.filter { cats.contains($0.category) } }
            rows.sort { $0.checkBack != $1.checkBack ? $0.checkBack < $1.checkBack : $0.id < $1.id }
            for r in rows {
                let pid = "\(t.prefix):\(r.id)"
                let first = "\(pid):first", late = "\(pid):late"
                let key: String
                if let firstDay = snapshot.sent[first] {
                    guard snapshot.sent[late] == nil, let fd = CivilDate.fromISO(firstDay), today - fd >= 7 else { continue }
                    key = late
                } else {
                    key = first
                }
                let verb = t.kind == "decision.review" ? "Check back on" : "Pre-mortem check-back for"
                let text = redact(s, r.category, "\(verb): \(r.decision)", Self.generic(t.kind))
                out.append(Candidate(prompt: RitualPrompt(kind: t.kind, text: text, priority: 3, category: r.category, id: pid), marks: [key]))
            }
        }
        return out
    }

    func relationshipPrompts(_ s: RitualSettings, _ today: CivilDate) -> [Candidate] {
        var out: [Candidate] = []
        let ifs = Relationships.dueIfThens(snapshot.ifthens, today: today)
        let dates = Relationships.dueDates(snapshot.dates, today: today, lead: s.dateLeadDays, sent: { snapshot.sent[$0] != nil })
        if !ifs.isEmpty || !dates.isEmpty {
            var lines: [String] = []
            for d in dates {
                let what = d.label.isEmpty ? d.kind : d.label
                let when = d.days == 0 ? "today" : "in \(d.days) day\(d.days == 1 ? "" : "s")"
                lines.append("\(d.name)'s \(what) is \(when)")
            }
            lines += ifs.map { "\($0.action) (when \($0.cue))" }
            let n = lines.count
            let full = "For the people you care about: " + lines.joined(separator: "; ") + "."
            let generic = PText.fill(Self.generic("relationship.digest"), ["n": String(n), "s": n == 1 ? "" : "s"])
            let text = redact(s, "relationship", Py.prefix(full, 400), generic)
            out.append(Candidate(prompt: RitualPrompt(kind: "relationship.digest", text: text, priority: 2, category: "relationship", id: "rel:digest:\(today.iso)"),
                                 marks: dates.map { $0.key }, surfaced: ifs.map { $0.id }))
        }
        if s.appreciationEnabled && today.weekday >= s.appreciationWeekday && !snapshot.appreciationWeeks.contains(today.weekStart) {
            let key = "appreciation:\(today.iso)"
            if snapshot.sent[key] == nil {
                out.append(Candidate(prompt: RitualPrompt(kind: "relationship.appreciation", text: "A moment to write one thing you appreciated this week. Only you write it.",
                                                          priority: 1, category: "relationship", id: key), marks: [key]))
            }
        }
        return out
    }

    func recoveryPrompt(_ s: RitualSettings, _ today: CivilDate) -> [Candidate] {
        let st = Recovery.state(settings: s, activity: snapshot.activity, today: today)
        guard st.due, let after = s.recoveryAfterHour else { return [] }
        let key = "recovery:\(st.streakStart ?? "None")"
        if snapshot.sent[key] != nil { return [] }
        return [Candidate(prompt: RitualPrompt(kind: "recovery.gap", text: Recovery.text(streak: st.streak, afterHour: after), priority: 1, category: "health", id: key), marks: [key])]
    }

    static func ordered(_ c: [Candidate]) -> [Candidate] {
        c.sorted { a, b in
            if a.prompt.priority != b.prompt.priority { return a.prompt.priority > b.prompt.priority }
            if a.prompt.kind != b.prompt.kind { return Py.less(a.prompt.kind, b.prompt.kind) }
            return Py.less(a.prompt.id, b.prompt.id)
        }
    }

    mutating func mark(_ key: String, _ today: CivilDate) { if snapshot.sent[key] == nil { snapshot.sent[key] = today.iso } }

    // MARK: the public calls

    func candidates(_ s: RitualSettings, _ today: CivilDate, hour: Int, minute: Int) -> [Candidate] {
        Self.ordered(standing(s, today, safeOnly: false, hour: hour, minute: minute) + relationshipPrompts(s, today) + recoveryPrompt(s, today))
            .map(screened)
    }

    /// `_choose`: quiet hours, then (when `cap`) the daily cap and the budget hook. Marks nothing.
    func choose(epoch: Double, respectQuiet: Bool, cap: Bool) -> [Candidate] {
        let l = CivilDate.local(epoch, tz)
        if respectQuiet && inQuiet(hour: l.hour, minute: l.minute) { return [] }
        let s = RitualSettings.load(raw: snapshot.settingsRaw)
        let cands = candidates(s, l.date, hour: l.hour, minute: l.minute)
        if !cap { return cands }
        let used = snapshot.sent.filter { $0.key.lowercased().hasPrefix("out:") && $0.value == l.date.iso }.count
        let room = max(s.dailyPromptCap - used, 0)
        var chosen: [Candidate] = []
        for c in cands {
            if chosen.count >= room { break }
            if let ok = budgetOK, !ok(c.prompt.kind) { continue }
            chosen.append(c)
        }
        return chosen
    }

    public func selectToday(epoch: Double) -> [RitualPrompt] { choose(epoch: epoch, respectQuiet: true, cap: true).map { $0.prompt } }

    /// Marks the prompts with these ids as shown. Idempotent; returns how many were marked.
    @discardableResult
    public mutating func commitDelivered(ids: [String], epoch: Double) -> Int {
        if ids.isEmpty { return 0 }
        let l = CivilDate.local(epoch, tz)
        let s = RitualSettings.load(raw: snapshot.settingsRaw)
        var n = 0
        for c in candidates(s, l.date, hour: l.hour, minute: l.minute) where ids.contains(c.prompt.id) {
            for i in c.surfaced { if let k = snapshot.ifthens.firstIndex(where: { $0.id == i }) { snapshot.ifthens[k].lastSurfaced = l.date.iso } }
            for k in c.marks { mark(k, l.date) }
            mark("out:\(l.date.iso):\(c.prompt.id)", l.date)
            n += 1
        }
        return n
    }

    /// What is due. `mark: true`: quiet hours, the daily cap and the budget hook apply, and what is returned is recorded so nothing
    /// repeats (for a caller that delivers right away; the digest uses `selectToday` + `commitDelivered`). `mark: false` (the user's
    /// own screen): a plain listing with no side effects.
    public mutating func dueToday(epoch: Double, respectQuiet: Bool = true, mark doMark: Bool = true) -> [RitualPrompt] {
        let chosen = choose(epoch: epoch, respectQuiet: respectQuiet, cap: doMark).map { $0.prompt }
        if doMark { commitDelivered(ids: chosen.map { $0.id }, epoch: epoch) }
        return chosen
    }

    /// The only due-list a model tool may show: general and startup items. Never reads relationship or activity data; no side effects.
    public func dueModelVisible(epoch: Double) -> [RitualPrompt] {
        let l = CivilDate.local(epoch, tz)
        let s = RitualSettings.load(raw: snapshot.settingsRaw)
        return Self.ordered(standing(s, l.date, safeOnly: true, hour: l.hour, minute: l.minute)).map { $0.prompt }
            .filter { TextGuard.screen([$0.text]) == nil }
    }
}

/// `is_generic_text`: the fixed, name-free wordings that are safe to deliver even when private speech is off.
public enum RitualWording {
    public static func isGenericText(_ text: String) -> Bool {
        let g = RitualsData.Service.GENERIC
        let fixed = [g.first(where: { $0.0 == "decision.review" })?.1, g.first(where: { $0.0 == "premortem.checkback" })?.1,
                     RitualsData.Service.APPRECIATION_TEXT, RitualsData.Service.EVENING_PROMPT]
        return fixed.contains(text) || RxCache.get(RitualsData.Service.GENERIC_RE).match(text) != nil
    }
}
