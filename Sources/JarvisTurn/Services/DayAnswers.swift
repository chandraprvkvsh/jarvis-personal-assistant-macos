import Foundation
import JarvisBrain
import JarvisCore
import JarvisScheduler
import JarvisServices
import JarvisSuite

enum DayAsk: Equatable {
    /// Days from today.
    case brief(Int), forgetting, habitsAndWork, week
    /// `what`: what the time is for. `day`: the words for the day.
    case time(what: String, day: String)
    case track(String)

    private static let lead = Rx(#"^(?:(?:hey|hi|hello|ok|okay|so|and|well|please|jarvis|good (?:morning|afternoon|evening)|can you|could you|would you)[, ]+)+"#)
    private static let tail = Rx(#"(?:[, ]+(?:please|jarvis|thanks|thank you|right now|now))+$"#)
    private static let briefRx = Rx(#"^(?:(?:please )?brief me(?: (?:on|about|for))?(?: (?:my|the))?(?: (day|today|tomorrow))?|what(?:'s| is) (?:my |the )?(day|today|tomorrow) look(?:ing)? like|(?:run|walk|take|talk) me through (?:my |the )?(day|today|tomorrow)|(?:give me )?(?:a |the )?(?:quick |short )?(?:rundown|run-?through) (?:of|on|for) (?:my |the )?(day|today|tomorrow)|what(?:'s| is) (?:on|planned) (?:for )?(today|tomorrow),? (?:(?:at|for) )?(?:both )?(?:work and (?:home|personal|private)|(?:home|personal|private) and work))(?: today)?$"#)
    private static let forgets = Rx(#"^(?:(?:is there |have i got |do i have )?(?:anything|something)(?: else)?(?: that)? (?:i am|i'm|i might be|i may be|i could be|i have|i've|am i)(?: been)? (?:forgetting|forgotten|overlooking|overlooked)|(?:am i|have i|did i|do i) (?:forget(?:ting)?|forgotten|overlook(?:ing|ed)?) (?:about )?(?:to do )?(?:anything|something)|what (?:am i|have i|did i) (?:forget(?:ting)?|forgotten|overlook(?:ing|ed)?)(?: to do)?|(?:is|has) (?:anything|something) (?:slipping|slipped) my mind)(?: (?:important|urgent|big|else|today|this week))*$"#)
    /// "Did I miss anything important", "what did I miss". One that names the thing ("the call") or a week has its own answer.
    private static let misses = Rx(#"^(?:(?:did|have|had) i (?:miss(?:ed)?|been missing)|am i missing) (?:out on )?(?:anything|something|much)$|^(?:is there |was there )?(?:anything|something) (?:that )?(?:i|i've|i have|i'm|i am|i might have|i may have) (?:miss(?:ed)?|missing)$|^what (?:did i miss|have i missed|am i missing|i missed)$|^(?:maine |mujhse )?kuch miss (?:toh? )?(?:nahi+n? )?(?:hua|ho gaya|kiya|kar diya)(?: (?:nahi+n?|kya|hai))*$"#)
    private static let missTail = Rx(#"(?:[, ]+(?:while i was (?:away|out|gone|busy|asleep|offline)|today|yesterday|so far|lately|recently|at all))+$"#), weighty = Rx(#"\b(anything|something|kuch)(?: (?:important|urgent|big|else|major|critical|serious|zaroori))+\b"#)
    static func isMissed(_ s: String) -> Bool { misses.matches(missTail.removing(from: weighty.removing(from: s, with: "$1"))) }
    private static let both = Rx(#"^how(?: are| is| were|'s) (?:my )?(?:habits?(?:,| and) (?:how(?: is|'s) )?(?:my )?work|work(?:,| and) (?:how are )?(?:my )?habits?)(?: (?:going|doing|coming along|looking))?(?: (?:this week|today|lately|so far))*$"#)
    private static let weekday = #"(?:mon|tues|wednes|thurs|fri|satur|sun)day"#
    private static let when = #"((?:on |this )?(?:today|tomorrow|tonight|"# + weekday + #")(?: (?:morning|afternoon|evening|night))?|this (?:morning|afternoon|evening))"#
    private static let timeRx = Rx(#"^(?:am i (?:free|busy)|(?:do|will|would) i (?:still )?have (?:any |some |enough )?time|have i got (?:any |some |enough )?time|is there (?:any |enough )?time|(?:can|could) i (?:squeeze|fit)(?: in)?)(?: (?:(?:for|to) )?(.+?))?(?: in)?,? "# + when + "$")
    private static let freeRx = Rx(#"^(?:am i (?:free|busy)|do i have (?:any )?time|is|am i free on) "# + when + #"(?: (?:free|open|clear))?(?: for (.+))?$"#)
    private static let weekRx = Rx(#"^(?:how does (?:the rest of )?(?:my|the|this) week look|what does (?:the rest of )?(?:my|the|this) week look like|how(?:'s| is) (?:the rest of )?(?:my|the|this) week looking|(?:give me )?(?:a |an )?(?:quick |short )?(?:overview|rundown|run-?through) of (?:the rest of )?(?:my|the|this) week|(?:run|walk|take) me through (?:the rest of )?(?:my|the|this) week)(?:,? (?:(?:for )?(?:both )?(?:work|home|personal|private)(?:,? (?:and|or) (?:work|home|personal|private|life))?))?$"#)
    private static let bound = Rx(#"\b(?:before|until|till|by|after|between|from|instead|at \d)\b"#)
    private static let trackRx = Rx(#"^(?:(?:am i|are we) (?:still )?(?:on track|on schedule|making progress|getting anywhere) (?:for|with|on|towards?|to (?:run|finish|do|complete|reach|hit)) (?:my |the |a )?(.+)|will i be ready for (?:my |the |a )?(.+)|how(?:'s| is) (?:my |the )?(.+?) (?:training|prep|preparation) (?:going|coming along))$"#)

    static func parse(_ raw: String) -> DayAsk? {
        guard raw.count <= 160 else { return nil }
        var s = raw.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        s = tail.removing(from: lead.removing(from: s)).trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        if let g = briefRx.groups(s) {
            // "Brief me" by itself is the briefing of the suite.
            return SuiteRouter.isOwnQuestion(raw) ? nil : .brief(g.compactMap { $0 }.dropFirst().contains("tomorrow") ? 1 : 0)
        }
        if forgets.matches(s) || isMissed(s) { return .forgetting }
        if both.matches(s) { return .habitsAndWork }
        if weekRx.matches(s) { return .week }
        if let g = timeRx.groups(s), let day = g[2], !bound.matches(g[1] ?? "") { return .time(what: g[1] ?? "", day: day) }
        if let g = freeRx.groups(s), let day = g[1], !s.hasPrefix("is ") || s.range(of: #" (?:free|open|clear)(?: for .+)?$"#, options: .regularExpression) != nil, !bound.matches(g[2] ?? "") { return .time(what: g[2] ?? "", day: day) }
        if ServiceAsk.day(raw) == nil, let x = trackRx.groups(s)?.dropFirst().compactMap({ $0 }).first { return .track(x) }
        return nil
    }
    /// The hours that are meant, when the words say so.
    static func hours(_ words: String) -> (ClosedRange<Int>, String)? {
        [(#"\blunch\b"#, 12...15, "12 and 3 PM"), (#"\bbreakfast\b"#, 7...10, "7 and 10 AM"), (#"\b(?:dinner|supper)\b"#, 19...22, "7 and 10 PM"), (#"\bmorning\b"#, 6...12, "6 AM and noon"), (#"\bafternoon\b"#, 12...17, "12 and 5 PM"),
         (#"\b(?:evening|tonight|night)\b"#, 17...23, "5 and 11 PM")].first { Rx($0.0).matches(words) }.map { ($0.1, $0.2) }
    }
}

/// Everything that was read for one such question.
struct DayData {
    let words: WorkWords, own: DaySummary, records: MomentumRecords?
    /// Why the work is not in it.
    var note: String?, hasWork = false
    /// Titles with their days.
    var goals: [String] { guard let g = records?.goals, !g.isEmpty else { return words.m.goals }; return g.map { $0.title + (words.when($0.target).isEmpty ? "" : ", " + words.when($0.target)) } }
}

extension ServicesRouter {
    private static let mostHeard = 45
    static let remindersOnly = "The links to your other apps are switched off, so this is from your reminders alone."

    /// nil: no such question, or it may not be answered at this door now.
    func wholeDay(_ raw: String) async -> RoutedReply? {
        guard !SplitTurn.isRest, isCalm(raw), let ask = DayAsk.parse(raw) else { return nil }
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return nil }
        if case .track(let x) = ask { return await onTrack(x, raw) }
        let d = await dayData(), zone = runtime.options.timeZone
        switch ask {
        case .brief(let n): return brief(raw, d, n)
        case .week:
            let lines = d.words.week(d.own).filter(WorkWords.isPlainFact)
            return answer(raw, d, lines, full: lines, empty: "I see nothing late and nothing due in the next seven days", visits: 0...6)
        case .forgetting:
            return answer(raw, d, sections(d, from: 0, most: 2, loose: true), full: sections(d, from: 0, most: 30, loose: true), empty: "I see nothing late, nothing due today and nothing put off", visits: 0...1)
        case .habitsAndWork: return RoutedReply(lines: [d.note].compactMap { $0 } + work(d) + [habits(d) ?? "Momentum is not tracking any habit of yours yet."], privateInput: true)
        case .time(let what, let day):
            guard let s = TimeResolver(timeZone: zone).span(of: day == "tonight" ? "today" : day.replacingOccurrences(of: #"^(?:on|this) (?=\w+day\b)| (?:morning|afternoon|evening|night)$|^this \w+$"#, with: "", options: .regularExpression).ifEmpty("today"), now: d.own.now) else { return nil }
            // "Today" begins long ago there, because what is late counts for a list. The hours asked about are those of this day.
            return hasTime(raw, d, s.start == .distantPast ? d.own.now : s.start, DayAsk.hours(what) ?? DayAsk.hours(day), what: what)
        case .track: return nil
        }
    }

    func brief(_ raw: String, _ d: DayData, _ n: Int) -> RoutedReply {
        let r = answer(raw, d, sections(d, from: n, most: 2), full: sections(d, from: n, most: 30), empty: "I see nothing late and nothing due \(d.words.dayName(n))", visits: n...n)
        noteDay(n)
        return r
    }

    /// The work of the user in Momentum in a line or two, for the life log, which knows the habits.
    func besideHabits() async -> [String] {
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return [] }
        let d = await dayData()
        return [d.note].compactMap { $0 } + work(d) + [habits(d).map { "In Momentum, " + $0.prefix(1).lowercased() + $0.dropFirst() }].compactMap { $0 }
    }

    func dayData() async -> DayData {
        let own = await runtime.daySummary(), zone = runtime.options.timeZone
        func words(_ m: MomentumDay) -> WorkWords { WorkWords(m: m, now: own.now, zone: zone) }
        guard allowed, let services else { return DayData(words: words(MomentumDay()), own: own, records: nil, note: Self.remindersOnly) }
        async let kept = Self.within(2) { try await services.recordsMomentum() }
        async let day = Self.within(2) { try await services.dayMomentum() }
        guard let m = await day else { _ = onDown(.momentum); return DayData(words: words(MomentumDay()), own: own, records: nil, note: Self.withoutMomentum) }
        return DayData(words: words(m), own: own, records: await kept, hasWork: true)
    }

    // MARK: wording

    func offset(_ d: Date, _ now: Date) -> Int { var c = Calendar(identifier: .gregorian); c.timeZone = runtime.options.timeZone; return c.dateComponents([.day], from: c.startOfDay(for: now), to: c.startOfDay(for: d)).day ?? 0 }
    /// Late, then the work of the day, then its reminders in their order. `loose`: also what was put off, what has no date, and tomorrow.
    private func sections(_ d: DayData, from n: Int, most: Int, loose: Bool = false) -> [String] {
        let w = d.words, zone = runtime.options.timeZone, open = w.m.allOpen, name = w.dayName(n)
        func due(_ n: Int) -> [String] { open.filter { w.days($0.due) == n }.map(\.title) }
        func mine(_ n: Int) -> [String] { (d.own.today + d.own.later).filter { $0.due.map { offset($0, d.own.now) == n } ?? false }.map { "\($0.title) at \(WorkWords.clock($0.due!, zone))" } }
        var out: [String] = [], named = Set<String>()
        func add(_ head: String, _ l: [String]) { let l = l.filter { named.insert($0).inserted }; if !l.isEmpty { out.append("\(head): \(WorkWords.some(l, most: most)).") } }
        if n == 0 { add("Late", late(d) + d.own.overdue.map(\.title)) }
        add("Work due \(name)", due(n)); add("In your reminders \(name)", mine(n))
        guard loose else { return out }
        add("Put off this week", (d.records?.slipped ?? []).filter { t in !named.contains { $0 == t || $0.hasPrefix(t + ", by ") } })
        add("Without a date", d.own.noTime.map(\.title) + open.filter { w.days($0.due) == nil }.map(\.title))
        add("Tomorrow", due(1) + mine(1))
        return out
    }
    /// "Renew the domain, by 2 days".
    private func late(_ d: DayData) -> [String] { d.words.m.allOpen.compactMap { t in d.words.days(t.due).flatMap { $0 < 0 ? "\(t.title), by \(-$0) day\($0 == -1 ? "" : "s")" : nil } } }
    private func habits(_ d: DayData) -> String? {
        guard let h = d.records?.habits, !h.isEmpty else { return nil }
        return "Habits this week: \(WorkWords.some(h.map { "\($0.title), \($0.done) of \($0.planned)" }))."
    }
    private func work(_ d: DayData) -> [String] {
        guard d.hasWork else { return [] }
        let w = d.words, open = w.m.allOpen, late = late(d), today = open.filter { w.days($0.due) == 0 }
        guard w.m.openCount > 0 || w.m.doneCount > 0 else { return ["At work nothing is open in Momentum."] }
        let counts = [late.isEmpty ? nil : "\(late.count) late", today.isEmpty ? nil : "\(today.count) due today"].compactMap { $0 }
        return ["At work, \(w.m.openCount) open" + (counts.isEmpty ? "" : ": " + counts.joined(separator: ", ")) + "." + (late.first.map { " Late is \($0)." } ?? today.first.map { " Next is \($0.title)." } ?? "")]
    }

    /// What Vitalis has is said by code, and only where health may be heard; the model that goes on with the talk never gets it.
    private func answer(_ raw: String, _ d: DayData, _ lines: [String], full: [String], empty: String, visits: ClosedRange<Int>) -> RoutedReply {
        var c = Calendar(identifier: .gregorian); c.timeZone = runtime.options.timeZone
        let start = c.startOfDay(for: d.own.now), there = switches().siblingsEnabled ? fromVitalis(c.date(byAdding: .day, value: visits.lowerBound, to: start)!, c.date(byAdding: .day, value: visits.upperBound + 1, to: start)!) : []
        let open = TurnChannel.current == .typed || switches().speaksHealth
        let health = there.isEmpty ? nil : open ? "In Vitalis: \(WorkWords.some(there, most: 2))." : Self.vitalisHas
        let said = lines.isEmpty && health == nil ? ["\(empty) in \(sources(d))."] : lines + [health].compactMap { $0 }
        let whole = full.isEmpty ? said : full + [there.isEmpty ? nil : "In Vitalis: \(WorkWords.some(there, most: 30))."].compactMap { $0 }
        remember(raw, lines.isEmpty ? [empty + "."] : lines, full)
        TurnReport.current?.whole = ([d.note].compactMap { $0 } + whole).joined(separator: "\n")
        guard TurnReport.current != nil else { return RoutedReply(lines: [d.note].compactMap { $0 } + (open ? whole : said), privateInput: true) }
        // Heard are the first lines and what Vitalis has; all of it is on the screen.
        var heard: [String] = [], left = Self.mostHeard - SpokenText.words((d.note ?? "") + " " + (health ?? ""))
        for l in lines { left -= SpokenText.words(l); if left < 0, !heard.isEmpty { break }; heard.append(l) }
        let short = heard.count < lines.count
        return RoutedReply(lines: [d.note].compactMap { $0 } + (lines.isEmpty ? said : heard + [health, short ? SpokenForm.rest : nil].compactMap { $0 }), privateInput: true)
    }
    /// For "why" and "tell me more". Only what the model may read goes there.
    func remember(_ raw: String, _ said: [String], _ facts: [String]) {
        forgetPlan()
        func may(_ l: [String]) -> [String] { l.filter { runtime.mayRead?($0) ?? false } }
        // "Am I free on Wednesday for the dentist": such a question stays here too.
        let asked = runtime.mayRead?(raw) == true && !HealthCue.matches(raw) && !Self.medical(raw) ? raw : "What is on my list?"
        thread.note(.init(about: .day, question: asked, answer: may(said).joined(separator: " ").ifEmpty("I read out what is on your lists."), facts: may(facts).joined(separator: "\n").ifEmpty("nothing"), at: runtime.clock.now()))
    }
    private func sources(_ d: DayData) -> String {
        var l = ["your reminders"]
        if d.hasWork { l.append("Momentum") }
        if switches().siblingsEnabled, case .records = VitalisLog(path: VitalisLog.path(on: runtime)).read() { l.append("Vitalis") }
        return l.count < 2 ? l[0] : l.dropLast().joined(separator: ", ") + " and " + l.last!
    }

    /// "Do I have time for a long lunch on Wednesday": what has an hour that day, and whether it falls into the hours that are meant.
    func hasTime(_ raw: String, _ d: DayData, _ start: Date, _ hours: (ClosedRange<Int>, String)?, what: String) -> RoutedReply {
        let zone = runtime.options.timeZone, now = d.own.now, n = offset(start, now), w = d.words
        var c = Calendar(identifier: .gregorian); c.timeZone = zone
        let day = c.startOfDay(for: start), end = c.date(byAdding: .day, value: 1, to: day)!
        func at(_ s: String) -> Date? { let p = s.split(separator: ":").compactMap { Int($0) }; return p.count == 2 ? c.date(bySettingHour: p[0], minute: p[1], second: 0, of: day) : nil }
        var fixed: [(from: Date, to: Date, what: String)] = (d.own.overdue + d.own.today + d.own.later).compactMap { t in t.due.flatMap { $0 >= max(now, day) && $0 < end ? ($0, $0, "\(t.title) at \(WorkWords.clock($0, zone))") : nil } }
        for b in d.records?.days.first(where: { w.days($0.date) == n })?.blocks ?? [] {
            if let a = at(b.start), let z = at(b.end), z > now { fixed.append((a, z, "\(b.title) from \(WorkWords.clock(a, zone)) to \(WorkWords.clock(z, zone))")) }
        }
        fixed.sort { $0.from < $1.from }
        let visits = switches().siblingsEnabled ? visitTimes(day, end).filter { $0.0 >= now } : [], open = TurnChannel.current == .typed || switches().speaksHealth
        let due = w.m.allOpen.filter { w.days($0.due) == n }.map(\.title), name = n < 2 ? w.dayName(n) : "on " + w.dayName(n)
        var lines: [String] = [], clash = false, hidden = false
        if let (span, words) = hours, let from = c.date(bySettingHour: span.lowerBound, minute: 0, second: 0, of: day), let to = c.date(bySettingHour: span.upperBound, minute: 0, second: 0, of: day) {
            let hits = fixed.filter { $0.from < to && ($0.to > from || $0.from >= from) }.map(\.what), body = visits.filter { $0.0 >= from && $0.0 < to }.map { "\($0.1) at \(WorkWords.clock($0.0, zone))" }
            clash = !hits.isEmpty || !body.isEmpty; hidden = !body.isEmpty && !open
            let known = hits + (open ? body : [])
            if to <= now { lines.append("Those hours are over for today.") }
            else if !clash { lines.append("Yes, as far as I can see: nothing is set between \(words) \(name).") }
            else { lines.append(known.isEmpty ? "Perhaps not." : "It gets tight between \(words): \(WorkWords.some(known)).") }
        }
        let shownVisits = open ? visits.map { "\($0.1) at \(WorkWords.clock($0.0, zone))" } : [], inClash = lines.first ?? ""
        let rest = (fixed.map(\.what) + shownVisits).filter { !inClash.contains($0) }
        if !rest.isEmpty { lines.append("\(clash ? "Also" : "You have") \(lines.isEmpty || n < 2 ? name : "that day"): \(WorkWords.some(rest)).") }
        if !due.isEmpty { lines.append("Work due \(n < 2 ? w.dayName(n) : "that day"): \(WorkWords.some(due, most: 2)).") }
        if !open, !visits.isEmpty { lines.append(hidden ? Self.vitalisHas : "Vitalis has something that day too. I do not read it out.") }
        if lines.isEmpty { lines.append("I see nothing \(name).") }
        // What it rests on is said, because a calendar is not in it.
        lines.append("I only see \(sources(d)).")
        // The visits are not among them.
        let mine = fixed.map(\.what) + due
        remember(raw, ["You asked about your time \(name)."], mine)
        noteDay(n, time: what)
        return RoutedReply(lines: [d.note].compactMap { $0 } + lines, privateInput: true)
    }

    /// "Am I on track for the half marathon": the goal as Momentum has it, and the runs of the log. It is never an entry, and never goes to Vitalis.
    private func onTrack(_ x: String, _ raw: String) async -> RoutedReply? {
        let want = OwnerWords.stems(x).subtracting(OwnerWords.stems("goal project target plan training this week month year"))
        guard !want.isEmpty else { return nil }
        let isBody = Self.medical(raw) || Self.runs.matches(x), d = await dayData(), w = d.words
        var lines: [String] = []
        if let g = GoalMatch.best(x, d.records?.goals.map(\.title) ?? []).map({ d.records!.goals[$0] }) {
            let n = w.days(g.target), when = n.map { $0 < 0 ? ", which was due \(-$0) day\($0 == -1 ? "" : "s") ago" : ", \($0) day\($0 == 1 ? "" : "s") to go" } ?? ""
            lines.append("Your goal \"\(g.title)\"\(when)" + (g.done + g.open == 0 ? " has no task in Momentum yet." : ": \(g.done) done, \(g.open) to do" + (g.next.isEmpty ? "." : ", next is \(g.next).")))
        } else if let g = GoalMatch.best(x, w.m.goals).map({ w.m.goals[$0] }) { lines.append("Your goal \"\(g)\" is in Momentum, and I cannot see how far it is.") }
        else {
            // Somebody else may know a thing by that name, when it is not about the body.
            guard isBody else { return nil }
            lines.append(d.hasWork ? "Momentum has no goal by that name." : d.note ?? Self.goalsAway)
        }
        if Self.runs.matches(x + " " + lines[0]) {
            let now = d.own.now, r = await TurnWiring.lifelog(on: runtime)?.look("exercise.run", "days", from: now.addingTimeInterval(-27 * 86400), to: now)
            if let l = r?.lines.first { lines.append("In the last four weeks: \(l)") } else { lines.append("I have no log of your runs to go by.") }
        }
        lines.append("I cannot tell whether that is enough.")
        remember(raw, lines, lines)
        return RoutedReply(lines: lines, privateInput: true)
    }
    private static let runs = Rx(#"\b(?:run|runs|running|marathon|5k|10k|race)\b"#)

    // MARK: a new goal

    private static let newGoal = Rx(#"^(?:(?:please|hey|ok|okay|jarvis|and|also|can you|could you)[, ]+)*(?:(?:add|set|create|make|save|note)(?: me)? (?:a |an |another |my )?(?:new )?goal(?: for me)?(?: ?[:,]| to| of| that)+|(?:here's|here is) a new goal(?: ?[:,]| to| of)+|(?:my )?new goal(?: is)?(?: ?[:,]| to)+|(?:i have|i've|i've got|i have got|i got|i just set|i set myself)(?: just)? (?:a|another|one) new goal(?: for (?:me|myself|you))?(?: ?[:,.]| to| of| that is| which is| and it is| and it's)+) (.+)$"#)
    /// Whether it may be read is judged by the goal, which is all that is sent: "I have a new" before it told of the user and held every goal back.
    /// "Add a new goal: hire my first engineer by June": the words say where it belongs, so no model has to choose. nil: a private word is in it, or no goal.
    func addsGoal(_ raw: String) async -> RoutedReply? {
        guard !SplitTurn.isRest, isCalm(raw), let what = Self.newGoal.groups(raw.replacingOccurrences(of: "\u{2019}", with: "'"))?[1], runtime.mayRead?("Add a new goal: " + what) == true, what.split(separator: " ").count > 1, await mayAsk() else { return nil }
        // Momentum reads it with its own model, and that takes a while.
        let work = Task { await recordGoal("My goal: " + what) }
        guard let turn = AdviceTurn.current, let release = turn.release, await !Self.ends(work, within: 1), await release(Self.wait(.momentum)) else { return await work.value }
        var r = await work.value
        turn.handed = (r.lines.joined(separator: " "), false); r.lines.insert(Self.wait(.momentum), at: 0)
        return r
    }
}

/// "By June" is no day, and Momentum asks for one. The last day of that month is what is meant, or the day before it for "before June"; it is read back.
enum GoalDate {
    private static let names = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let month = Rx(#"\b(by|before|until|till)(?: the)?(?: (?:end|last day) of)? ("# + names.joined(separator: "|") + #")(?: (\d{4}))?(?= *[.!?]*$)"#)
    /// The words with the day in them, and that day.
    static func settled(_ text: String, now: Date, zone: TimeZone) -> (text: String, day: String)? {
        guard let g = month.groups(text), let r = month.range(in: text), let word = g[1]?.lowercased(), let m = names.firstIndex(of: g[2]?.lowercased() ?? "") else { return nil }
        // "By the end of June" ends in June, whatever stands before it.
        let isBefore = word == "before" && text[r].range(of: " of ", options: .caseInsensitive) == nil
        var c = Calendar(identifier: .gregorian); c.timeZone = zone
        let today = c.dateComponents([.year, .month], from: now)
        guard let thisYear = today.year, let thisMonth = today.month else { return nil }
        let year = g[3].flatMap { Int($0) } ?? (m + 1 < thisMonth || isBefore && m + 1 == thisMonth ? thisYear + 1 : thisYear)
        guard let first = c.date(from: DateComponents(year: year, month: m + 1, day: 1)), let next = c.date(byAdding: .month, value: 1, to: first), let last = c.date(byAdding: .day, value: -1, to: isBefore ? first : next), last >= c.startOfDay(for: now) else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "d MMMM yyyy"
        let day = f.string(from: last)
        return (text.replacingCharacters(in: r, with: "by \(day)"), day)
    }
}

/// Whether a sentence puts something on another day than its own. The model reads the right dates and still mixes them up when it sums up many.
struct DayCheck: Sendable {
    /// Titles with their days from today. What is late already is not among them.
    let items: [(title: String, day: Int)], weekday: Int
    private static let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"], states = Rx(#"\b(?:due|have|has|is|are|need|there's)\b"#)

    init(items: [(title: String, day: Int)], now: Date, zone: TimeZone) {
        self.items = items.filter { $0.day >= 0 }
        var c = Calendar(identifier: .gregorian); c.timeZone = zone; weekday = c.component(.weekday, from: now) - 1
    }
    func isWrong(_ sentence: String) -> Bool {
        let all = sentence.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        let stems = all.map { OwnerWords.stems($0) }
        let days: [(at: Int, day: Int)] = all.enumerated().compactMap { i, x in
            if x == "today" || x == "tonight" { return (i, 0) }; if x == "tomorrow" { return (i, 1) }
            return Self.names.firstIndex(of: x).map { (i, ($0 - weekday + 7) % 7) }
        }
        guard let firstDay = days.first?.at else { return false }
        let found: [(from: Int, to: Int, day: Int)] = items.compactMap { t in
            let want = OwnerWords.stems(t.title), hits = stems.indices.filter { !stems[$0].isDisjoint(with: want) }, got = Set(hits.flatMap { stems[$0].intersection(want) })
            guard !want.isEmpty, got.count >= min(2, want.count), let a = hits.first, let b = hits.last, b - a <= t.title.split(separator: " ").count + 3 else { return nil }
            return (a, b, t.day)
        }
        guard let first = found.map(\.from).min() else { return false }
        // "Today you have A and B, tomorrow C", or "A is due today, B tomorrow".
        let isAhead = firstDay < first
        return found.contains { x in
            guard let d = isAhead ? days.last(where: { $0.at < x.from }) : days.first(where: { $0.at > x.to }) else { return false }
            // "Start on the mails today" is advice about something that is due later.
            return d.day != x.day && (d.day != 0 || Self.states.matches(sentence))
        }
    }
}

private extension String { func ifEmpty(_ s: String) -> String { isEmpty ? s : self } }
