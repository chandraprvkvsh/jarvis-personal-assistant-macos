import Foundation
import JarvisCore
import KitAdvice
import KitVoice

/// The plan in words, built by code. Every number is a value the planner carries.
struct DaySpeech {
    typealias T = AdviceTuning
    struct Line: Equatable {
        var text: String
        var category: String
        /// Rests on a title or a count the model must never see, now or in a later turn.
        var isPrivate = false
    }
    let words: DayWords
    let now: Date

    // MARK: stored words

    static let privateReminder = "A private reminder"

    /// At most six words of a stored title, on one line, without the wake name. A title with dose or diagnosis wording becomes a generic one.
    static func title(_ s: String) -> String {
        if HealthGate.localOutputHit(s) != nil { return privateReminder }
        let cut = PlainText.line(s).split(separator: " ").prefix(T.titleWords).joined(separator: " ")
        let t = SpokenTextPolicy.scrub(cut).trimmingCharacters(in: CharacterSet(charactersIn: " .,;:!?-"))
        return t.isEmpty || HealthGate.localOutputHit(t) != nil ? privateReminder : t
    }
    static func capital(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
    func title(_ x: Insight) -> String { Self.title(x.title) }
    func org(_ x: Insight) -> String { x.org.map(Self.title) ?? title(x) }

    /// What there is to do on a day on which nothing is due.
    func ahead(_ x: Insight) -> Line {
        let t = Self.capital(title(x)), text = x.due.map { "Next is \(t), \(words.due($0, now: now)). You could do it early." } ?? "\(t) has no date, so today is a good day for it."
        return Line(text: text, category: x.category, isPrivate: x.privateTitle || Sensitivity.isPrivate(x.category))
    }
    static let pickOne = "Pick the one thing that would make today count, and say \"remind me to\" and what it is."

    // MARK: parts

    /// "2 days late", "overdue since 8 AM"
    func late(_ x: Insight) -> String {
        guard let due = x.due else { return "" }
        if let n = x.daysLate, n > 0 { return DayWords.plural(n, "day") + " late" }
        return "overdue since \(words.isToday(due, now: now) ? "" : "yesterday, ")\(words.time(due))"
    }
    /// "2 days late", "at 5 PM", "due by 5 PM"
    func when(_ x: Insight) -> String {
        guard let due = x.due else { return "" }
        if due < now { return late(x) }
        return x.hardTime ? "at \(words.time(due))" : "due by \(words.time(due))"
    }
    static func inDays(_ n: Int) -> String { n == 0 ? "today" : n == 1 ? "tomorrow" : "in \(n) days" }

    /// One sentence per item: what to do, then its strongest reason. `place` is 0, 1 or 2; nil says it without an order.
    func sentence(_ x: Insight, place: Int?) -> Line {
        let t = title(x)
        func task(_ reason: String) -> String {
            switch place {
            case 0: return "\(Self.capital(t)) first: it is \(reason)."
            case 1: return "Then \(t), \(reason)."
            case 2: return "If there is time, \(t), \(reason)."
            default: return "\(Self.capital(t)), \(reason)."
            }
        }
        let text: String
        switch x.kind {
        case .dealBlocker: text = task(when(x) + " and \(org(x)) is at \(x.stage ?? "") stage")
        case .overdue, .timedToday: text = task(when(x))
        case .clash: text = "\(Self.capital(t)) at \(words.time(x.due ?? now)) \(x.eventEnd != nil ? "falls inside" : "collides with") \(Self.title(x.eventTitle ?? ""))."
        case .slipping: text = "\(Self.capital(t)) has moved \(DayWords.plural(x.slips, "time")); decide on it today."
        case .ignored: text = "\(Self.capital(t)) has been ignored \(DayWords.plural(x.ignored, "time")); the time may be wrong."
        case .appDeadline: text = "\(Self.capital(t)) closes \(Self.inDays(x.daysLeft ?? 0)) and is still at \(x.status ?? "")." + (x.noNextStep ? " It has no next step." : "")
        case .stalledDeal: text = "\(Self.capital(org(x))) has sat at \(x.stage ?? "") stage for \(DayWords.plural(x.days ?? 0, "day")) with no next step."
        case .decisionReview: text = "A decision from \(DayWords.plural(x.days ?? 0, "day")) ago is waiting for its outcome."
        case .spendSpike: text = "Spending this week is above your usual week; the figures are on screen."
        case .healthPending: text = Self.healthLine(x.counts)
        case .backlog: text = "\(Self.capital(t)) has waited longest."
        }
        return Line(text: text, category: x.category, isPrivate: x.privateTitle || Sensitivity.isPrivate(x.category))
    }

    /// Counts only, in fixed words. Never interpreted.
    static func healthLine(_ c: [String: Int]) -> String {
        var parts: [String] = []
        if let n = c["due"] { parts.append(DayWords.plural(n, "reminder") + " due") }
        if let n = c["waiting"] { parts.append(DayWords.plural(n, "item") + " waiting for your OK") }
        return "Vitalis has " + parts.joined(separator: " and ") + "."
    }

    func frame(_ o: Overload) -> Line {
        Line(text: o.overCapacity ? "\(o.load) things are due today and you usually finish \(o.capacity). Two matter most."
                                  : "\(o.load) things are due today and your calendar leaves little room. Two matter most.", category: "general")
    }

    /// All the facts behind an item, for "why?".
    func reasons(_ x: Insight) -> [String] {
        var r: [String] = []
        switch x.kind {
        case .appDeadline:
            r.append("it closes \(Self.inDays(x.daysLeft ?? 0))"); r.append("it is still at \(x.status ?? "")")
            if x.noNextStep { r.append("it has no next step") }
            r.append("that date is not yours to move")
        case .stalledDeal: r = ["it has been at \(x.stage ?? "") stage for \(DayWords.plural(x.days ?? 0, "day"))", "there was no contact in the last week", "nothing is planned"]
        case .decisionReview: r = ["you made it \(DayWords.plural(x.days ?? 0, "day")) ago", "its outcome is not recorded"]
        case .spendSpike: r = ["the last seven days are at least twice your usual week"]
        case .healthPending: r = ["those counts come from Vitalis, and I know nothing more than the counts"]
        case .backlog: r = ["it has no date", "it is the oldest of \(x.counts["backlog"] ?? 0) without one"]
        default:
            if x.due != nil { r.append("it is " + when(x)) }
            if x.slips > 0 { r.append("it has moved \(DayWords.plural(x.slips, "time"))") }
            if x.ignored > 0 { r.append("you have ignored it \(DayWords.plural(x.ignored, "time"))") }
            if x.signals.contains(.dealBlocker) { r.append("\(org(x)) is at \(x.stage ?? "") stage") }
            if x.signals.contains(.clash) { r.append("it \(x.eventEnd != nil ? "falls inside" : "collides with") \(Self.title(x.eventTitle ?? ""))") }
        }
        return r
    }
    static func list(_ parts: [String], _ joiner: String = "and") -> String {
        parts.count < 2 ? parts.first ?? "" : parts.dropLast().joined(separator: ", ") + " \(joiner) " + parts.last!
    }

    // MARK: the question

    static let offerToStop = "Change its time, or stop it?"
    /// At most one, and only when a yes or a word leads to something that exists.
    func question(_ plan: DayPlan) -> String? {
        if let o = plan.overload { return o.movable.isEmpty ? nil : "Shall I name the ones I would move to tomorrow?" }
        guard let x = plan.top.first else { return plan.backlog == nil ? nil : "Want to pick one thing from the backlog?" }
        if x.kind == .dealBlocker { return "Already sent it? Say done." }
        if x.isTask, x.slips >= T.slipping { return "Do it today, make it smaller, or drop it?" }
        if x.isTask, x.signals.contains(.ignored) { return Self.offerToStop }
        switch x.kind {
        case .stalledDeal: return "Shall I set a follow-up for tomorrow morning?"
        case .appDeadline where x.noNextStep: return "What is the first step? I will remind you."
        case .clash:
            if let end = x.eventEnd { return "Move the reminder to after \(Self.title(x.eventTitle ?? "")), at \(words.time(end))?" }
            return nil
        case .decisionReview: return "How did it turn out?"
        default: return nil
        }
    }

    // MARK: sources

    static let sourceWord = ["momentum": "reminders", "crm_hub": "pipeline", "notes": "journal", "calendar": "calendar", "memory": "memories", "vault": "notes folder", "vitalis": "health counts", "focus_guard": "task history"]
    static let engineSources = ["momentum", "crm_hub", "notes", "calendar"]

    /// What was left out because its title is an order to the assistant. Its words are not repeated.
    static func ordersLine(_ plan: DayPlan) -> [Line] {
        guard plan.orders > 0 else { return [] }
        return [Line(text: plan.orders == 1 ? "One reminder is worded as an order to me, so I left it out." : "\(plan.orders) reminders are worded as orders to me, so I left them out.", category: "general")]
    }

    static func downLine(_ id: String) -> String { AnswerChecks.downLine[id] ?? "Your \(sourceWord[id] ?? id) could not be read; this leaves it out." }

    /// "I used your reminders and pipeline. Health stayed private."
    static func usedLine(_ sources: [String], healthHeld: Bool) -> String {
        let used = engineOrder(sources).compactMap { sourceWord[$0] }
        return (used.isEmpty ? "" : "I used your \(list(used)).") + (healthHeld ? "\(used.isEmpty ? "" : " ")Health stayed private." : "")
    }
    static func engineOrder(_ ids: [String]) -> [String] { ["momentum", "crm_hub", "notes", "calendar", "memory", "vault"].filter(ids.contains) }

    static func wordCount(_ lines: [String]) -> Int { lines.reduce(0) { $0 + $1.split(whereSeparator: \.isWhitespace).count } }
}

/// Nothing advice says may contain the wake name.
enum SpokenTextScrub { static func scrub(_ s: String) -> String { SpokenTextPolicy.scrub(s) } }
