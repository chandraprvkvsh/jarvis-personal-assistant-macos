import Foundation
import ConsoleCore
import JarvisAdvisor
import JarvisBrain
import JarvisCore
import JarvisGuard
import JarvisLLM
import JarvisScheduler
import JarvisServices
import JarvisSuite
import JarvisTrace
import KitAdvice

public final class ServicesRouter: UtteranceRouter, @unchecked Sendable {
    static let linksOff = "The links to your other apps are switched off, so I did not ask."
    static func closed(_ k: ServiceKind) -> String { "\(k.name) is not running on this Mac, so I could not ask it. Nothing was sent." }
    static func silent(_ k: ServiceKind) -> String { "\(k.name) is running but gave me no answer. Please try again in a moment." }
    static func wait(_ k: ServiceKind) -> String { k == .wellbeing ? "Let me think about that for a moment." : "One moment." }
    /// Its own switch, and off with every other app.
    var allowed: Bool { let s = switches(); return s.services && s.siblingsEnabled }
    /// Beside an answer the hand-over is no news: it is shown under the answer and not said.
    static let hasIt = "Vitalis has it too, for your OK.", hasNot = "I could not reach Vitalis, so nothing is kept there."
    static let starting = "I am starting it now. Please ask me again in a minute."
    /// Seconds without a sign of the service before the user hears that it takes a moment.
    static let patience: TimeInterval = 0.5
    static let aloud = 5, holdFor: TimeInterval = 120

    let runtime: Runtime, door: PlanDoor, services: (any PersonalServices)?, switches: @Sendable () -> SuiteSwitches
    private let picker: (any ServicePicking)?
    /// Hands words to Vitalis. Set by the turn wiring.
    var vitalis: @Sendable (String) async -> RoutedReply = { _ in RoutedReply(lines: [SuiteRouter.unreachable], privateInput: true) }
    var vitalisUp: @Sendable () -> Bool = { false }
    /// The app starts a service that was needed and did not answer. True when it does so.
    public var onDown: @Sendable (ServiceKind) -> Bool = { _ in false }
    private var _picked: (turn: Int, raw: String, choice: ServiceChoice?)?
    let thread = TalkThread()
    /// What the last answer about the day named, for "and what's after that".
    let focus = DayFocusKeeper()
    /// Shows the longer answer of Wellbeing when it is ready, after the short one was said. nil: nobody could show it, so it is not asked for.
    var onLater: (@Sendable (String) async -> Void)?
    private var _later: Task<Void, Never>?
    /// The next sentence of the user, whatever it is, comes before a longer answer to the last one.
    func stopLater() { lock.withLock { let t = _later; _later = nil; return t }?.cancel() }
    func keep(later t: Task<Void, Never>) { lock.withLock { _later = t } }
    /// Wellbeing's last text held thoughts about how to answer. They would be read again in the same conversation, so the next question begins a new one.
    private var _soiled = false
    var soiled: Bool { get { lock.withLock { _soiled } } set { lock.withLock { _soiled = newValue } } }
    func forgetPlan() { lock.withLock { _plan = nil } }
    private var _toldDown: Int?, _note: String?
    /// Momentum's last answer about the day.
    private var _plan: MomentumDay?
    private var _newGoals: [String] = []
    var newGoals: [String] { lock.withLock { _newGoals } }
    private struct Held { let goal: GoalProposal, line: String, channel: TurnChannel, until: Date }
    private let lock = NSLock()
    /// `_missed`: why "that" is not the entry in `_kept` any more, after a later one failed.
    private var _held: Held?, _kept: String?, _missed: String?
    /// "Save that in Wellbeing": the sentence points at words and has none of its own.
    private static let pointer = try! NSRegularExpression(pattern: #"^(?:all (?:of )?)?(?:that|this|it|them|these|those)(?: (?:one|too|as well|also))?$"#, options: [.caseInsensitive])
    static func pointsOnly(_ t: String) -> Bool { pointer.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil }
    static let notKept = "The last thing was not kept, so I deleted nothing. Older entries can be deleted in Wellbeing."
    static let unlockForMomentum = "Please unlock the screen and ask me again. I put nothing in Momentum."
    static let missed = "I cannot say whether the last thing was kept, so I deleted nothing. Please check in Wellbeing."

    init(runtime: Runtime, door: PlanDoor, services: (any PersonalServices)?, picker: (any ServicePicking)? = nil, switches: (@Sendable () -> SuiteSwitches)? = nil) {
        self.runtime = runtime; self.door = door; self.services = services; self.picker = picker
        let path = SuiteWiring.switchesPath(on: runtime)
        self.switches = switches ?? { SuiteSwitches.load(path: path) }
    }

    public func route(_ raw: String) async -> RoutedReply? {
        guard let services else {
            // Without this it would become a reminder with "Momentum" in its name.
            if case .record(.momentum, _)? = ServiceAsk.parse(raw), !Self.medical(raw) { return down(.momentum) }
            return nil
        }
        if let held = lock.withLock({ () -> Held? in defer { _held = nil }; return _held }), let r = await answer(raw, held, services) { return r }
        stopLater()
        // Known by their whole wording, so nothing said before can be meant.
        if let r = await wholeDay(raw) { return r }
        if let r = await dayMore(raw) { return r }
        if let r = await addsGoal(GoalWords.plain(raw)) { return r }
        if let r = await goesOn(raw) { return r }
        if let r = await stored(raw, services) { return r }
        if let r = await looksAtAll(raw) { return r }
        // An evening is more than the first tasks at work: the model words it from everything. Without it the lines below are said as before.
        if ServiceAsk.day(raw) == nil, DayAdviceCue.matches(raw), Self.partOfDay.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil, !SplitTurn.isRest, let r = await TurnWiring.brain(on: runtime)?.overview(raw) { return r }
        if let r = await day(raw, services) { return r }
        if let r = await inMomentum(raw, services) { return r }
        if Self.medical(raw) { return await othersHealth(raw) }
        guard let ask = ServiceAsk.parse(raw) else {
            if !SplitTurn.isRest, ServiceAsk.needsCare(raw) || ServiceAsk.lapsed(raw), await isNoOrder(raw), await mayAsk() { return await advise(.wellbeing, raw) ?? down(.wellbeing) }
            return await unsure(raw)
        }
        var named = true
        if case .advice(_, _, false) = ask {
            named = false
            if DayAdviceCue.matches(raw) { return nil }
            if case .web? = OwnerAsks.parse(raw) { return nil }
        }
        let state = await door.state()
        guard TurnChannel.current == .typed || state.locked != true else {
            if case .record(.momentum, _) = ask { return RoutedReply(lines: [Self.unlockForMomentum], privateInput: true) }
            return nil
        }
        guard allowed, !state.killSwitch else { return named ? RoutedReply(lines: [Self.linksOff], privateInput: true) : nil }
        // Behind both is a model, and after a safety card none is asked for a while.
        if TurnWiring.safety(on: runtime)?.keepsFromModel == true {
            switch ask { case .advice, .record(.momentum, _): return RoutedReply(lines: [BrainExcuse.quiet], privateInput: true); default: break }
        }
        if case .record(let k, let t) = ask, Self.pointsOnly(t) {
            return RoutedReply(lines: ["Please say the words themselves: \"tell \(k.name) that ...\". Nothing was sent."], privateInput: true)
        }
        switch ask {
        case .advice(let k, let q, _):
            if let r = await advise(k, q) { return r }
            guard !named, k == .momentum else { return down(k) }
            return await withoutIt(q)
        case .record(.wellbeing, let text): return await keep(text, services)
        case .record(.momentum, let text): return await recordGoal(text)
        case .takeBack: return await takeBack(services)
        case .today: return await today(services)
        case .running(let k): return RoutedReply(lines: [await isUp(k) ? "\(k.name) is running." : "\(k.name) is not running on this Mac."])
        }
    }

    /// What the records of all apps answer, whatever else is in the sentence. For the step on health, which comes before this one.
    func fromRecords(_ raw: String) async -> RoutedReply? {
        guard services != nil else { return nil }
        if let r = await wholeDay(raw) { return r }
        return await looksAtAll(raw)
    }
    private func looksAtAll(_ raw: String) async -> RoutedReply? {
        guard !SplitTurn.isRest, isCalm(raw), let ask = Self.wholeLook(raw), await isNoOrder(raw) else { return nil }
        return await TurnWiring.brain(on: runtime)?.overview(ask)
    }

    func down(_ k: ServiceKind) -> RoutedReply { RoutedReply(lines: [Self.closed(k) + (onDown(k) ? " " + Self.starting : "")], privateInput: true) }

    // MARK: the day's work

    /// "What should I do today", "am I on track": Momentum's tasks first, then the reminders kept here. No model. nil: Momentum does not answer or has
    /// nothing, and Jarvis answers by itself as before.
    private func day(_ raw: String, _ services: any PersonalServices) async -> RoutedReply? {
        let kind = ServiceAsk.day(raw)
        guard kind != nil || DayAdviceCue.matches(raw), !SplitTurn.isRest, allowed else { return nil }
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return nil }
        guard let m = await Self.within(2, { try await services.dayMomentum() }) else {
            _ = onDown(.momentum)
            if let r = await ownDay(kind) { return r }
            await tellDown()
            guard case .due(let which, _)? = kind else { return nil }
            return DayList.due(which, open: ((try? await runtime.store.openTasks()) ?? []).sorted { ($0.due ?? .distantFuture, $0.createdAt) < ($1.due ?? .distantFuture, $1.createdAt) }, now: runtime.clock.now(), zone: runtime.options.timeZone)
        }
        lock.withLock { _plan = m }
        let own = await runtime.daySummary(), words = WorkWords(m: m, now: own.now, zone: runtime.options.timeZone), doneThere = (m.done ?? []).filter(\.today).map(\.title)
        if case .due(let which, let span)? = kind {
            // The list stays as it is, with its places for "the second one"; Momentum's come before it.
            let there = m.allOpen.filter { words.days($0.due).map(span.contains) ?? false }, open = ((try? await runtime.store.openTasks()) ?? []).sorted { ($0.due ?? .distantFuture, $0.createdAt) < ($1.due ?? .distantFuture, $1.createdAt) }
            guard var r = DayList.due(which, open: open, now: own.now, zone: runtime.options.timeZone) else { return nil }
            if there.isEmpty { return r }
            let line = "In Momentum: \(WorkWords.some(there.map(words.line)))."
            // "Nothing is due" would be wrong now.
            if r.listed.isEmpty { r = RoutedReply(lines: [line]) } else { r.lines.insert(line, at: 0); r.outcomes.insert(Outcome(kind: .chat, line: line), at: 0) }
            r.privateInput = true
            return r
        }
        switch kind {
        case .goals?: break
        case .pending?: guard !m.allOpen.isEmpty else { return nil }
        case .week?: break
        default: guard !m.isEmpty || kind == .done && !doneThere.isEmpty else { return nil }
        }
        func named(_ l: [DayItem]) -> String { l.prefix(2).map(\.title).joined(separator: ", and ") }
        var lines: [String] = []
        switch kind {
        case .done?:
            let done = own.doneToday.map(\.title) + doneThere
            lines.append(done.isEmpty ? "Nothing is ticked off here today." : "Done today: \(WorkWords.some(done, ", ")).")
            if !m.items.isEmpty { lines.append("Still open in Momentum: \(m.items.prefix(2).map(\.title).joined(separator: ", and ")).") }
        case .track?:
            // Its notices are about what was put off again and again. What is past its date is late without one.
            let late = m.allOpen.filter { (words.days($0.due) ?? 0) < 0 }
            if !late.isEmpty { lines.append("In Momentum: \(WorkWords.some(late.map(words.line))).") }
            if !m.notices.isEmpty { lines.append("Momentum sees this: " + m.notices.prefix(2).map(Self.ended).joined(separator: " ")) } else if late.isEmpty { lines.append("Momentum sees nothing slipping.") }
            if let f = m.items.first { lines.append("Next there is \(f.title).") } else if let g = m.goals.first { lines.append("Your goal \"\(g)\" has no open step. Give it one.") }
        case .due?: break
        case .goals?:
            // The day has only the first few goals. The records have all, so one that was just added is among them.
            let all = await Self.within(2, { try await services.recordsMomentum().goals.map(\.title) }) ?? [], new = newGoals
            lines = words.goals(all: all, new: new) { runtime.mayRead?($0) == true } + m.notices.prefix(1).map(Self.ended)
        case .week?: lines = words.week(own); if lines.isEmpty { lines = ["Nothing is open in Momentum or on your list, so the week is free. Tell me what you want to get done."] }
        case .pending?: lines = words.pending(own)
        case nil:
            if let f = m.items.first {
                lines.append("Start with \(f.title)\(f.why.first.map { ", " + $0.prefix(1).lowercased() + $0.dropFirst() } ?? "").")
                if m.items.count > 1 { lines.append("After that, \(m.items[1...].prefix(2).map(\.title).joined(separator: ", then ")).") }
            } else if let g = m.goals.first { lines.append("Momentum has no open task, but your goal \"\(g)\" waits for a first step.") }
            if let n = m.notices.first, m.items.count < 3 { lines.append(Self.ended(n)) }
        }
        let whole = kind == .week || kind == .pending || kind == .goals
        if !whole, !own.overdue.isEmpty { lines.append("\(own.overdue.count) reminder\(own.overdue.count == 1 ? " is" : "s are") overdue: \(named(own.overdue)).") }
        if !whole, kind != .done, let t = own.today.first, let d = t.due { lines.append("And \(t.title), \(Voice.describe(d, now: own.now, timeZone: runtime.options.timeZone)).") }
        var facts: [String] = []
        for (i, t) in m.items.prefix(5).enumerated() { facts.append("Task \(i + 1): \(t.title)" + (t.why.isEmpty ? "" : " (\(t.why.joined(separator: "; ")))")) }
        for t in m.allOpen.prefix(10) where !m.items.contains(where: { $0.title == t.title }) { facts.append("Open task: \(words.line(t))") }
        for t in (m.done ?? []).prefix(5) { facts.append("Finished in the last seven days: \(t.title)") }
        facts += m.notices.prefix(3)
        for g in m.goals.prefix(5) { facts.append("Goal: \(g)") }
        for t in own.overdue.prefix(3) where runtime.mayRead?(t.title) == true { facts.append("Overdue reminder: \(t.title)") }
        for t in own.today.prefix(3) where runtime.mayRead?(t.title) == true { facts.append("Reminder today: \(t.title)") }
        thread.note(.init(about: .day, question: raw, answer: lines.joined(separator: " "), facts: facts.joined(separator: "\n"), at: runtime.clock.now()))
        return RoutedReply(lines: lines, privateInput: true)
    }
    /// The same questions while Momentum does not run: what the reminders say, by code. A model with nothing to go by only says that it knows nothing.
    private func ownDay(_ kind: ServiceAsk.Day?) async -> RoutedReply? {
        let own = await runtime.daySummary(), words = WorkWords(m: MomentumDay(), now: own.now, zone: runtime.options.timeZone)
        var lines: [String]
        switch kind {
        case .goals?: return RoutedReply(lines: [Self.goalsAway], privateInput: true)
        case .week?: lines = words.week(own); if lines.isEmpty { lines = ["Nothing is on your list for the next seven days."] }
        case .pending?: lines = Array(words.pending(own).dropFirst()); if lines.isEmpty { lines = ["No reminder is open."] }
        case .track?:
            lines = own.overdue.isEmpty ? ["No reminder is overdue."] : ["Late in your reminders: \(WorkWords.some(own.overdue.map(\.title)))."]
            if let t = own.today.first, let d = t.due { lines.append("Next is \(t.title), \(Voice.describe(d, now: own.now, timeZone: runtime.options.timeZone)).") }
        default: return nil
        }
        thread.note(.init(about: .day, question: kind == .week ? "help me plan my week" : "what is open", answer: lines.joined(separator: " "), facts: lines.joined(separator: "\n"), at: runtime.clock.now()))
        return RoutedReply(lines: [Self.withoutMomentum] + lines, privateInput: true)
    }
    static let goalsAway = "Momentum is not running, and it keeps your goals, so I cannot say how they stand."
    static let withoutMomentum = "Momentum is not running, so this is from your reminders alone."
    static let adviceWithoutMomentum = "Momentum is not running, so this answer is my own."
    /// Every time, because each such answer lacks what Momentum knows. Said before the answer, which comes from other code: at a door that speaks at
    /// once it goes out here, elsewhere `takeNote` puts it in front.
    func tellDown(_ line: String = ServicesRouter.withoutMomentum) async {
        // Two places may ask in one turn.
        let turn = runtime.turns
        guard lock.withLock({ () -> Bool in defer { _toldDown = turn }; return _toldDown != turn }) else { return }
        guard let release = AdviceTurn.current?.release else { return lock.withLock { _note = line } }
        // It is no line of the reply that follows, so it does not count as one.
        if await release(line) { TurnReport.current?.handed -= 1 }
    }
    /// Advice on work that Jarvis now gives by itself. It was perhaps not asked for another reason, and then this is not said.
    private func withoutIt(_ q: String) async -> RoutedReply? {
        guard allowed, !Self.medical(q), !(await isUp(.momentum)) else { return nil }
        _ = onDown(.momentum)
        // The model that talks, without the user's data, gives better advice on this than the one that looks for it in empty lists. It is not for a
        // question about the day: there the reminders count.
        if !DayAdviceCue.matches(q), ServiceAsk.day(q) == nil, let r = await ownAnswer(q, note: Self.adviceWithoutMomentum) { return r }
        await tellDown(Self.adviceWithoutMomentum); return nil
    }
    var saidWithoutMomentum: Bool { let turn = runtime.turns; return lock.withLock { _toldDown == turn } }
    func takeNote() -> String? { lock.withLock { defer { _note = nil }; return _note } }
    private static func ended(_ s: String) -> String { s.hasSuffix(".") || s.hasSuffix("!") || s.hasSuffix("?") ? s : s + "." }
    /// nil when it failed or took longer.
    static func within<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async -> T? {
        await withTaskGroup(of: T?.self) { g in
            g.addTask { try? await work() }
            g.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); return nil }
            defer { g.cancelAll() }
            return await g.next() ?? nil
        }
    }

    /// Whether it is over by then. It goes on either way.
    static func ends<T: Sendable>(_ t: Task<T, Never>, within seconds: TimeInterval) async -> Bool {
        let done = AsyncStream<Bool> { out in
            Task { _ = await t.value; out.yield(true); out.finish() }
            Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); out.yield(false); out.finish() }
        }
        return await done.first { _ in true } ?? false
    }

    // MARK: sentences no list knows

    func mayAsk() async -> Bool {
        let state = await door.state()
        return allowed && !state.killSwitch && (TurnChannel.current == .typed || state.locked != true) && TurnWiring.safety(on: runtime)?.keepsFromModel != true
    }
    /// An order, a question to the list or an answer to somebody's question is never put to the model that picks.
    private func isNoOrder(_ raw: String) async -> Bool {
        let now = runtime.clock.now(), ops = FallbackParser(resolver: TimeResolver(timeZone: runtime.options.timeZone)).parse(raw, now: now).map(\.op)
        if !ops.allSatisfy({ $0 == .chat }) || DashboardCommand.parse(raw) != nil || SuiteRouter.isOwnQuestion(raw) || OwnerAsks.parse(raw) != nil || MemoryPolicy.looksSecret(raw) { return false }
        if let l = runtime.replyHistory().last, now.timeIntervalSince(l.at) < 120, l.reply.lines.last?.hasSuffix("?") == true || l.reply.outcomes.last?.kind == .askWhich, AnswerFit.fits(raw, to: l.reply.lines.last ?? "", zone: runtime.options.timeZone) { return false }
        return ListTalk.about(raw, (try? await runtime.store.openTasks()) ?? []) == nil
    }
    /// "Why", "tell me more", "it has been going on for two years", "yes, please": it goes on with what was said last here. nil: it does not.
    private func goesOn(_ raw: String) async -> RoutedReply? {
        let now = runtime.clock.now()
        guard !SplitTurn.isRest, let last = thread.recent(now: now, turn: runtime.turns).last, DashboardCommand.parse(raw) == nil, OwnerAsks.parse(raw) == nil, !MemoryPolicy.looksSecret(raw), !SuiteRouter.isOwnQuestion(raw) else { return nil }
        // Research came in after the talk, and is what "that one" means.
        if TurnWiring.brain(on: runtime)?.talkOfResearch.isNewest(turn: runtime.turns) == true { return nil }
        let asks = ServiceAsk.goesOn(raw)
        if !asks {
            guard last.about == .life, !Self.medical(raw), ServiceAsk.parse(raw) == nil, ServiceAsk.day(raw) == nil else { return nil }
            let ops = FallbackParser(resolver: TimeResolver(timeZone: runtime.options.timeZone)).parse(raw, now: now).map(\.op), words = raw.split(separator: " ").count, text = NSRange(raw.startIndex..., in: raw)
            let yes = ops == [.confirm] && last.answer.hasSuffix("?")
            // "No, six hours" corrects what was written down, and that is somebody else's.
            guard yes || (ops.allSatisfy { $0 == .chat || $0 == .deny } || !Asked.plainly(raw) && Self.states.firstMatch(in: raw, range: text) != nil) && words > 2 && Self.aboutUs.firstMatch(in: raw, range: text) != nil && Self.corrects.firstMatch(in: raw, range: text) == nil,
                  Self.askedOutside.firstMatch(in: raw, range: text) == nil else { return nil }
        }
        guard await mayAsk() else { return nil }
        if last.about == .life {
            // Every exchange still in the talk counts: what goes on with it carries them along.
            let isHealth = thread.recent(now: now, turn: runtime.turns).contains(where: \.isHealth)
            guard !isHealth || coachesHealth else { return RoutedReply(lines: [Self.healthStays], privateInput: true) }
            return await advise(.wellbeing, raw, health: isHealth, goOn: true) ?? down(.wellbeing)
        }
        // The reason for the first task is known, so no model has to word it: asked, it said "the only one due today" of one of two.
        if last.about == .day, Self.asksWhy.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil, let why = lock.withLock({ _plan }).flatMap(Self.reason) {
            thread.note(.init(about: .day, question: raw, answer: why, facts: last.facts, at: now))
            return RoutedReply(lines: [why], privateInput: true)
        }
        return last.about == .talk ? await ownAnswer(raw, plain: true, note: nil) : await ownAnswer(raw, facts: last.facts)
    }
    /// Why Momentum's first task is the first one, in its own reasons.
    static func reason(_ m: MomentumDay) -> String? {
        guard let f = m.items.first else { return nil }
        func small(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }
        guard !f.why.isEmpty else { return "Momentum puts \(f.title) first and gives no reason for it." }
        var out = ["Because of this: \(f.why.map(small).joined(separator: ", and "))."]
        let words = OwnerWords.stems(f.title)
        if let g = m.goals.first(where: { OwnerWords.stems($0).intersection(words).count >= 2 }) { out.append("It also belongs to your goal \"\(g)\".") }
        if let same = m.items.dropFirst().first(where: { $0.why == f.why }) { out.append("The same holds for \(same.title), so do that one next.") }
        return out.joined(separator: " ")
    }
    private static let asksWhy = try! NSRegularExpression(pattern: #"\bwhy\b|\bkyu+n?\b"#, options: [.caseInsensitive])
    /// "I have about 8000 rupees left and 12 days to go": the rules hear a task in it. "I have to pay" is one.
    private static let states = try! NSRegularExpression(pattern: #"^(?:and |but |well )?(?:i|we)(?:'ve|’ve)? (?:only |just |still )*(?:have|had|got|owe|earn|make) (?!to\b)(?!.*\b(?:tomorrow|tonight|remind|meeting|appointment|call|at \d|on (?:mon|tues|wednes|thurs|fri|satur|sun)day)\b)"#, options: [.caseInsensitive])
    private static let corrects = try! NSRegularExpression(pattern: #"^(?:no|sorry|actually|wait|i meant)\b.*\d|^(?:sorry|actually|wait)[, ]+(?:make|change|set|it was|i meant)\b|^i meant\b"#, options: [.caseInsensitive])
    private static let aboutUs = try! NSRegularExpression(pattern: #"\b(?:i|i'm|i've|i’m|i’ve|my|me|we|we're|our|us|it|it's|it’s|she|he|they|both|maybe)\b"#, options: [.caseInsensitive])
    /// About the world, the list or the clock.
    private static let askedOutside = try! NSRegularExpression(pattern: #"^(?:what(?:'s|’s| is| are| time| day)|who|when|where|which|how (?:much|many|long|far|old)|is it|will it|play|open|show|read|call|send|set|tell me (?:the|about))\b"#, options: [.caseInsensitive])
    private func unsure(_ raw: String) async -> RoutedReply? {
        guard let picker, !SplitTurn.isRest, switches().brain, ServiceAsk.mayBePersonal(raw), await isNoOrder(raw), await mayAsk() else { return nil }
        let c = AdviceDesk.Consent(dataDir: runtime.options.dataDir, modelURL: runtime.modelURL)
        // Nobody knows yet what the sentence is about, so it takes the consent for all of it.
        guard c.live.current != nil, ["general", "health", "relationship", "finance"].allSatisfy(c.store.allowed) else { return nil }
        let turn = runtime.turns
        let choice: ServiceChoice?
        // Two places ask in one turn.
        if let p = lock.withLock({ _picked }), p.turn == turn, p.raw == raw { choice = p.choice } else {
            let asked = Task { await Self.within(ModelPicker.limit + 0.1) { await picker.pick(raw) } ?? nil }
            if let release = AdviceTurn.current?.release, await !Self.ends(asked, within: 1) { _ = await release(Self.wait(.momentum)) }
            choice = await asked.value
            lock.withLock { _picked = (turn, raw, choice) }
        }
        switch choice {
        case .momentum: if let r = await advise(.momentum, raw) { return r }; return await withoutIt(raw)
        case .wellbeing: return await advise(.wellbeing, raw)
        case .both where switches().wellbeingHealth: return await answer(raw, ready: vitalisUp()) { [vitalis] in await vitalis(raw) }
        case .vitalis where switches().healthRouting, .both where switches().healthRouting: return await vitalis(raw)
        default: return nil
        }
    }

    /// Health wording beyond mood and strain. Those few words are what people ask a coach about; with anything else beside them the sentence is health.
    static func medical(_ raw: String) -> Bool {
        MedicalEmergency.check(raw) != .none || CrisisCue.matches(raw) || CueText.variants(raw).contains { HealthClauses.matches(strain.stringByReplacingMatches(in: $0, range: NSRange($0.startIndex..., in: $0), withTemplate: "that")) }
    }
    private static let strain = try! NSRegularExpression(pattern: #"\b(?:(?:feel(?:ing)?|being|getting|i am|i'm|am i|do i feel|so|too|less|more|very|always) )*(?:anxious|anxiety|stress(?:ed|ful)?(?: out)?|overwhelm(?:ed|ing)?|lonely|loneliness|angry|anger|upset|nervous|worried|sad|jealous|guilty|(?:really |all |quite |completely |totally )?(?:alone|empty|numb|lost|homesick|heartbroken|ashamed)|(?:completely |totally )?burnt out|self[- ]esteem|grief|grieving|burn(?:ed|t|ing)?[- ]?out|happier|happy|calmer|calm|insecure|unmotivated|eating me (?:up|alive)|eating away at me|(?:nobody|no one|no-one|anyone|someone|somebody) to (?:(?:have|eat|share|cook|get|go for) )?(?:a |my )?(?:breakfast|lunch|dinners?|meals?|coffee|food|eat|cook)(?: (?:with|for))?|eat(?:ing)? (?:(?:breakfast|lunch|dinner|every meal|my meals) )?(?:alone|by myself|on my own))\b"#, options: [.caseInsensitive])

    private func isUp(_ k: ServiceKind) async -> Bool { (try? await services?.health(k)) != nil }

    /// Health and relationship consent is bound to one host. It covers a service only when that service's model runs on the same one.
    /// `known`: what the service has just said about itself, so that it is not asked twice before the first word.
    private func mayUseStored(_ k: ServiceKind, known: ServiceHealth? = nil) async -> Bool {
        let c = AdviceDesk.Consent(dataDir: runtime.options.dataDir, modelURL: runtime.modelURL)
        guard let host = c.live.current, ["general", "health", "relationship"].allSatisfy(c.store.allowed) else { return false }
        var health = known
        if health == nil { health = try? await services?.health(k) }
        guard let h = health else { return false }
        return LLMHost.hostID(for: h.modelOrigin)?.id == host
    }

    /// The service heard a crisis the rules here did not. Its card counts like any other.
    private func card() -> RoutedReply {
        TurnWiring.safety(on: runtime)?.noteCard(emergency: false, crisis: true)
        return RoutedReply(lines: SafetyRouter.cardLines(region: AdviceCrisis.unsetRegion), privateInput: true)
    }

    // MARK: advice

    /// One more line for the end, when it is ready. `.instead`: nothing else counts now.
    enum Closing: Sendable { case line(String), instead(String) }
    /// nil: the service does not run and nothing was said. `spoken`: what the model that leads has said in this turn already.
    /// `health`: the question is about the user's body and may go to Wellbeing.
    func advise(_ k: ServiceKind, _ question: String, spoken before: [String] = [], health isHealth: Bool = false, goOn: Bool = false, closing: (@Sendable () async -> Closing)? = nil) async -> RoutedReply? {
        guard let services, allowed, !(isHealth && k == .wellbeing) || coachesHealth, isHealth && k == .wellbeing || !Self.medical(question) else { return nil }
        let goOn = goOn && !soiled
        let turn = AdviceTurn.current, release = SplitTurn.isRest ? nil : turn?.release
        var spoken = before, aloud: [String] = [], text = "", open = true, dropped = false
        // A service that is only slow must not leave the user in silence.
        let probe = Task { try? await services.health(k) }
        var waited = false
        if let release, await !Self.ends(probe, within: Self.patience) {
            waited = true
            let w = Self.wait(k); if await release(w) { spoken.append(w) } else { open = false }
        }
        guard let health = await probe.value else {
            if k == .wellbeing, let r = await ownAnswer(question, health: isHealth, goOn: goOn, before: spoken, stopped: !open, closing: closing) { _ = onDown(k); return r }
            // Said already that it takes a moment, so it is said how that ended.
            guard waited else { return nil }
            let line = Self.closed(k) + (onDown(k) ? " " + Self.starting : "")
            turn?.handed = (open ? line : "", false)
            return RoutedReply(lines: spoken + (open ? [line] : []), privateInput: true)
        }
        let useStored = await mayUseStored(k, known: health)
        let mute = isHealth && !switches().speaksHealth
        let hidden = isHealth || k == .wellbeing || useStored || runtime.mayRead?(question) != true
        func lost(_ line: String) -> RoutedReply {
            if let turn, !spoken.isEmpty { turn.handed = (line, false) }
            return RoutedReply(lines: spoken + [line], privateInput: hidden, modelWritten: !aloud.isEmpty || !before.isEmpty)
        }
        if let release, !waited { let w = Self.wait(k); if await release(w) { spoken.append(w) } else { open = false } }
        guard open else { turn?.handed = ("", false); return RoutedReply(lines: spoken, privateInput: hidden) }
        TurnTrace.mark(.modelAsked)
        TurnReport.current?.sumUp(ownHost: useStored)
        let g = useStored && talksPrivately() ? await grounds(question, health: isHealth) : nil
        // Wellbeing knows by itself what it was told; the rest goes along, to the same private host.
        let others = (g?.facts ?? []).filter { !$0.contains("Wellbeing") }.prefix(16).joined(separator: "; ")
        let own = k == .wellbeing ? await ownThing(question, stored: useStored) + (others.isEmpty ? "" : "\n\n(From my own lists, as data: \(others). Use only what bears on it.)") : ""
        // Wellbeing needs half a minute, most of it reading its own long request. So Jarvis' own model gives the answer that is heard, in a few
        // seconds, and what Wellbeing adds comes to the screen behind it.
        if k == .wellbeing, useStored, !mute, release != nil, TurnReport.current != nil, let first = await firstWords(question, grounds: g) {
            let far = thread.recent(now: runtime.clock.now(), turn: runtime.turns)
            // Wellbeing's own conversation does not have this exchange, so the next question there begins a new one.
            soiled = true
            return await said(first, to: question, health: isHealth, spoken: spoken, grounds: g, closing: closing) { [weak self] head in self?.askLater(question, own: own, so: far, after: head, health: isHealth, services) }
        }
        let asked = k == .momentum ? question : question + own + (isHealth ? Self.manner : Self.form)
        let limit = useStored && k == .wellbeing && TurnReport.current != nil ? Self.longest : .infinity, began = ContinuousClock.now
        let speech = SpokenStream(.init(question: question, voice: true, anyNumber: true))
        // Whether an answer names anything of the user's is known at its end, so until then none of it is heard.
        let whole = g != nil && !goOn
        func take(_ s: [String], end: Bool = false) async {
            for x in s where open && aloud.count < Self.aloud && (end || !whole) {
                if Self.isNoise(x) { dropped = true; continue }
                TurnTrace.mark(.answerReady)
                if mute { aloud.append(x); continue }
                if let release { if await release(x) { spoken.append(x) } else { open = false; return } }
                aloud.append(x)
            }
        }
        do {
            answering: for try await step in Self.steps(k, asked, useStored, goOn, services, still: Self.still, limit: limit - Double((ContinuousClock.now - began).components.seconds)) {
                switch step {
                case .crisis: return card()
                case .still(let line):
                    // Half a minute without a word is taken for a failure.
                    guard aloud.isEmpty, let release else { continue }
                    if await release(line) { spoken.append(line) } else { open = false; break answering }
                case .text(let d):
                    TurnTrace.mark(.firstText); text += d
                    await take(speech.feed(d))
                    if case .blocked = speech.state { break answering }
                    if !open { break answering }
                }
            }
        } catch {
            switch await closing?() {
            case .instead(let line): return lost(line)
            case .line(let line): return lost(Self.silent(k) + " " + line)
            case nil: return lost(Self.silent(k))
            }
        }
        // A thought about the answer is no answer; it may hold back all of it.
        if k == .wellbeing { soiled = !text.isEmpty && Reasoning.strip(text) != text.trimmingCharacters(in: .whitespacesAndNewlines) }
        if speech.state == .streaming { await take(speech.finish()) }
        if !open { turn?.handed = ("", false); return RoutedReply(lines: spoken, privateInput: hidden, modelWritten: true) }      // the user stopped it
        var blocked = false; if case .blocked = speech.state { blocked = true }
        var shown = Self.once(Self.plain(ClaimLint.clean(Reasoning.strip(text) ?? ""))), held = speech.state == .held ? speech.rest() : []
        // A claim taken out of words to say to somebody leaves half a quotation.
        let halved = k == .wellbeing && shown.contains(ClaimLint.line) && text.contains { "\"“”".contains($0) }
        if Self.sentences(shown).contains(where: Self.isNoise) { shown = Self.sentences(shown).filter { !Self.isNoise($0) }.joined(separator: " ") }
        // The places in the spoken answer that the noise took.
        if dropped, speech.state == .full { held = Array(Self.sentences(shown).filter { x in !aloud.contains { x.contains($0.dropLast()) } }.prefix(4 - min(4, aloud.count))) }
        var stopped = blocked
        if !stopped { stopped = await TurnGate.line(shown) != shown }
        // Refused for its wording: written once more, and the new one goes through the same gate. What is refused again is held back whole.
        if stopped, !shown.isEmpty, TurnReport.current?.sumsUp == true, useStored || !hidden,
           let new = await AnswerWording.reworded(shown, question: question, brain: TurnWiring.brain(on: runtime)), await TurnGate.line(new) == new {
            shown = new; stopped = false; aloud = []; held = Array(Self.sentences(new).prefix(Self.aloud))
        }
        let gated = stopped ? ReplyGate.lintRefusal : shown
        guard !gated.isEmpty else { return lost(Self.silent(k)) }
        // General words. The records are here, so the answer that rests on them is given instead, or that there is nothing.
        // Momentum is still asked first, because it hears a crisis that the rules here did not; its words, though, no code checks against the records.
        if whole, !stopped, let g {
            if k == .momentum, let r = await ownAnswer(question, health: isHealth, before: spoken, note: nil, closing: closing), !Grounds.isNone(r.lines.last ?? "") { return r }
            guard g.isNamed(in: shown) else { return await ownAnswer(question, health: isHealth, before: spoken, note: nil, closing: closing) ?? lost("\(Grounds.nothing) \(Grounds.whatHappened)") }
            held = Array(Self.sentences(shown).prefix(Self.aloud))
        }
        var note: String?
        switch await closing?() {
        case .instead(let line): TurnReport.current?.only = line; TurnReport.current?.whole = line; return RoutedReply(lines: lost(line).lines, privateInput: true)
        case .line(let line): note = line
        case nil: break
        }
        let last = halved ? Self.leftOut : nil
        // Terminal and web page: all of it.
        guard let turn else { return RoutedReply(lines: [gated, last, note].compactMap { $0 }, privateInput: hidden, modelWritten: true) }
        TurnReport.current?.whole = [gated, last, note].compactMap { $0 }.joined(separator: "\n")
        // Nothing was heard yet (`SpokenForm` holds the answer until it is whole), so there is no "last part" to ignore.
        if gated != shown, k == .wellbeing, aloud.isEmpty || mute || TurnReport.current?.sumsUp == true {
            TurnReport.current?.whole = [Self.unread, note].compactMap { $0 }.joined(separator: "\n"); TurnReport.current?.only = Self.unread; return lost(Self.unread)
        }
        if gated != shown, TurnReport.current?.sumsUp == true, AnswerWording.isOrdinary(question), !AnswerWording.isMedical(shown) {
            let line = AnswerWording.stopped(false); TurnReport.current?.whole = line; TurnReport.current?.only = line; return lost(line)
        }
        if gated != shown { turn.handed = ("", true); return RoutedReply(lines: [ReplyGate.lintRefusal], privateInput: hidden, modelWritten: true) }
        // A sentence with a word about health waits for the check of the whole answer, and the ones after it with it.
        await take(held, end: true)
        if !open { turn.handed = ("", false); return RoutedReply(lines: spoken, privateInput: hidden, modelWritten: true) }
        if aloud.isEmpty { return lost(Self.onScreen) }
        if mute { let line = [Self.onScreen, last].compactMap { $0 }.joined(separator: " "); TurnReport.current?.only = line; return lost(line) }
        if let last, let report = TurnReport.current, report.sumsUp { report.tail = last } else if let last { if let release { if await release(last) { spoken.append(last) } } else { aloud.append(last) } }
        if !spoken.isEmpty { turn.handed = ("", false) }
        thread.note(.init(about: k == .wellbeing ? .life : .work, question: question, answer: shown, isHealth: isHealth, at: runtime.clock.now()))
        return RoutedReply(lines: spoken.isEmpty ? aloud : spoken, privateInput: hidden, modelWritten: true)
    }
    static let leftOut = "I left out a sentence that sounded as if I had done something. It is in Wellbeing."
    /// Said when the check of the output holds the answer back.
    static let unread = "The safety check held that answer back, so I do not read it out. It is kept in Wellbeing."
    /// Goes along with a question about health. Without it half of the answers name a medicine or a condition, and the check of the output then holds
    /// back all of it.
    static let manner = "\n\n(Rest on what you know about me and name it; when there is nothing, say so and ask one question. Answer with everyday habits and with when to see a doctor. If it can be answered with yes or no, the first word does so. Name no medicine, dose, supplement or diagnosis. Your answer is heard, not read: at most four short sentences, under 55 words, no lists.)"
    static func rest(_ head: String) -> String { "\n\n(They have just heard this first part of your answer: \"\(head)\" Do not repeat it and do not contradict it. Go on with what comes next.)" }
    /// Goes along with every other question to it. Said once and heard once: without this, half of the answers were sympathy and a question.
    static let form = "\n\n(Your answer is heard, not read. Name the fact about me that you rest on, then one concrete thing I can do or say today that follows from it, with the words to use if it is something to say. No general tips: when you know nothing about me that bears on it, say so and ask one question. Never only a question back. At most one question, at the end. Under 55 words in all.)"
    /// Sentences nobody should hear: the model talking to itself, and the lines that replace a false "I have saved that" or a figure.
    static func isNoise(_ s: String) -> Bool { s == ClaimLint.line || s == AnswerChecks.noNumber || Reasoning.isReasoning(s) || talksToItself.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    private static let talksToItself = try! NSRegularExpression(pattern: #"^let me check (?:if|whether|what)\b"#, options: [.caseInsensitive])
    static func sentences(_ s: String) -> [String] {
        s.replacingOccurrences(of: #"(?<=[.!?]|[.!?]["”’)])\s+|\s*\n+\s*"#, with: "\u{1}", options: .regularExpression).split(separator: "\u{1}").map(String.init)
    }
    /// A paragraph that the model wrote twice is there once.
    static func once(_ s: String) -> String {
        let all = sentences(s); var seen: Set<String> = []
        let kept = all.filter { $0.split(separator: " ").count < 4 || seen.insert($0.lowercased()).inserted }
        return kept.count == all.count ? s : kept.joined(separator: " ")
    }
    private enum Step: Sendable { case text(String), crisis, still(String) }
    /// Seconds after which the user is told that it takes too long, and is free to say something else.
    static let longest: TimeInterval = 40
    /// The answer as it comes, with a word in between when it takes long.
    private static func steps(_ k: ServiceKind, _ q: String, _ useStored: Bool, _ goOn: Bool, _ s: any PersonalServices, still: [String], limit: TimeInterval) -> AsyncThrowingStream<Step, Error> {
        AsyncThrowingStream { out in
            let work = Task {
                do {
                    if k == .wellbeing { for try await d in s.askWellbeing(q, useStored: useStored, goOn: goOn) { out.yield(.text(d)) } } else {
                        switch try await s.askMomentum(q, useStored: useStored) { case .crisis: out.yield(.crisis); case .text(let t): out.yield(.text(t)) }
                    }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            let clock = Task { for line in still { try await Task.sleep(nanoseconds: UInt64(stillAfter * 1e9)); out.yield(.still(line)) } }
            let end = Task { guard limit < 3600 else { return }; try await Task.sleep(nanoseconds: UInt64(max(1, limit) * 1e9)); out.finish(throwing: LLMError.timeout) }
            out.onTermination = { _ in work.cancel(); clock.cancel(); end.cancel() }
        }
    }
    static let onScreen = "The answer is on the screen."
    static let still = ["I am still thinking it through.", "Almost there, thank you for waiting."], stillAfter: TimeInterval = 9
    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: #"(?m)^#{1,6}\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\[[KMPCWS]\d+\]"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: keeping something

    private func keep(_ text: String, _ s: any PersonalServices) async -> RoutedReply {
        do {
            let id = try await s.recordWellbeing(text.prefix(1).uppercased() + text.dropFirst())
            lock.withLock { _kept = id; _missed = nil }
            TurnWiring.elsewhere(on: runtime)?.note { [weak self] in await self?.takeBack(s).lines.first ?? Self.silent(.wellbeing) }
            return RoutedReply(lines: ["Kept in Wellbeing. Say \"delete that from Wellbeing\" to take it back."], privateInput: true)
        } catch {
            // "Delete that" must not reach an older entry now.
            let f = error as? ServiceFailure, sent = f != .notRunning && f != .notOurs
            lock.withLock { _kept = nil; _missed = sent ? Self.missed : Self.notKept }
            if sent { TurnWiring.elsewhere(on: runtime)?.note { Self.missed } }
            return RoutedReply(lines: [failed(.wellbeing, error)], privateInput: true)
        }
    }
    private func takeBack(_ s: any PersonalServices) async -> RoutedReply {
        // "Undo" comes here by another way, so what holds for a sentence that names the service is checked again.
        let state = await door.state()
        guard allowed, !state.killSwitch else { return RoutedReply(lines: [Self.linksOff + " Nothing was deleted."]) }
        guard TurnChannel.current == .typed || state.locked != true else { return RoutedReply(lines: ["I only delete that while the screen is unlocked. Nothing was deleted."]) }
        if let line = lock.withLock({ _missed }) { return RoutedReply(lines: [line]) }
        guard let id = lock.withLock({ _kept }) else { return RoutedReply(lines: ["I have not kept anything in Wellbeing since I started. Older entries can be deleted there."]) }
        do { try await s.forgetWellbeing(id); lock.withLock { _kept = nil }; TurnWiring.elsewhere(on: runtime)?.clear(); return RoutedReply(lines: ["Deleted from Wellbeing."]) }
        catch { return RoutedReply(lines: ["I could not delete it, so it may still be in Wellbeing. Please check there."]) }
    }
    private func failed(_ k: ServiceKind, _ e: Error) -> String {
        switch e as? ServiceFailure {
        case .notRunning: "\(k.name) is not running on this Mac. Nothing was kept."
        case .notOurs: "I could not confirm that it is \(k.name) answering, so I sent it nothing."
        // A time-out or a dropped line can come after the service has already written.
        default: "\(k.name) gave no clear answer, so I cannot say whether it was kept. Please check in \(k.name)."
        }
    }

    /// Momentum reads goals and tasks out of the user's words. They become real only with the yes to what was read back.
    func recordGoal(_ text: String) async -> RoutedReply {
        guard allowed else { return RoutedReply(lines: [Self.linksOff]) }
        guard let services else { return RoutedReply(lines: [Self.closed(.momentum)]) }
        guard !Self.medical(text) else { return RoutedReply(lines: ["That sounds like health, so it does not belong in Momentum. Nothing was kept."], privateInput: true) }
        let hidden = runtime.mayRead?(text) != true, settled = GoalDate.settled(text, now: runtime.clock.now(), zone: runtime.options.timeZone)
        do {
            switch try await services.recordMomentum(settled?.text ?? text, useStored: await mayUseStored(.momentum)) {
            case .crisis: return card()
            case .nothing: return RoutedReply(lines: ["Momentum found no goal or task in that. Nothing was kept."], privateInput: hidden)
            case .unread: return RoutedReply(lines: ["Momentum kept your words but could not read a goal from them yet."], privateInput: hidden)
            case .found(let g):
                let waits = g.items.filter { !$0.asks.isEmpty }, ready = g.items.filter { $0.asks.isEmpty }
                let questions = waits.prefix(2).map { "For \"\($0.title)\" it needs to know: \($0.asks)" }.joined(separator: " ")
                guard g.canConfirm else {
                    if waits.isEmpty { return RoutedReply(lines: ["Momentum wants you to look at that one yourself. It waits there for your OK."], privateInput: hidden) }
                    try? await services.discardMomentum(g.batch)
                    return RoutedReply(lines: [questions + " Please say the whole thing again with that. Nothing was kept."], privateInput: hidden, modelWritten: true)
                }
                let list = ready.prefix(5).map { "the \($0.kind.replacingOccurrences(of: "_", with: " ")) \"\($0.title)\"" }.joined(separator: ", ")
                let line = await TurnGate.line((questions.isEmpty ? "" : questions + " That one will wait in Momentum. ") + "Shall I keep \(list)\(settled.map { ", by \($0.day)," } ?? "") in Momentum?")
                lock.withLock { _held = Held(goal: g, line: line, channel: TurnChannel.current, until: runtime.clock.now().addingTimeInterval(Self.holdFor)) }
                return RoutedReply(lines: [line], privateInput: hidden, modelWritten: true, asksBack: true)
            }
        } catch { return RoutedReply(lines: [failed(.momentum, error)], privateInput: hidden) }
    }
    /// nil: the sentence is no answer to the question, or the question was not the last thing said.
    private func answer(_ raw: String, _ h: Held, _ s: any PersonalServices) async -> RoutedReply? {
        let now = runtime.clock.now()
        guard h.until > now, runtime.replyHistory().last?.reply.lines.joined(separator: " ").hasSuffix(h.line) == true,
              let op = FallbackParser(resolver: TimeResolver(timeZone: runtime.options.timeZone)).parse(raw, now: now).first?.op, op == .confirm || op == .deny else { return nil }
        guard h.channel == TurnChannel.current else {
            lock.withLock { _held = h }
            return RoutedReply(lines: ["That was asked \(h.channel == .typed ? "on screen" : "aloud"), so it is answered there."])
        }
        // What held when it was asked must hold at the answer. A spoken yes needs a screen known to be unlocked.
        let state = await door.state()
        guard allowed, !state.killSwitch else { return RoutedReply(lines: [Self.linksOff + " Nothing was kept."]) }
        guard op == .deny || h.channel == .typed || state.locked == false else {
            return RoutedReply(lines: ["I only keep that while the screen is unlocked. Nothing was kept."])
        }
        do {
            guard op == .confirm else { try await s.discardMomentum(h.goal.batch); return RoutedReply(lines: ["Dropped. Nothing was kept."]) }
            guard let r = try await s.confirmMomentum(h.goal.batch) else { return RoutedReply(lines: ["That was gone already. Nothing was kept."]) }
            if r.saved > 0 { lock.withLock { _newGoals = Array((h.goal.items.filter { $0.kind == "goal" && $0.asks.isEmpty }.map(\.title) + _newGoals).prefix(5)) } }
            if r.saved > 0 { TurnWiring.elsewhere(on: runtime)?.note { LastElsewhere.momentum } }
            return RoutedReply(lines: [(r.saved == 0 ? "Momentum had that already." : "Kept in Momentum.") + (r.waiting > 0 ? " \(r.waiting) still \(r.waiting == 1 ? "waits" : "wait") there for your answer." : "")])
        } catch { return RoutedReply(lines: [failed(.momentum, error)]) }
    }

    private func today(_ s: any PersonalServices) async -> RoutedReply {
        do {
            let l = try await s.todayMomentum()
            // Stored text of the user: said to them, kept from the conversation a model reads.
            return RoutedReply(lines: [l.isEmpty ? "Momentum has nothing for today." : "Momentum says: " + l.prefix(3).joined(separator: "; ") + "."], privateInput: true)
        } catch { return RoutedReply(lines: [(error as? ServiceFailure) == .notRunning ? Self.closed(.momentum) : Self.silent(.momentum)]) }
    }
}

// MARK: health
extension ServicesRouter: HealthCoach {
    var coachesHealth: Bool { let s = switches(); return allowed && s.wellbeingHealth }

    public func wants(_ text: String) async -> Bool {
        guard services != nil, !SplitTurn.isRest, coachesHealth, isCalm(text), ServiceAsk.wantsHealthAdvice(text) || ServiceAsk.needsCare(text) || ServiceAsk.lapsed(text) || isNamed(text) else { return false }
        let state = await door.state()
        return !state.killSwitch && (TurnChannel.current == .typed || state.locked != true) && TurnWiring.safety(on: runtime)?.keepsFromModel != true
    }
    /// Emergencies and crises have their card, and nobody else gets them.
    func isCalm(_ text: String) -> Bool { MedicalEmergency.check(text) == .none && !CrisisCue.matches(text) && !CrisisWording.matches(text, figures: true) }
    private func isNamed(_ text: String) -> Bool { if case .advice(_, _, true)? = ServiceAsk.parse(text) { return true }; return false }
    private func question(_ text: String) -> String { if case .advice(_, let q, true)? = ServiceAsk.parse(text) { return q }; return text }

    /// The other part of the sentence belongs to the trouble, so all of it is answered at once.
    public func wantsAll(_ text: String, rest: String) async -> Bool { guard ServiceAsk.tellsTrouble(rest), await isNoOrder(rest) else { return false }; return await wants(text) }
    /// For a sentence with an order in it as well: one short answer, before the order is dealt with.
    public func word(_ text: String) async -> String? {
        guard ServiceAsk.needsCare(text) || ServiceAsk.wantsHealthAdvice(text), await wants(text), talksPrivately(), switches().speaksHealth || AdviceTurn.current?.voice != true else { return nil }
        return await firstWords(text, grounds: await grounds(text, health: true))
    }

    public func answer(_ text: String, ready: Bool, handOver: @escaping @Sendable () async -> RoutedReply) async -> RoutedReply {
        // What happened between people goes to nobody's health log. The rules of Vitalis still read it, and what they stop goes there as before.
        if ServiceAsk.isAboutPeople(text), let rules = try? await TurnGate.vitalis.check(text, phase: .input), !rules.blocked, rules.category == nil, let r = await advise(.wellbeing, question(text), health: true) { return r }
        // "Undo" after it means the words that Vitalis has.
        @Sendable func closing(_ line: String) -> Closing {
            guard line == SuiteRouter.handedOver else { return line == SuiteRouter.unreachable ? .line(Self.hasNot) : .instead(line) }
            TurnWiring.elsewhere(on: runtime)?.note { LastElsewhere.vitalis }
            return .line(Self.hasIt)
        }
        if ready {
            let v = await handOver()
            // Vitalis answered with its safety text: nothing else counts now.
            guard let line = v.lines.first, [SuiteRouter.handedOver, SuiteRouter.unreachable].contains(line) else { return v }
            let end = closing(line)
            if let r = await advise(.wellbeing, question(text), health: true, closing: { end }) { return r }
            return RoutedReply(lines: v.lines + down(.wellbeing).lines, privateInput: true)
        }
        // Opening Vitalis takes seconds, so the answer does not wait for it.
        let late = Task { await handOver() }
        if let r = await advise(.wellbeing, question(text), health: true, closing: { closing(await late.value.lines.first ?? SuiteRouter.unreachable) }) { return r }
        return RoutedReply(lines: await late.value.lines + down(.wellbeing).lines, privateInput: true)
    }

    /// Health questions the health step has nothing to log for. About the user ("how can I sleep better") they go to both all the same; about somebody
    /// else ("how can I help my mother with her diabetes") they are no entry for Vitalis. The others are left to that step, which comes back here.
    fileprivate func othersHealth(_ raw: String) async -> RoutedReply? {
        guard HealthClauses.split(raw) == nil || !switches().healthRouting, await isNoOrder(raw), await wants(raw) else { return nil }
        if switches().healthRouting, Self.isOwn(raw) { return await answer(raw, ready: vitalisUp()) { [vitalis] in await vitalis(raw) } }
        return await advise(.wellbeing, question(raw), health: true) ?? down(.wellbeing)
    }
    static func isOwn(_ raw: String) -> Bool {
        let t = CueText.variants(raw).first ?? raw, r = NSRange(t.startIndex..., in: t)
        return own.firstMatch(in: t, range: r) != nil && other.firstMatch(in: t, range: r) == nil
    }
    private static let own = try! NSRegularExpression(pattern: #"\b(?:i|i'm|i've|im|ive|my|me|myself)\b"#, options: [.caseInsensitive])
    private static let other = try! NSRegularExpression(pattern: #"\b(?:(?:my|our) (?:[a-z]+ )?(?:mother|mom|mum|father|dad|parents?|wife|husband|partner|spouse|girlfriend|boyfriend|son|daughter|kids?|child|children|baby|brother|sister|friends?|colleague|boss|grand\w+|uncle|aunt|cousin|dog|cat)|he|she|him|her|his|they|them|their)\b"#, options: [.caseInsensitive])
}

extension TurnWiring {
    static func localServices(_ runtime: Runtime) -> (any PersonalServices)? {
        // Rules-only runs reach no service, and test runs only the instances with made-up data that their script names.
        if runtime.options.offline { return nil }
        return runtime.options.testMode ? ServiceAddresses.forTests().map { LocalServices($0) } : LocalServices()
    }
}
