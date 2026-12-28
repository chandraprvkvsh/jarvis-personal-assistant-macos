import Foundation
import JarvisBrain
import JarvisCore
import JarvisScheduler
import JarvisServices
import JarvisSuite

struct DayFocus: Sendable {
    /// `task`: the reminder it is. Work of Momentum has none.
    struct Item: Sendable, Equatable { let title: String, day: Int?, line: String; var task: UUID? = nil }
    /// Everything that was looked at, the most pressing first.
    var items: [Item] = []
    /// The places in `items` that the answer named.
    var named: [Int] = []
    /// Days from today, when the answer was about one day.
    var day: Int?
    /// What the time was for, after "do I have time for lunch on Friday".
    var time: String?

    /// Which of these an answer in words names.
    static func named(in answer: String, _ items: [Item]) -> [Int] {
        let said = OwnerWords.stems(answer)
        return items.indices.filter { i in let t = OwnerWords.stems(items[i].title); return !t.isEmpty && t.intersection(said).count >= min(t.count, max(2, t.count - 1)) }
    }
}
final class DayFocusKeeper: @unchecked Sendable {
    private let lock = NSLock(); private var _last: (focus: DayFocus, turn: Int, at: Date)?
    func note(_ f: DayFocus, turn: Int, at: Date) { lock.withLock { _last = (f, turn, at) } }
    /// "Why is that one first" goes on with the same thing.
    func carry(turn: Int, now: Date) { lock.withLock { if let l = _last, turn - l.turn <= 1, now.timeIntervalSince(l.at) < TalkThread.window { _last = (l.focus, turn, now) } } }
    func recent(turn: Int, now: Date) -> DayFocus? { lock.withLock { _last.flatMap { turn - $0.turn == 1 && now.timeIntervalSince($0.at) < TalkThread.window ? $0.focus : nil } } }
}

/// More questions about the day that are known by their whole wording and answered from the records by code, like those of `DayAsk`.
enum DayMore: Equatable {
    enum Scope: Equatable { case work, own, both }
    case urgent(Scope), late(Scope), goals
    /// These go on with the last answer.
    case next, dayAfter, on(String), remind, fits(String)

    private static let lead = Rx(#"^(?:(?:hey|hi|hello|ok|okay|so|well|please|jarvis|fine|right|great|thanks|good|cool|can you|could you|would you)[, ]+)+"#), tail = Rx(#"(?:[, ]+(?:please|jarvis|thanks|thank you))+$"#)
    private static let job = #"(?:work|office|job|momentum)"#, home = #"(?:home|house|personal(?: life)?|private(?: life)?|family|life|reminders)"#, of = #"(?: (?:stuff|things|tasks|items|side|list|lists))?"#
    private static let at = #"(?:(?:both|across|at|in|on|for|from|my|the) )*"#
    private static let both = Rx(",? ?\\b" + at + "(?:" + job + of + "(?:,| and| or| plus| as well as)+ " + at + home + "|" + home + of + "(?:,| and| or| plus| as well as)+ " + at + job + ")" + of + #"\b|,? ?\b(?:everywhere|across (?:everything|the board|(?:all )?(?:of )?my (?:apps|lists))|(?:in|on) all (?:of )?my (?:apps|lists))\b"#)
    private static let onlyWork = Rx(",? ?\\b(?:at|in|from|for|on) (?:my |the )?" + job + of + #"\b"#), onlyOwn = Rx(#",? ?\b(?:at home|in my (?:personal|private) (?:life|list)|(?:in|on|from|among) my reminders)\b"#)
    private static let urgentRx = Rx(#"^(?:(?:go|look|run|check|scan|read) (?:(?:through|over|at|across|in) )?(?:all )?(?:of )?(?:my |the )?(?:lists?|everything|apps|tasks|reminders|stuff)(?:,? (?:and|then))*,? )?(?:(?:tell|show|give) me |pick |find |name )?(?:what(?:'s| is) )?(?:the |my )?(?:(?:single|one|absolute|very) )*most (?:urgent|pressing|burning)(?: (?:thing|task|item|one|job|matter|issue))?(?: (?:to do|for me|i have|i need to do|on my (?:list|plate|lists)|right now|now|today|waiting|there is|in there|that needs? (?:my attention|doing)))*$"#)
    private static let lateRx = Rx(#"^(?:(?:(?:give|show|tell|read|list)(?: me)?|list|what(?:'s| is| are)?|which|is|are|do i have|have i got|there|me) )*(?:(?:all|everything|anything|things?|tasks?|items?|stuff|ones?|the|of|my|i have|that(?:'s| is| are)|is|are) )*(?:overdue|late|past due)(?: (?:things|tasks|items|stuff|ones))?$"#)
    private static let goalsRx = Rx(#"^(?!.*\b(?:should|could|can|would|might)\b)(?:(?:what|which|show me|list|tell me|read me) )(?:are )?(?:all )?(?:of )?(?:the |my )?(?:goals|targets) (?:(?:that )?(?:have i|i have|i've|did i|do i have|am i|i) ?(?:set|got|made|have|given)?(?: up)? ?)?(?:for (?:myself|me|this year|the year|next year))(?: (?:this year|so far|now))*$"#)
    private static let weekday = #"(?:mon|tues|wednes|thurs|fri|satur|sun)day"#, day = #"((?:next |this )?"# + weekday + #"|tomorrow|today|tonight)(?: (?:morning|afternoon|evening|night))?"#
    private static let nextRx = Rx(#"^(?:(?:and|then|so)[, ]+)*(?:(?:what(?:'s| is| comes| do i have| have i got)?|anything|what's left)(?: (?:next|due|right|else|comes))* )?after (?:that|it|those|them|this|these)(?: ones?)?$|^and (?:what(?:'s| is| comes) )?next$"#)
    private static let afterRx = Rx(#"^(?:(?:and|so|then|what about|how about|what of)[, ]+)*(?:on )?the (?:day after(?: (?:that|it))?|next day|following day)$"#)
    private static let onRx = Rx(#"^(?:and |so |then )*(?:(?:and|what about|how about|what of) )(?:on )?"# + day + "$")
    private static let it = #"(?:it|that|this|that one|this one)"#
    private static let remindRx = Rx(#"^(?:and )?(?:remind|nudge|ping) me (?:(?:about|of|to do) "# + it + #",? (?!to\b|and\b).+|(?!about\b|of\b|to\b).+ (?:about|of) "# + it + ")$")
    private static let fitsRx = Rx(#"^(?:(?:and|so|maybe|then) )*(?:(?:how|what) about (?:on )?"# + day + #" (?:for|to do) "# + it + #"|(?:can|could|should) (?:i|we) do "# + it + #" (?:on )?"# + day + #"|(?:would|does|will|is) "# + day + #" (?:work|good|okay|ok|fine)(?: for "# + it + #")?)(?: instead)?$"#)

    static func parse(_ raw: String) -> DayMore? {
        guard raw.count <= 160 else { return nil }
        let ends = CharacterSet(charactersIn: " .!?,")
        var s = raw.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: ends)
        s = tail.removing(from: lead.removing(from: s)).trimmingCharacters(in: ends)
        if nextRx.matches(s) { return .next }
        if afterRx.matches(s) { return .dayAfter }
        if let g = onRx.groups(s)?.dropFirst().compactMap({ $0 }).first { return .on(g) }
        if let g = fitsRx.groups(s)?.dropFirst().compactMap({ $0 }).first { return .fits(g) }
        if remindRx.matches(s) { return .remind }
        if s.hasPrefix("and ") { s = String(s.dropFirst(4)) }
        if goalsRx.matches(s) { return .goals }
        let found: (Scope, String)? = both.matches(s) ? (.both, both.removing(from: s)) : onlyWork.matches(s) ? (.work, onlyWork.removing(from: s)) : onlyOwn.matches(s) ? (.own, onlyOwn.removing(from: s)) : nil
        let core = (found?.1 ?? s).split(separator: " ").joined(separator: " ").trimmingCharacters(in: ends)
        if urgentRx.matches(core) { return .urgent(found?.0 ?? .both) }
        // Without a place the question has its answer already.
        if let found, lateRx.matches(core) { return .late(found.0) }
        return nil
    }
}

extension ServicesRouter {
    /// nil: no such question, nothing it could go on with, or it may not be answered at this door now.
    func dayMore(_ raw: String) async -> RoutedReply? {
        guard !SplitTurn.isRest, isCalm(raw) else { return nil }
        let now = runtime.clock.now(), turn = runtime.turns, last = focus.recent(turn: turn, now: now)
        if last != nil, ServiceAsk.goesOn(raw) { focus.carry(turn: turn, now: now); return nil }
        guard let ask = DayMore.parse(raw) else { return nil }
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return nil }
        switch ask {
        case .urgent(let s): return await urgent(raw, s)
        case .late(let s): return await late(raw, s)
        case .goals: return await allGoals(raw)
        case .next: return last.flatMap { $0.items.isEmpty ? nil : after($0) }
        case .dayAfter: guard let last, let n = last.day else { return nil }; return await another(raw, n + 1, last)
        case .on(let w): guard let last, last.day != nil, let n = dayNumber(w) else { return nil }; return await another(raw, n, last)
        case .remind: return await last.asyncFlatMap { await self.remind(raw, $0) }
        case .fits(let w):
            guard last == nil, let talk = thread.recent(now: now, turn: turn).last, talk.about != .day, let n = dayNumber(w) else { return nil }
            return await fits(raw, n, talk)
        }
    }
    private func dayNumber(_ words: String) -> Int? {
        if ["today", "tonight"].contains(words) { return 0 }
        let now = runtime.clock.now()
        return TimeResolver(timeZone: runtime.options.timeZone).span(of: words, now: now).map { offset($0.start == .distantPast ? now : $0.start, now) }
    }

    // MARK: the order of things

    /// What is open, the most pressing first: the longest late, then today with the work before the hours, then by day. Without a date comes last.
    func ranked(_ w: WorkWords, _ own: DaySummary?) -> [DayFocus.Item] {
        let zone = runtime.options.timeZone
        var all: [(DayFocus.Item, Date)] = w.m.allOpen.map { t in (.init(title: t.title, day: w.days(t.due), line: w.line(t)), .distantPast) }
        for i in (own?.overdue ?? []) + (own?.today ?? []) + (own?.later ?? []) + (own?.noTime ?? []) {
            let isLate = i.due.map { $0 < w.now } ?? false
            // One of this morning is late as well, and stands before the rest of the day.
            all.append((.init(title: i.title, day: i.due.map { min(offset($0, w.now), isLate ? -1 : .max) }, line: i.title + (i.due.map { (isLate ? ", overdue since " : ", ") + Voice.describe($0, now: w.now, timeZone: zone) } ?? ""), task: i.id), i.due ?? .distantFuture))
        }
        return all.enumerated().sorted { a, b in
            let x = a.element.0.day ?? .max, y = b.element.0.day ?? .max
            return x != y ? x < y : a.element.1 != b.element.1 ? a.element.1 < b.element.1 : a.offset < b.offset
        }.map(\.element.0)
    }
    private func items(_ d: DayData, _ s: DayMore.Scope) -> [DayFocus.Item] { ranked(s == .own ? WorkWords(m: MomentumDay(), now: d.words.now, zone: d.words.zone) : d.words, s == .work ? nil : d.own) }
    private func note(_ f: DayFocus) { focus.note(f, turn: runtime.turns, at: runtime.clock.now()) }
    /// After an answer that a model or other code worded.
    func noteFocus(_ items: [DayFocus.Item], answer: String, day: Int?) { note(DayFocus(items: items, named: DayFocus.named(in: answer, items), day: day)) }
    func noteDay(_ n: Int?, time: String? = nil) { note(DayFocus(day: n, time: time)) }

    static func urgentLines(_ l: [DayFocus.Item]) -> [String] {
        guard let f = l.first else { return [] }
        let why = f.line.dropFirst(f.title.count).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        var out = ["The most urgent is \(f.title)" + (why.isEmpty ? ", and it has no date." : ": \(why).")]
        if l.count > 1, l[1].day != nil { out.append("Next is \(l[1].line).") }
        return out
    }
    private func urgent(_ raw: String, _ s: DayMore.Scope) async -> RoutedReply? {
        let d = await dayData(), l = items(d, s)
        // Without Momentum there is no answer about work.
        guard s != .work || d.hasWork else { return RoutedReply(lines: [Self.closed(.momentum)], privateInput: true) }
        let lines = l.isEmpty ? ["Nothing is open" + (s == .work ? " in Momentum." : s == .own ? " in your reminders." : ", at work or in your reminders.")] : Self.urgentLines(l)
        remember(raw, lines, l.map(\.line))
        note(DayFocus(items: l, named: l.isEmpty ? [] : [0]))
        return RoutedReply(lines: (s == .own ? [] : [d.note].compactMap { $0 }) + lines, privateInput: true)
    }
    private func late(_ raw: String, _ s: DayMore.Scope) async -> RoutedReply? {
        let d = await dayData(), l = items(d, s), hits = l.indices.filter { (l[$0].day ?? 0) < 0 }
        guard s != .work || d.hasWork else { return RoutedReply(lines: [Self.closed(.momentum)], privateInput: true) }
        func some(_ work: Bool) -> [String] { hits.map { l[$0] }.filter { ($0.task == nil) == work }.map(\.line) }
        var lines: [String] = [], full: [String] = []
        func add(_ place: String, _ x: [String]) {
            lines.append(x.isEmpty ? "Nothing is late \(place)." : "Late \(place): \(WorkWords.some(x)).")
            full.append(x.isEmpty ? "Nothing is late \(place)." : "Late \(place): \(WorkWords.some(x, most: 30)).")
        }
        if s != .own, d.hasWork { add("at work", some(true)) }
        if s != .work { add("in your reminders", some(false)) }
        remember(raw, lines, hits.map { l[$0].line })
        note(DayFocus(items: l, named: hits))
        TurnReport.current?.whole = ([s == .own ? nil : d.note].compactMap { $0 } + full).joined(separator: "\n")
        return RoutedReply(lines: (s == .own ? [] : [d.note].compactMap { $0 }) + (TurnReport.current == nil && TurnChannel.current == .typed ? full : lines), privateInput: true)
    }
    static func goalLines(_ goals: [String]) -> [String] { goals.isEmpty ? ["Momentum has no goal of yours yet."] : ["Your goal\(goals.count == 1 ? " is" : "s are"): \(WorkWords.some(goals, most: 5))."] }
    private func allGoals(_ raw: String) async -> RoutedReply? {
        let d = await dayData()
        guard d.hasWork else { return RoutedReply(lines: [allowed ? Self.goalsAway : Self.linksOff], privateInput: true) }
        let lines = Self.goalLines(d.goals)
        remember(raw, lines, d.goals)
        return RoutedReply(lines: lines, privateInput: true)
    }

    // MARK: going on

    /// "And what's after that": what comes behind the last one that was named, as far as it is due on the same day.
    private func after(_ f: DayFocus) -> RoutedReply {
        let from = (f.named.max() ?? -1) + 1, rest = f.items.indices.filter { $0 >= from }
        guard let first = rest.first else { note(f); return RoutedReply(lines: ["Nothing after that."], privateInput: true) }
        let hits = Array(rest.prefix { f.items[$0].day == f.items[first].day }.prefix(3))
        var g = f; g.named = hits; note(g)
        let lines = ["After that: \(hits.map { f.items[$0].line }.joined(separator: "; "))."]
        remember("What is on my list?", lines, f.items.map(\.line))
        return RoutedReply(lines: lines, privateInput: true)
    }
    /// The same question for another day.
    private func another(_ raw: String, _ n: Int, _ f: DayFocus) async -> RoutedReply? {
        guard (0...60).contains(n) else { return nil }
        let d = await dayData()
        var c = Calendar(identifier: .gregorian); c.timeZone = runtime.options.timeZone
        guard f.time == nil else { return hasTime(raw, d, c.date(byAdding: .day, value: n, to: c.startOfDay(for: d.own.now))!, DayAsk.hours(f.time!), what: f.time!) }
        return brief(raw, d, n)
    }
    /// "Remind me about it at 4", right behind one thing that was named. A reminder that is there is moved; work gets one of its own. nil: it is not
    /// plain which thing or which time is meant.
    private func remind(_ raw: String, _ f: DayFocus) async -> RoutedReply? {
        let now = runtime.clock.now(), resolver = TimeResolver(timeZone: runtime.options.timeZone)
        guard f.named.count == 1, let i = f.named.first, FallbackParser.repeats(in: raw) == nil, let when = resolver.extract(from: raw).whenText, let due = resolver.resolve(when, now: now)?.date, due > now else { return nil }
        let t = f.items[i]
        let r = if let id = t.task { await runtime.pipeline.run(.reschedule(id, to: due), words: raw) } else { await runtime.pipeline.addTask(t.title, due: due, dueText: when, by: false, repeats: nil, words: raw) }
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        TurnWiring.elsewhere(on: runtime)?.clear()
        var x = RoutedReply(lines: r.lines, privateInput: true); x.outcomes = r.outcomes; return x
    }
    /// "How about Sunday for that", right behind advice: what stands on that day. It is about the advice, and nothing on the list is moved for it.
    private func fits(_ raw: String, _ n: Int, _ talk: TalkThread.Exchange) async -> RoutedReply? {
        guard n >= 0 else { return nil }
        let d = await dayData(), name = n < 2 ? d.words.dayName(n) : "on " + d.words.dayName(n), there = d.words.m.allOpen.filter { d.words.days($0.due) == n }.map(\.title) + (d.own.today + d.own.later).filter { $0.due.map { offset($0, d.own.now) == n } ?? false }.map { "\($0.title) at \(WorkWords.clock($0.due!, runtime.options.timeZone))" }
        var c = Calendar(identifier: .gregorian); c.timeZone = runtime.options.timeZone
        let start = c.date(byAdding: .day, value: n, to: c.startOfDay(for: d.own.now))!, visits = switches().siblingsEnabled ? fromVitalis(start, c.date(byAdding: .day, value: 1, to: start)!) : [], open = TurnChannel.current == .typed || switches().speaksHealth
        var lines = [there.isEmpty && visits.isEmpty ? "I see nothing set \(name), so that can work." : there.isEmpty ? nil : "\(name.prefix(1).uppercased() + name.dropFirst()) you have \(WorkWords.some(there))."].compactMap { $0 }
        if !visits.isEmpty { lines.append(open ? "In Vitalis: \(WorkWords.some(visits))." : Self.vitalisHas) }
        lines.append("Say \"remind me \(name) to\" and what it is, and I put it on your list.")
        // The talk goes on; what Vitalis has is not in it.
        thread.note(talk); thread.note(.init(about: talk.about, question: raw, answer: "I told you what is set \(name).", isHealth: talk.isHealth, at: runtime.clock.now()))
        return RoutedReply(lines: [d.note].compactMap { $0 } + lines, privateInput: true)
    }

    // MARK: when no model words the answer

    /// The part of the overview that was asked for. nil: the question names no part, and the whole is said.
    func part(_ q: String, _ l: [DayFocus.Item], goals: [String], words: WorkWords, days: ClosedRange<Int>, onlyWork: Bool) -> [String]? {
        if Self.asksGoals.matches(q) { return Self.goalLines(goals) }
        if Self.asksUrgent.matches(q) { return l.isEmpty ? nil : Self.urgentLines(l) }
        if Self.asksLate.matches(q) { let x = l.filter { ($0.day ?? 0) < 0 }.map(\.line); return [x.isEmpty ? "Nothing is late." : "Late: \(WorkWords.some(x))."] }
        let named = l.filter { t in OwnerWords.evidence(q, title: t.title, others: l.filter { $0 != t }.map(\.title)) == .named }
        if (1...3).contains(named.count) { return ["Still open: \(named.map(\.line).joined(separator: "; "))."] }
        if Self.asksCount.matches(q) {
            let n = onlyWork ? words.m.openCount : l.count + max(0, words.m.openCount - words.m.allOpen.count), late = l.filter { ($0.day ?? 0) < 0 }.count, today = l.filter { $0.day == 0 }.count
            return ["\(n) \(n == 1 ? "is" : "are") open\(onlyWork ? " at work" : ""): \(late) late, \(today) due today."] + l.prefix(1).map { "First is \($0.line)." }
        }
        // For a part of the day the hours count, and work has none.
        guard days.count == 1, let n = days.first, Overview.namesDay.matches(q), !Overview.namesPart.matches(q) else { return nil }
        let x = l.filter { $0.day == n || n == 0 && ($0.day ?? 0) < 0 }.map(\.line), name = words.dayName(n)
        return [x.isEmpty ? "I see nothing due \(name)." : "For \(name): \(WorkWords.some(x))."]
    }
    private static let asksGoals = Rx(#"\b(?:goals|targets)\b"#), asksUrgent = Rx(#"\b(?:urgent|pressing|burning|the one thing)\b"#), asksLate = Rx(#"\b(?:late|overdue|past due|slipp\w+)\b"#), asksCount = Rx(#"\bhow (?:many|much)\b"#)
}
extension Overview {
    static let namesDay = Rx(#"\b(?:today|tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b"#), namesPart = Rx(#"\b(?:morning|afternoon|evening|tonight|night)\b"#)
}
private extension Optional {
    func asyncFlatMap<T>(_ f: (Wrapped) async -> T?) async -> T? { if let self { await f(self) } else { nil } }
}

/// Which goal the user means. They seldom say its whole title: "the April race" is "Run a half marathon in April".
enum GoalMatch {
    private static let same: [(String, String)] = [("run", "run runs runner running ran race races marathon marathons 5k 10k 21k 42k jog jogging"), ("ship", "ship shipping launch launching release releasing"), ("hire", "hire hiring recruit recruiting"),
                                                   ("save", "save saving savings"), ("read", "read reading book books"), ("learn", "learn learning study studying")]
    private static let one: [String: String] = same.reduce(into: [:]) { d, p in for w in p.1.split(separator: " ") { for s in OwnerWords.stems(String(w)) { d[s] = p.0 } } }
    /// They say when and how, and not what.
    private static let loose = OwnerWords.stems("january february march april may june july august september october november december half full first next new big goal project target plan training year month week the")
    private static func words(_ s: String) -> Set<String> { Set(OwnerWords.stems(s).map { one[$0] ?? $0 }) }

    /// nil: none, or two fit as well.
    static func best(_ said: String, _ titles: [String]) -> Int? {
        let want = words(said), core = want.subtracting(loose)
        guard !core.isEmpty else { return nil }
        let own = OwnerWords.stems(said).subtracting(OwnerWords.stems("goal project target plan training this week month year")), whole = titles.indices.filter { !own.isEmpty && own.isSubset(of: OwnerWords.stems(titles[$0])) }
        if whole.count == 1 { return whole[0] }
        // At least half of what carries the words, and never a month alone.
        let hits = titles.enumerated().map { i, t in (i, words(t).intersection(core).count, words(t).intersection(want).count) }.filter { $0.1 > 0 && $0.1 * 2 >= core.count }
        guard let top = hits.max(by: { ($0.1, $0.2) < ($1.1, $1.2) }), hits.filter({ $0.1 == top.1 && $0.2 == top.2 }).count == 1 else { return nil }
        return top.0
    }
}

/// "Put down a goal for me: read twelve books by March" asks for a goal and not for a note.
enum GoalWords {
    private static let jot = Rx(#"^((?:(?:please|hey|ok|okay|jarvis|and|also|can you|could you|i want to|i'd like to|let's)[, ]+)*)(?:(?:put|note|write|jot|mark|take|set|get)(?: me)? down|record|log|put in|enter|register)(?: me)? (?=(?:(?:a|an|another|my|one|this|the)(?: new| more)? |new )?goal\b)"#)
    private static let article = Rx(#"\badd (?:one more|this|the|one|new) (?=(?:new )?goal\b)"#)
    static func plain(_ raw: String) -> String { jot.matches(raw) ? article.removing(from: jot.removing(from: raw, with: "add "), with: "add a ") : raw }
}
