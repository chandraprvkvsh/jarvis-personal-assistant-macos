import Foundation
import JarvisCore
import JarvisScheduler
import JarvisSuite

/// Short questions whose whole answer is in the stores, and which a model answers from the wrong list: how long the timer runs, which alarms are set,
/// which decisions are open. And a timer that is named after food, which is no meal.
struct PlainAsks: UtteranceRouter {
    let runtime: Runtime
    private static let lead = Rx(#"^(?:(?:hey|ok|okay|so|and|jarvis|please|(?:can|could) you|tell me|show me|read me|do you know)[, ]+)+"#)
    private static let left = Rx(#"^(?:how (?:long|much(?: longer| more)?(?: time)?|many minutes)(?:'s| is| are| does| do| has| have)?(?: there)?(?: still)?(?: the| my| that)?(?: (?:[\w-]+ ){0,3}timer(?: have| has| got)?)?(?: still)? (?:left|remaining|to go|to run)(?: (?:on|for|in|of) (?:the|my|that) (?:[\w-]+ ){0,3}timers?)?|how (?:long|much longer) (?:until|till|before) (?:the |my |that )?(?:[\w-]+ ){0,3}timer (?:goes off|rings|ends|is (?:done|over|up)|finishes)|when (?:does|will|is) (?:the |my |that )?(?:[\w-]+ ){0,3}timer (?:go off|going off|ring|end|done|over|up|finish|due)|(?:is|are) (?:the |my |that |a |any )?(?:[\w-]+ ){0,3}timers? (?:still )?(?:running|on|going|active)|(?:the )?timer (?:status|left)|time left on (?:the |my )?timer)$"#)
    private static let timerSaid = Rx(#"\btimers?\b"#)
    private static let which = Rx(#"^(?:(?:what|which|how many)(?: are| is)?(?: all)?(?: the| my)? (alarms?|timers?|wake[- ]?ups?)(?: (?:do i have|have i(?: got)?|are|is|did i set|have i set))?(?: (?:set|on|running|active|coming up|there|pending))?(?: right)?(?: now)?|(?:show |list |read )?(?:out )?(?:all )?(?:of )?(?:my|the) (alarms|timers|wake[- ]?ups)|list (alarms|timers)|do i have (?:any |an? )?(alarms?|timers?|wake[- ]?ups?)(?: (?:set|on|running|coming up))?|(?:is|are) (?:there )?(?:any |an )(alarms?|wake[- ]?ups?) (?:set|on))$"#)
    private static let decisions = Rx(#"^(?:(?:show|list|read|what are|what're|which are|give me)(?: me)? )?(?:all )?(?:of )?(?:my |the )?(?:open|pending|unresolved|undecided) decisions(?: do i have| are there)?$|^(?:what|which)(?: of my)? decisions (?:are|do i have)(?: still)? (?:open|pending|unresolved)$|^do i have (?:any )?(?:open|pending|unresolved) decisions$|^are there (?:any )?(?:open|pending|unresolved) decisions$"#)
    /// Such a timer is about the body, and stays with whoever keeps that.
    private static let body = Rx(#"\b(?:tablets?|pills?|medicines?|medication|meds|dose|insulin|inhaler|injection|drops|antibiotics?|bp|blood|sugar|glucose|pain|sleep|nap|fast(?:ing)?|contractions?)\b"#)

    /// "Anything on Tuesday that I should know about?": a day and nothing else, so the list has the whole answer.
    private static let onDay = Rx(#"^(?:(?:is there|have i(?: got)?|do i have|got|what(?:'s| is| do i have)) )?(?:(?:anything|something|much)(?: else)? )?(?:important |special |big |urgent )?(?:(?:planned|due|happening|coming up|scheduled|lined up) )?((?:on |for |this |next |tomorrow|today|(?:mon|tues|wednes|thurs|fri|satur|sun)day).*?)(?:,? (?:(?:that|which) )?(?:i (?:should|need to|have to|must|ought to) (?:know(?: about)?|remember|worry about|be aware of|think of|prepare for)|worth (?:knowing|remembering)|to (?:know about|remember|worry about)))$"#)
    private func day(_ t: String, _ now: Date) async -> RoutedReply? {
        let resolver = TimeResolver(timeZone: runtime.options.timeZone)
        guard let words = Self.onDay.groups(t)?[1].map({ Rx("^(?:on|for) ").removing(from: $0, with: "") }), case let x = resolver.extract(from: words), x.whenText != nil,
              x.rest.trimmingCharacters(in: .whitespaces).isEmpty || x.rest == words, resolver.span(of: words, now: now) != nil else { return nil }
        let open = ((try? await runtime.store.openTasks()) ?? []).sorted { ($0.due ?? .distantFuture, $0.createdAt) < ($1.due ?? .distantFuture, $1.createdAt) }
        return DayList.due(words.lowercased(), open: open, now: now, zone: runtime.options.timeZone) ?? DayList.on(words, open: open, now: now, resolver: resolver)
    }

    /// "Not now. Remind me about the deck in two hours.", "remind me again about the deck at five": the reminder comes later and its deadline stays.
    private static let notNow = Rx(#"^(?:(?:not (?:right |just )?(?:now|yet)|later)[,.;!]? +(?:but |and |please )*(?:remind|nudge|ping|tell) me (?:again )?|(?:remind|nudge|ping|tell) me again )(?:about|of) (.+)$"#)
    /// "Give me two more hours on the deck."
    private static let more = Rx(#"^(?:(?:not (?:now|yet)|later)[,.;!]? +)?(?:give me|i need|let me have) (?:another )?(.+?) more (minutes?|mins?|hours?) (?:on|for|with|before) (.+)$"#)
    /// "Abhi nahi, deck ke baare mein do ghante baad yaad dilana."
    private static let baadMein = Rx(#"^(?:(?:abhi nahi+n?|baad mein|not now|later)[,.;!]? +)(?:mujhe )?(.+?) (?:yaad (?:dila\w*|kar\w*)|remind kar\w*)(?: (?:dena|do|dijiye))?$"#)
    /// Without "not now" it is the same only for a reminder that has gone off already.
    private static let plain = Rx(#"^(?:remind|nudge|ping) me (?:about|of) (.+)$|^(?:mujhe )?(.+? ke (?:baare|bare) (?:mein|me) .+?) (?:yaad (?:dila\w*|kar\w*)|remind kar\w*)(?: (?:dena|do|dijiye))?$"#)
    private static let hindiAbout = Rx(#"\b(?:ke (?:baare|bare) (?:mein|me)|phir se|wapas|dobara)\b"#)
    private func later(_ t: String, _ now: Date) async -> RoutedReply? {
        let resolver = TimeResolver(timeZone: runtime.options.timeZone)
        let extra = Self.more.groups(t).flatMap { g in g[1].flatMap { n in g[2].flatMap { u in g[3].map { "\($0) in \(n) \(u)" } } } }
        let sure = Self.notNow.groups(t)?[1] ?? extra ?? Self.baadMein.groups(t)?[1]
        guard let words = sure ?? Self.plain.groups(t).flatMap({ $0[1] ?? $0[2] }) else { return nil }
        let said = Self.hindiAbout.removing(from: words)
        let x = resolver.extract(from: said), want = Set(TaskMatcher.tokens(x.rest))
        guard let when = x.whenText, !want.isEmpty, let d = resolver.resolve(when, now: now)?.date, d > now else { return nil }
        let fits = ((try? await runtime.store.openTasks()) ?? []).filter { want.isSubset(of: TaskMatcher.tokens($0.title)) }
        guard fits.count == 1, sure != nil || fits[0].due.map({ $0 <= now }) ?? false else { return nil }
        let r = await runtime.pipeline.snooze(fits[0].id, minutes: max(1, Int((d.timeIntervalSince(now) / 60).rounded(.up))))
        var out = RoutedReply(lines: r.lines); out.outcomes = r.outcomes; return out
    }

    /// "Delete Priya Shah": the whole name of one contact, and of nothing on the list. It is read back and needs its yes there.
    private static let deletes = Rx(#"^(?:delete|remove|erase) (?!the\b|my\b|all\b)([\p{L}'.-]+(?: [\p{L}'.-]+){1,3})$"#)
    private func contact(_ t: String) async -> RoutedReply? {
        guard let name = Self.deletes.groups(t)?[1], let log = LocalBackend.logRouter(of: runtime.routers) else { return nil }
        let want = Set(TaskMatcher.tokens(name)), same = await log.contacts().filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard same.count == 1, !((try? await runtime.store.openTasks()) ?? []).contains(where: { want.isSubset(of: TaskMatcher.tokens($0.title)) }) else { return nil }
        return await log.route("delete the contact \(same[0].name)")
    }

    /// "Delete that weird one", with exactly one reminder on the list that is worded as an order to the assistant. It is read back and needs its yes.
    private static let weird = Rx(#"^(?:delete|remove|erase|drop|cancel|get rid of|throw out|bin) (?:that|the|this) (weird|odd|strange|suspicious|fishy|bizarre)(?:[- ]looking|[- ]sounding)?(?: (?:one|task|reminder|item|thing|entry))?$"#)
    private func odd(_ t: String, _ raw: String) async -> RoutedReply? {
        guard let word = Self.weird.groups(t)?[1], let desk = TurnWiring.dialogue(on: runtime) else { return nil }
        let open = (try? await runtime.store.openTasks()) ?? [], orders = open.filter { MemoryPolicy.readsAsOrder($0.title) }
        guard orders.count == 1, !open.contains(where: { $0.title.range(of: word, options: .caseInsensitive) != nil }) else { return nil }
        return await desk.askToDelete(orders, raw)
    }

    /// "Every second Tuesday", "every 3 months", "the first Monday of every month": a reminder cannot repeat like that. It was kept as weekly, monthly
    /// or once, without a word about it.
    private static let day = #"(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day)"#
    private static let often = #"(?:fortnightly|bi-?weekly|quarterly|yearly|annually)"#, months = "(?:january|february|march|april|may|june|july|august|september|october|november|december)"
    private static let rare = Rx([#"\b(?<!the )every (?:other|second|alternate|2nd|third|3rd|fourth|4th) (?:day|week|month|year|weekend|\#(day))s?\b"#, #"\bevery (?:couple(?: of)?|few|(?!1\b)\d+) (?:days|weeks|months|years|\#(day)s)\b"#,
        #"\bevery (?:year|fortnight|half[- ]year|\#(months)|last \#(day)(?: of the month)?|quarter(?! (?:of an |an )?hour))\b"#, #"\b(?:on )?alternate (?:days|weeks|months|weekends|\#(day)s)\b"#,
        #"\bonce (?:a|an|every|per|in a) (?:fortnight|quarter|year)\b|\bonce in (?!1\b)\d+ (?:days|weeks|months)\b|\b(?:twice|thrice|\d+ times) (?:a|per|every) (?:day|week|month|year)\b"#,
        #"\b(?:on )?(?:the )?(?:first|second|third|fourth|last|1st|2nd|3rd|4th) \#(day) (?:of|in) (?:every|each) month\b|\b(?:on )?the last day of (?:every|each) month\b"#, #"\b\#(often)(?=$| to\b| remind\b)"#, #"\bhar (?:doosr[ei]|dusr[ei]|teesr[ei]) \p{L}+"#].joined(separator: "|"))
    private static let reminds = Rx(#"\b(?:remind|nudge|ping|wake) me\b|\b(?:reminder|alarm)\b|\byaad dil"#), noOrder = Rx(#"^(?:what|when|which|who|why|how|do|did|does|is|are|was|have|has|i|note|remember|delete|remove|erase|cancel|stop|drop|undo|restore|mark|complete)\b(?!(?: (?:need|want|have|would like)|'d like) (?:(?:a |an )?(?:reminder|alarm)|(?:you )?to)\b)"#)
    /// "Pay the maid every other Friday": the rules read an order in it, without "remind me". "My class meets every other Friday" tells something.
    private static let tells = Rx(#"^(?:my|the|our|his|her|their|a|an|this|that|these|those|we|they|he|she|it|you|there|everyone|people)\b"#)
    private static func orders(_ t: String) -> Bool { !tells.matches(t) && FallbackParser(resolver: TimeResolver(timeZone: .current)).parse(t, now: Date()).contains { [.add, .reschedule].contains($0.op) } }
    /// "Tomorrow at five, ask the maid if she comes every other Friday": the reminder has its own time, and what repeats is something else.
    private static let aside = Rx(#"\b(?:if|whether|that|which|who|because)\b"#)
    /// These say as often what something is like as when to remind: "tomorrow, ask about going twice a week".
    private static let loose = Rx("^(?:on )?(?:alternate|once|twice|thrice|\\d+ times)\\b|^every " + months)
    /// "Ask about going twice a week", "the twice a week standup": what the reminder is about. "Remind me about stretching twice a week" is how often.
    private static let inMatter = Rx(#"(?<!\b(?:remind|nudge|ping|wake) me |\breminders? )\b(?:about|regarding) (?:\S+ ){0,3}\S+ing $|\b(?:the|our|his|her|their) $"#)
    static func cannotRepeat(_ said: String) -> String? {
        let t = SpokenForms.digits(said)
        guard !noOrder.matches(t), let g = rare.groups(t), let said = g[0], reminds.matches(t) || orders(t) else { return nil }
        let before = t.range(of: said).map { String(t[..<$0.lowerBound]) } ?? ""
        if aside.matches(before) || loose.matches(said), TimeResolver(timeZone: .current).extract(from: before).whenText != nil { return nil }
        if loose.matches(said), inMatter.matches(before) { return nil }
        return "I cannot repeat a reminder \(said.prefix(1).lowercased() + said.dropFirst()), so nothing is set. I can do every day, weekdays, every week or every month, or once if you give me the date."
    }

    func route(_ raw: String) async -> RoutedReply? {
        guard raw.count <= 200, TurnWiring.rituals(on: runtime)?.isWaiting != true else { return nil }
        let t = Self.lead.removing(from: SpokenForms.plain(raw).text), now = runtime.clock.now(), zone = runtime.options.timeZone
        if !HealthCue.matches(raw), let line = Self.cannotRepeat(t) { return RoutedReply(lines: [line]) }
        if Self.decisions.matches(t) { return await LocalBackend.logRouter(of: runtime.routers)?.route("open decisions") ?? RoutedReply(lines: ["No open decisions."]) }
        let asksLeft = Self.left.matches(t), what = Self.which.groups(t)?.dropFirst().compactMap { $0 }.first?.lowercased()
        if asksLeft || what != nil {
            let rings = ((try? await runtime.store.openTasks()) ?? []).filter { $0.kind == .alarm && $0.due != nil }.sorted { $0.due! < $1.due! }
            let timers = rings.filter { Self.timerSaid.matches($0.title) }
            if asksLeft {
                // "How much time is left" may be about anything, unless a timer runs.
                guard Self.timerSaid.matches(t) || !timers.isEmpty else { return nil }
                let running = timers.filter { $0.due! > now }
                guard !running.isEmpty else { return RoutedReply(lines: ["No timer is running."]) }
                return RoutedReply(lines: [running.map { (running.count == 1 && $0.title == "Timer" ? "" : "\"\($0.title)\": ") + Self.length($0.due!.timeIntervalSince(now)) + " left" }.joined(separator: "; ") + "."], about: running)
            }
            let ofTimers = what!.hasPrefix("timer"), some = ofTimers ? timers : rings.filter { !Self.timerSaid.matches($0.title) }
            guard !some.isEmpty else { return RoutedReply(lines: [ofTimers ? "No timer is running." : "No alarm is set."]) }
            return RoutedReply(lines: [some.map { "\"\($0.title)\", \(Voice.describe($0.due!, now: now, timeZone: zone))" }.joined(separator: "; ") + "."], about: some)
        }
        if let r = await day(t, now) { return r }
        if let r = await later(t, now) { return r }
        if let r = await odd(t, raw) { return r }
        if let r = await contact(t) { return r }
        let rules = FallbackParser(resolver: TimeResolver(timeZone: zone))
        // "Stretch every hour" is a reminder; "my tablets every eight hours" stays with the health rules.
        guard rules.isTimer(raw) || rules.repeatsWithinDay(raw) && HealthClauses.split(raw) == nil && !HealthClauses.isUnclear(raw), !Self.body.matches(t) else { return nil }
        // The list itself would ask the model, which has no word for "every hour".
        var r: Reply
        // "Every two hours till 8 pm": that hour is the end, and was taken for the beginning.
        let end = Self.until.groups(raw)?[1], whole = end == nil ? raw : Self.until.removing(from: raw)
        if !rules.isTimer(raw), let i = rules.parse(whole, now: now).first, let title = i.title.map({ Rx(#" (?:starting|beginning|from)$"#).removing(from: $0) }) {
            let first = i.when.flatMap { $0.text }.flatMap { rules.resolver.resolve($0, now: now)?.date }
            r = await runtime.pipeline.addTask(title, due: first, dueText: i.when?.text, by: false, repeats: i.recurrence, words: whole)
            if let end, r.outcomes.contains(where: { $0.task != nil }) { r.outcomes.append(Outcome(kind: .chat, line: "I cannot end it at \(end) by myself, so delete it then.")) }
        } else { r = await runtime.pipeline.handle(utterance: raw) }
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        var x = RoutedReply(lines: r.lines, asksBack: r.outcomes.last?.kind == .askWhich); x.outcomes = r.outcomes; return x
    }
    private static let until = Rx(#"(?i)[, ]+(?:till|until|til|up ?to) ((?:\d{1,2}(?::\d\d)?(?: ?[ap]\.?m\b\.?)?|noon|midnight|(?:the )?(?:evening|night)|bed ?time|tonight)(?: (?:today|tonight|in the (?:evening|afternoon|morning)|at night))?)(?=$|[ ,.!])"#)
    static func length(_ s: TimeInterval) -> String {
        let all = Int(s.rounded()), h = all / 3600, m = all % 3600 / 60, sec = all % 60
        func n(_ x: Int, _ w: String) -> String? { x == 0 ? nil : "\(x) \(w)\(x == 1 ? "" : "s")" }
        return [n(h, "hour"), n(m, "minute"), h == 0 && m < 5 ? n(sec, "second") : nil].compactMap { $0 }.joined(separator: " ").nonEmpty ?? "less than a minute"
    }
}
private extension String { var nonEmpty: String? { isEmpty ? nil : self } }
