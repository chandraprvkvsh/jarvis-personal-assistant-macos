import Foundation
import JarvisBrain
import JarvisCore
import JarvisScheduler
import JarvisServices
import JarvisSuite

/// What all of the user's apps hold for one question: the work in Momentum, the reminders here, and from Vitalis the visits and medicines ahead.
/// Reads only. The model gets what it may read and words the short answer; what comes from the health log it never gets: code says that itself.
struct Overview: Sendable {
    /// Lines the model may read, and all of them by section for the screen.
    var data: [String] = [], screen: [String] = []
    /// From Vitalis, worded by code.
    var health: [String] = []
    /// Said when no model words the answer.
    var plain: [String] = []
    /// What has a day, for the check of what the model says about it.
    var dated: [(title: String, day: Int)] = []
    /// All of it in its order, the most pressing first.
    var items: [DayFocus.Item] = []
    var withheld = 0, hasWork = false, workIsAway = false
    var healthLine: String? { health.isEmpty ? nil : "In Vitalis: " + WorkWords.some(health) + "." }
    /// The one thing to do needs no list of visits behind it; a day, a week or "am I free" does.
    static let wantsHealth = Rx(#"\b(?:to-?day|day|tomorrow|tonight|morning|afternoon|evening|week\w*|\w+day|free|busy|brief\w*|overview|picture|review|summary|schedule)\b"#), asksFree = Rx(#"\b(?:free|busy|available|(?:have|got|any) time)\b"#)
    /// The days a sentence is about, counted from today. A week when it names none.
    static func days(in words: String, resolver: TimeResolver, now: Date) -> ClosedRange<Int> {
        let cal = resolver.calendar, today = cal.startOfDay(for: now)
        func offset(_ d: Date) -> Int { cal.dateComponents([.day], from: today, to: cal.startOfDay(for: d)).day ?? 0 }
        if words.range(of: "week", options: .caseInsensitive) == nil {
            if let s = resolver.span(of: resolver.extract(from: words).whenText ?? words, now: now) { let a = max(0, offset(s.start)); return a...max(a, offset(s.end.addingTimeInterval(-1))) }
            if Rx(#"\b(?:today|day|tonight|morning|afternoon|evening|brief\w*)\b"#).matches(words) { return 0...0 }
        }
        return 0...6
    }
}

extension ServicesRouter {
    /// The door of every look into another app. The same conditions as for a question that names one.
    private func mayLook() async -> Bool {
        guard !SplitTurn.isRest, switches().siblingsEnabled else { return false }
        let state = await door.state()
        return !state.killSwitch && (TurnChannel.current == .typed || state.locked != true)
    }

    /// `days` from today, for visits. nil: nothing may be asked, or nobody has anything.
    func overview(onlyWork: Bool, days: ClosedRange<Int>, open: [TaskItem], asked: String = "") async -> Overview? {
        guard await mayLook() else { return nil }
        var o = Overview()
        let now = runtime.clock.now(), zone = runtime.options.timeZone
        func add(_ name: String, _ all: [String], most: Int = 30) {
            guard !all.isEmpty else { return }
            o.screen.append("\(name):\n" + all.prefix(most).map { "- \($0)" }.joined(separator: "\n"))
            // A title worded as an order to the assistant is shown and not read by the model.
            let may = all.filter { runtime.mayRead?($0) ?? false && !MemoryPolicy.readsAsOrder($0) }
            o.withheld += all.count - may.count
            if !may.isEmpty { o.data.append("\(name): " + may.prefix(most).map { BrainPrompt.clean($0, limit: 160) }.joined(separator: "; ")) }
        }
        let done = onlyWork ? [] : await runtime.daySummary().doneToday
        let first = calendar(zone).startOfDay(for: now)
        if !onlyWork { o.dated = open.compactMap { t in t.due.flatMap { d in calendar(zone).dateComponents([.day], from: first, to: calendar(zone).startOfDay(for: d)).day.map { (t.title, $0) } } } }
        /// The reminders come right behind the tasks: what is first is what matters most, also where only a part is read.
        func own() {
            guard !onlyWork else { return }
            add("Reminders, \(open.count) open", open.map { t in t.title + (t.due.map { ($0 < now ? ", overdue since " : ", ") + Voice.describe($0, now: now, timeZone: zone) } ?? "") }, most: 25)
            add("Reminders done today", done.map(\.title), most: 8)
        }
        if allowed, let services {
            async let kept = Self.within(2, { try await services.recordsMomentum() })
            if let m = await Self.within(2, { try await services.dayMomentum() }) {
                let words = WorkWords(m: m, now: now, zone: zone), r = await kept
                o.hasWork = !m.allOpen.isEmpty || !m.isEmpty || m.doneCount > 0
                o.dated += m.allOpen.compactMap { t in words.days(t.due).map { (t.title, $0) } }
                add("Work tasks in Momentum, \(m.openCount) open", m.allOpen.map(words.line))
                own()
                add("Work finished in the last seven days", (m.done ?? []).map { $0.title + ($0.today ? ", today" : "") }, most: 12)
                if let r, !r.goals.isEmpty {
                    add("Goals", r.goals.map { g in g.title + (words.when(g.target).isEmpty ? "" : ", " + words.when(g.target)) + (g.done + g.open == 0 ? "" : ", \(g.done) tasks done and \(g.open) open") + (g.next.isEmpty ? "" : ", next is \(g.next)") }, most: 8)
                } else { add("Goals", m.goals, most: 8) }
                add("Projects", (r?.projects ?? []).map { "\($0.title), \($0.done) done and \($0.open) open" }, most: 8)
                add("Habits this week", (r?.habits ?? []).map { "\($0.title), \($0.done) of \($0.planned)" }, most: 8)
                add("Put off this week", r?.slipped ?? [], most: 8)
                add("What Momentum noticed", m.notices, most: 3)
                let own = await runtime.daySummary(), left = words.pending(own), goals = r.map { DayData(words: words, own: own, records: $0).goals } ?? m.goals
                o.items = ranked(words, onlyWork ? nil : own)
                // Only what was asked about, when the words say what that is.
                o.plain = part(asked, o.items, goals: goals, words: words, days: days, onlyWork: onlyWork) ?? (onlyWork ? Array(left.prefix(1)) : days.count > 1 ? words.week(own).filter(WorkWords.isPlainFact) : left)
            } else { own(); o.workIsAway = true; _ = onDown(.momentum) }
        } else { own() }
        if !onlyWork {
            let cal = calendar(zone), start = cal.startOfDay(for: now)
            func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: start) ?? start }
            o.health = fromVitalis(day(days.lowerBound), day(days.upperBound + 1))
            if !o.health.isEmpty { o.screen.append("From Vitalis:\n" + o.health.map { "- \($0)" }.joined(separator: "\n")) }
        }
        guard o.hasWork || !o.health.isEmpty else { return o.workIsAway ? o : nil }
        // "Why that one" is about this answer now, not about what Momentum put first before.
        forgetPlan()
        return o
    }
    private func calendar(_ zone: TimeZone) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return c }

    /// Visits between two times, and today's medicines that are still ahead. Names and times, no dose. Empty when Vitalis does not let Jarvis look.
    func fromVitalis(_ from: Date, _ to: Date) -> [String] {
        guard case .records(let r) = VitalisLog(path: VitalisLog.path(on: runtime)).read() else { return [] }
        let now = runtime.clock.now(), zone = runtime.options.timeZone, cal = calendar(zone)
        var all = r.visits.filter { $0.at >= max(now, from) && $0.at < to }.map { v in (v.at, "\(v.title), \(Voice.describe(v.at, now: now, timeZone: zone))") }
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"], today = names[cal.component(.weekday, from: now) - 1]
        for m in r.medicines {
            let s = m.schedule.lowercased(), on = names.filter(s.contains)
            guard on.isEmpty || on.contains(today) else { continue }
            for t in m.times {
                let p = t.split(separator: ":").compactMap { Int($0) }
                guard p.count == 2, let at = cal.date(bySettingHour: p[0], minute: p[1], second: 0, of: now), at > now, at >= from, at < to else { continue }
                all.append((at, "\(m.name), \(Voice.describe(at, now: now, timeZone: zone))"))
            }
        }
        return all.sorted { $0.0 < $1.0 }.map(\.1)
    }

    /// Visits alone, with their times.
    func visitTimes(_ from: Date, _ to: Date) -> [(Date, String)] {
        guard case .records(let r) = VitalisLog(path: VitalisLog.path(on: runtime)).read() else { return [] }
        return r.visits.filter { $0.at >= from && $0.at < to }.map { ($0.at, $0.title) }.sorted { $0.0 < $1.0 }
    }

    /// What the other apps have for the days of a list that was asked for: "In Momentum: ...", "In Vitalis: ...". `work`: days from today.
    func beside(work: ClosedRange<Int>?, visits: (Date, Date)?) async -> [String] {
        guard await mayLook() else { return [] }
        var out: [String] = []
        if let work, allowed, let services, let m = await Self.within(2, { try await services.dayMomentum() }) {
            let words = WorkWords(m: m, now: runtime.clock.now(), zone: runtime.options.timeZone)
            let there = work == Self.anyDay ? m.allOpen : m.allOpen.filter { words.days($0.due).map(work.contains) ?? false }
            if !there.isEmpty { out.append("In Momentum: \(WorkWords.some(there.map(words.line))).") }
        }
        if let visits, case let l = fromVitalis(visits.0, visits.1), !l.isEmpty {
            // A spoken turn hears of health only while it may be read out, and "nothing" would be wrong all the same.
            out.append(TurnChannel.current == .typed || switches().speaksHealth ? "In Vitalis: \(WorkWords.some(l))." : Self.vitalisHas)
        }
        return out
    }
    static let vitalisHas = "Vitalis has something then too. I do not read it out."
    static let anyDay = -36500...36500

    /// Work tasks, goals and projects with a word of `q`, for the model that looks something up.
    func work(about q: String) async -> [String] {
        guard allowed, await mayLook(), let services, let m = await Self.within(2, { try await services.dayMomentum() }) else { return [] }
        let words = WorkWords(m: m, now: runtime.clock.now(), zone: runtime.options.timeZone)
        let all = m.allOpen.map { "Work task in Momentum: \(words.line($0))" } + (m.done ?? []).map { "Finished work task in Momentum: \($0.title)" } + m.goals.map { "Goal in Momentum: \($0)" }
        let want = OwnerWords.stems(q).subtracting(OwnerWords.stems("work task tasks momentum goal goals finished open"))
        return Array(all.filter { !MemoryPolicy.readsAsOrder($0) && !OwnerWords.stems($0).isDisjoint(with: want) }.prefix(8))
    }

    /// "Between work and home what needs my attention" has a word about home in it; the question alone has none.
    /// "I'm feeling overwhelmed, look at everything and tell me the one thing to do": the request in it is about the user's data, and only that part
    /// goes to the model. The words before it stay here.
    static func wholeLook(_ raw: String) -> String? {
        guard let r = lookAtAll.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)).flatMap({ Range($0.range, in: raw) }) else { return nil }
        return String(raw[r.lowerBound...])
    }
    private static let lookAtAll = try! NSRegularExpression(pattern: #"\b(?:look (?:at|through|over)|go (?:through|over)|check) (?:everything|all (?:of (?:it|my \w+)|my \w+|that i have)|my (?:whole|entire) \w+)\b|\bwhat (?:most |really )?needs (?:my|our) attention\b"#, options: [.caseInsensitive])
    static let partOfDay = try! NSRegularExpression(pattern: #"\b(?:morning|afternoon|evening|tonight)\b"#, options: [.caseInsensitive])
}
