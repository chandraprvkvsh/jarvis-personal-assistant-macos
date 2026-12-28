import Foundation
import JarvisCore
import KitAdvice

/// A conclusion plus the facts that prove it. Ids, numbers and stored names only; nothing in it is estimated.
public struct Insight: Equatable, Sendable, Identifiable {
    /// In order of precedence: a task with several signals takes the first that applies as its kind.
    public enum Kind: String, CaseIterable, Sendable {
        case dealBlocker = "DEAL_BLOCKER", clash = "CLASH", overdue = "OVERDUE", timedToday = "TIMED_TODAY", slipping = "SLIPPING", ignored = "IGNORED"
        case appDeadline = "APP_DEADLINE", stalledDeal = "STALLED_DEAL", decisionReview = "DECISION_REVIEW", spendSpike = "SPEND_SPIKE"
        case healthPending = "HEALTH_PENDING", backlog = "BACKLOG"
    }
    /// The fact id of the row it is about ("task:...", "deal:...").
    public var id: String
    public var kind: Kind
    public var signals: [Kind]
    public var score: Int
    /// The most restricted category among its parts. The words of a private title are marked by `privateTitle` instead: the app already
    /// speaks its own reminders, only the model must not see them.
    public var category: String
    /// The component it belongs to when places are shared out.
    public var component: String
    public var components: Set<String>
    public var entities: Set<String>
    public var due: Date?
    public var title: String
    public var privateTitle = false

    // Proof. Each is a value from a `Fact`, or nil.
    var hardTime = false                    // an `at` task: the time itself is the point
    var daysLate: Int?
    var slips = 0
    var ignored = 0
    var stage: String?
    var org: String?
    var contactID: String?
    var contactName: String?
    var status: String?
    var daysLeft: Int?
    var noNextStep = false
    var days: Int?                          // days in a stage, or since a decision
    var eventTitle: String?                 // the event, or the other reminder, it collides with
    var eventEnd: Date?                     // nil when it collides with a reminder
    var counts: [String: Int] = [:]
    var amounts: [String: Double] = [:]

    var isTask: Bool { id.hasPrefix("task:") }
}

public struct Overload: Equatable, Sendable {
    public var load: Int
    public var capacity: Int
    /// True when the count is above the usual day; false when only the calendar leaves too little room.
    public var overCapacity: Bool
    /// Tasks dated today that are not among the spoken ones, least important first, as many as go beyond a usual day. Tasks from earlier
    /// days are left out: one day later they would still be late.
    public var movable: [String]
}

public struct DayPlan: Equatable, Sendable {
    public var ranked: [Insight]
    /// What to say, in order.
    public var top: [Insight]
    public var overload: Overload?
    /// Only offered on a clear day.
    public var backlog: Insight?
    public var next: Insight?
    /// Reminders that are due and worded as an order to the assistant: never recommended, and said to be left out.
    public var orders = 0
}

/// Turns the component reports into ranked insights. Pure: the same reports and the same clock give the same plan, with or without a model.
/// It never reads memory text, and no fact text is ever interpreted.
public enum DayPlanner {
    typealias T = AdviceTuning

    public static func plan(_ reports: [ComponentReport], now: Date, timeZone: TimeZone, hidden: Set<String> = []) -> DayPlan {
        let words = DayWords(timeZone: timeZone)
        // A component that is down says nothing, whatever its report still holds.
        let live = Dictionary(reports.filter { $0.status == .ready || $0.status == .empty }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func facts(_ source: String, _ kind: FactKind) -> [Fact] { live[source]?.facts.filter { $0.kind == kind } ?? [] }

        let every = facts("momentum", .task), allTasks = every.filter { !MemoryPolicy.readsAsOrder($0.text) }
        let orders = every.filter { MemoryPolicy.readsAsOrder($0.text) && isDue($0, now: now, words: words) && !hidden.contains($0.id) }.count
        let tasks = allTasks.filter { ($0.numbers["snoozed_until"] ?? 0) <= now.timeIntervalSince1970 }
        let events = facts("calendar", .event)
        let deals = facts("crm_hub", .deal), followUps = facts("crm_hub", .followUp)

        var out = taskInsights(tasks, events: events, deals: deals, followUps: followUps, now: now, words: words)
        out += deadlineInsights(facts("crm_hub", .deadline), now: now, words: words)
        out += stalledDeals(deals, followUps: followUps, tasksReadable: live["momentum"] != nil)
        out += decisionReview(facts("notes", .decision))
        out += spendSpike(facts("notes", .spending))
        out += healthPending(facts("vitalis", .count))
        out = out.filter { !hidden.contains($0.id) }.sorted(by: before)

        var over = overload(tasks, scores: Dictionary(out.map { ($0.id, $0.score) }, uniquingKeysWith: max), events: live["calendar"].map { _ in events },
                            usualDay: facts("focus_guard", .count).first { $0.id == "count:usual_day" }?.numbers["n"], now: now, words: words)
        let top = select(out, limit: over == nil ? T.maxItems : T.maxItemsOverload), spoken = Set(top.map(\.id))
        if let o = over { over?.movable = Array(o.movable.filter { !spoken.contains($0) }.prefix(max(1, o.load - o.capacity))) }
        let free = tasks.filter { !hidden.contains($0.id) }, old = backlog(free)
        return DayPlan(ranked: out, top: top, overload: over, backlog: old, next: top.isEmpty && old == nil ? next(free, now: now) : nil, orders: orders)
    }

    /// Score, then due date (none last), then id: a total order, so the answer never flickers.
    static func before(_ a: Insight, _ b: Insight) -> Bool {
        if a.score != b.score { return a.score > b.score }
        let x = a.due ?? .distantFuture, y = b.due ?? .distantFuture
        return x != y ? x < y : a.id < b.id
    }

    /// Up to `limit` items: no two about the same thing, and no third from one component while another has something to say.
    static func select(_ ranked: [Insight], limit: Int) -> [Insight] {
        var taken: [Insight] = []
        while taken.count < limit {
            let free = ranked.filter { c in c.score >= T.speakable && !taken.contains { !$0.entities.isDisjoint(with: c.entities) } }
            guard let first = free.first else { break }
            func full(_ c: Insight) -> Bool { taken.filter { $0.component == c.component }.count >= T.maxPerComponent }
            taken.append(free.first { !full($0) } ?? first)
        }
        return taken
    }

    // MARK: score parts

    static func urgency(_ due: Date?, now: Date, words: DayWords) -> Int {
        guard let due else { return 0 }
        if due < now { return T.late + min(T.lateCap, T.latePerDay * words.wholeDaysLate(due, now: now)) }
        if due.timeIntervalSince(now) <= T.soonHours * 3600 { return T.soon }
        switch words.days(from: now, to: due) {
        case 0: return T.today
        case 1: return T.tomorrow
        case ...3: return T.threeDays
        case ...7: return T.week
        default: return 0
        }
    }
    static func pattern(slips: Int, ignored: Int) -> Int { min(T.patternCap, min(T.slipCap, T.perSlip * slips) + min(T.ignoredCap, T.perIgnored * ignored)) }
    static func spread(_ n: Int) -> Int { n >= 3 ? T.threeComponents : n == 2 ? T.twoComponents : 0 }

    // MARK: tasks

    static func isDue(_ t: Fact, now: Date, words: DayWords) -> Bool { t.date.map { $0 < now || words.isToday($0, now: now) } ?? false }

    /// One insight per task: signals about the same task become reasons of one item, never separate items.
    static func taskInsights(_ tasks: [Fact], events: [Fact], deals: [Fact], followUps: [Fact], now: Date, words: DayWords) -> [Insight] {
        let linkByTask = Dictionary(followUps.compactMap { f in f.labels["task"].map { ($0, f) } }, uniquingKeysWith: { a, _ in a })
        // The best open deal of each organisation.
        let dealByOrg = Dictionary(deals.compactMap { d in d.labels["org"].map { ($0, d) } }, uniquingKeysWith: { a, b in stageScore(b) > stageScore(a) ? b : a })
        let timed = tasks.filter { t in t.labels["deadline"] == "at" && t.date.map { $0 >= now && words.isToday($0, now: now) } ?? false }
            .sorted { ($0.date!, $0.id) < ($1.date!, $1.id) }

        return tasks.compactMap { t in
            let slips = Int(t.numbers["slips"] ?? 0), ignored = Int(t.numbers["ignored"] ?? 0)
            var x = Insight(id: t.id, kind: .overdue, signals: [], score: 0, category: "general", component: "momentum", components: ["momentum"], entities: [t.id],
                            due: t.date, title: t.text, privateTitle: Sensitivity.isPrivate(t.category), slips: slips, ignored: ignored)
            x.hardTime = t.labels["deadline"] == "at"
            var stakes = T.priority[Int(t.numbers["priority"] ?? 1)] ?? 0
            let u = urgency(t.date, now: now, words: words)

            if isDue(t, now: now, words: words), let link = linkByTask[t.id], let org = link.labels["org"], let deal = dealByOrg[org] {
                x.signals.append(.dealBlocker); x.components.insert("crm_hub"); x.entities.formUnion([org, deal.id]); x.category = "startup"
                x.stage = deal.labels["stage"]; x.org = deal.names["org"] ?? deal.text
                x.contactID = link.labels["contact"]; x.contactName = link.names["contact"]
                stakes = max(stakes, stageScore(deal))
            }
            if let due = t.date {
                if due < now { x.signals.append(.overdue); x.daysLate = words.wholeDaysLate(due, now: now) } else if words.isToday(due, now: now) { x.signals.append(.timedToday) }
            }
            let isTimed = timed.contains { $0.id == t.id }
            if isTimed, let due = t.date {
                if let e = events.first(where: { e in e.labels["all_day"] == nil && e.date.map { due >= $0 && due < $0.addingTimeInterval((e.numbers["minutes"] ?? 0) * 60) } ?? false }) {
                    x.signals.append(.clash); x.components.insert("calendar"); x.entities.insert(e.id)
                    // A private event lends its time and nothing else.
                    x.eventTitle = Sensitivity.isPrivate(e.category) ? "a private event" : e.text
                    x.eventEnd = e.date!.addingTimeInterval((e.numbers["minutes"] ?? 0) * 60)
                    if e.category == "startup" { x.category = "startup" }
                } else if let other = timed.last(where: { ($0.date!, $0.id) < (due, t.id) && due.timeIntervalSince($0.date!) <= T.clashMinutes * 60 }) {
                    x.signals.append(.clash); x.entities.insert(other.id); x.eventTitle = other.text
                    x.privateTitle = x.privateTitle || Sensitivity.isPrivate(other.category)
                }
            }
            if slips >= T.slipping { x.signals.append(.slipping) }
            if ignored >= T.ignored { x.signals.append(.ignored) }
            guard !x.signals.isEmpty else { return nil }
            x.signals.sort { rank($0) < rank($1) }
            x.kind = x.signals[0]

            let p = pattern(slips: slips, ignored: ignored)
            var score = u + stakes + spread(x.components.count) + p + (isTimed ? T.hardEdge : 0)
            if x.signals.contains(.clash) { score = max(score, T.clash) }
            if u == 0, slips >= T.slipping { score = max(score, T.slippingUndated + p) }
            x.score = min(T.maxScore, score)
            return x
        }
    }
    static func rank(_ k: Insight.Kind) -> Int { Insight.Kind.allCases.firstIndex(of: k)! }
    static func stageScore(_ d: Fact) -> Int { T.dealStage[d.labels["stage"] ?? ""] ?? 0 }

    // MARK: deals

    static func deadlineInsights(_ facts: [Fact], now: Date, words: DayWords) -> [Insight] {
        facts.compactMap { f in
            let status = f.labels["status"] ?? "", noStep = f.labels["next_step"] == "no", left = Int(f.numbers["days_left"] ?? -1)
            guard ["idea", "preparing"].contains(status), left >= 0, left <= (status == "idea" && noStep ? T.deadlineDaysNoStep : T.deadlineDays) else { return nil }
            // A deadline earlier today still counts as today: programmes are often stored with a date only.
            let u = left == 0 && (f.date ?? now) < now ? T.today : urgency(f.date, now: now, words: words)
            var x = Insight(id: f.id, kind: .appDeadline, signals: [.appDeadline], score: min(T.maxScore, u + (T.application[status] ?? 0) + T.hardEdge), category: "startup",
                            component: "crm_hub", components: ["crm_hub"], entities: [f.id], due: f.date, title: f.text)
            x.status = status; x.daysLeft = left; x.noNextStep = noStep
            return x
        }
    }

    /// Silent when the reminders cannot be read: a planned next step may exist there.
    static func stalledDeals(_ deals: [Fact], followUps: [Fact], tasksReadable: Bool) -> [Insight] {
        guard tasksReadable else { return [] }
        let planned = Set(followUps.compactMap { $0.labels["org"] })
        return deals.compactMap { d in
            let stage = d.labels["stage"] ?? "", days = Int(d.numbers["days_in_stage"] ?? 0)
            guard days > (stage == "proposal" ? T.stalledDaysProposal : T.stalledDays), (d.numbers["days_since_contact"] ?? .infinity) >= Double(T.quietDays) else { return nil }
            if let o = d.labels["org"], planned.contains(o) { return nil }
            var x = Insight(id: d.id, kind: .stalledDeal, signals: [.stalledDeal], score: T.stalled + stageScore(d), category: "startup", component: "crm_hub",
                            components: ["crm_hub", "momentum"], entities: Set([d.id] + [d.labels["org"]].compactMap { $0 }), due: nil, title: d.text)
            x.stage = stage; x.days = days; x.org = d.names["org"]
            return x
        }
    }

    static func decisionReview(_ facts: [Fact]) -> [Insight] {
        guard let d = facts.filter({ Int($0.numbers["age_days"] ?? 0) > T.decisionDays }).max(by: { ($0.numbers["age_days"]!, $1.id) < ($1.numbers["age_days"]!, $0.id) }) else { return [] }
        var x = Insight(id: d.id, kind: .decisionReview, signals: [.decisionReview], score: T.decision, category: "general", component: "notes", components: ["notes"], entities: [d.id],
                        due: nil, title: d.text, privateTitle: Sensitivity.isPrivate(d.category))
        x.days = Int(d.numbers["age_days"] ?? 0)
        return [x]
    }

    /// At most one: the currency furthest above its usual week.
    static func spendSpike(_ facts: [Fact]) -> [Insight] {
        func ratio(_ f: Fact) -> Double { (f.numbers["amount"] ?? 0) / max(f.numbers["baseline_week"] ?? 0, 0.01) }
        let hits = facts.filter { Int($0.numbers["baseline_entries"] ?? 0) >= T.spendBaselineEntries && ratio($0) >= T.spendFactor }
        guard let f = hits.max(by: { (ratio($0), $1.id) < (ratio($1), $0.id) }) else { return [] }
        var x = Insight(id: f.id, kind: .spendSpike, signals: [.spendSpike], score: T.spend, category: "finance", component: "notes", components: ["notes"], entities: [f.id], due: nil, title: f.text)
        x.amounts = ["week": f.numbers["amount"] ?? 0, "usual": f.numbers["baseline_week"] ?? 0]
        return [x]
    }

    static func healthPending(_ facts: [Fact]) -> [Insight] {
        let counts = Dictionary(facts.map { (String($0.id.dropFirst(6)), Int($0.numbers["n"] ?? 0)) }, uniquingKeysWith: { a, _ in a })
            // What waits for an OK in Vitalis has no time and is due on no day. It is told when somebody asks for it, and in the briefing.
            .filter { $0.value > 0 && $0.key != "waiting" }
        guard !counts.isEmpty else { return [] }
        var x = Insight(id: "vitalis:counts", kind: .healthPending, signals: [.healthPending], score: T.health, category: "health", component: "vitalis", components: ["vitalis"],
                        entities: ["vitalis:counts"], due: nil, title: "")
        x.counts = counts
        return [x]
    }

    static func backlog(_ tasks: [Fact]) -> Insight? {
        let old = tasks.filter { $0.date == nil && Int($0.numbers["age_days"] ?? 0) > T.backlogDays }
        guard old.count >= T.backlogCount, let f = old.max(by: { ($0.numbers["age_days"]!, $1.id) < ($1.numbers["age_days"]!, $0.id) }) else { return nil }
        return Insight(id: f.id, kind: .backlog, signals: [.backlog], score: T.backlog, category: "general", component: "momentum", components: ["momentum"], entities: [f.id], due: nil,
                       title: f.text, privateTitle: Sensitivity.isPrivate(f.category), counts: ["backlog": old.count])
    }

    static func next(_ tasks: [Fact], now: Date) -> Insight? {
        func first(_ l: [Fact], _ by: (Fact) -> Double) -> Fact? { l.min { (by($0), $0.id) < (by($1), $1.id) } }
        guard let f = first(tasks.filter { $0.date.map { $0 > now } ?? false }, { $0.date!.timeIntervalSince1970 }) ?? first(tasks.filter { $0.date == nil }, { -($0.numbers["age_days"] ?? 0) }) else { return nil }
        return Insight(id: f.id, kind: .backlog, signals: [.backlog], score: T.backlog, category: "general", component: "momentum", components: ["momentum"], entities: [f.id], due: f.date,
                       title: f.text, privateTitle: Sensitivity.isPrivate(f.category), counts: ["backlog": 1])
    }

    // MARK: load

    /// `events` nil means no calendar is configured or it is down: then only the count speaks.
    static func overload(_ tasks: [Fact], scores: [String: Int], events: [Fact]?, usualDay: Double?, now: Date, words: DayWords) -> Overload? {
        let due = tasks.filter { isDue($0, now: now, words: words) }
        guard due.count >= T.overloadMinLoad else { return nil }
        let capacity = max(T.minCapacity, Int(usualDay ?? 0))
        let over = Double(due.count) > T.overloadFactor * Double(capacity)
        let tight = events.map { freeMinutes($0, now: now, words: words) / due.count < T.minutesPerItem } ?? false
        guard over || tight else { return nil }
        let ids = due.filter { words.isToday($0.date!, now: now) }.map(\.id).sorted { let x = scores[$0] ?? 0, y = scores[$1] ?? 0; return x != y ? x < y : $0 > $1 }
        return Overload(load: due.count, capacity: capacity, overCapacity: over, movable: ids)
    }

    /// Minutes from now to the end of the day that no calendar event covers. Overlapping events count once.
    static func freeMinutes(_ events: [Fact], now: Date, words: DayWords) -> Int {
        guard let end = words.calendar.date(bySettingHour: T.dayEndHour, minute: 0, second: 0, of: now), end > now else { return 0 }
        let busy = events.filter { $0.labels["all_day"] == nil }.compactMap { e -> (Date, Date)? in
            guard let s = e.date else { return nil }
            let a = max(s, now), b = min(s.addingTimeInterval((e.numbers["minutes"] ?? 0) * 60), end)
            return a < b ? (a, b) : nil
        }.sorted { $0.0 < $1.0 }
        var free = 0.0, at = now
        for (a, b) in busy { if a > at { free += a.timeIntervalSince(at) }; at = max(at, b) }
        return Int((free + max(0, end.timeIntervalSince(at))) / 60)
    }
}
