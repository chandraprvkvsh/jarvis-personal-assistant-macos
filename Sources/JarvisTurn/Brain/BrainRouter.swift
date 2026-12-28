import Foundation
import ConsoleCore
import JarvisAdvisor
import JarvisBrain
import JarvisCommands
import JarvisCore
import JarvisGuard
import JarvisLLM
import JarvisPlan
import JarvisScheduler
import JarvisSuite
import JarvisTrace
import JarvisWeb
import KitAdvice

public final class BrainRouter: UtteranceRouter, @unchecked Sendable {
    /// How long the conversation reaches back.
    static let window: TimeInterval = 1800
    /// For the whole understanding, all asks together: until the first sentence is spoken or a call is complete. Then the rules answer.
    let limit: TimeInterval
    /// When only the model can answer.
    let longLimit: TimeInterval
    let time: TurnTime
    let model: (any ToolModel)?
    static let maxAsks = 3, maxCalls = 5, shown = 25
    static let lost = "I lost the model in the middle of that. Please ask again."
    static let unsure = "I am not sure I got that right, so I did nothing. Could you say it another way?"
    static let noQuestion = "That did not sound like a question to me, so I looked nothing up."
    static let oneKind = "Deleting or correcting needs its own yes, so I did nothing yet. Please say that part on its own."
    /// `secret`: words for Vitalis or after a code or password, which no model gets.
    enum Why: Equatable { case personal, secret, noConsent, down(ModelDown), quiet, unsure }

    let runtime: Runtime, log: LogRouter, talk: DialogueDesk
    private let advisor: Advising?, door: PlanDoor, enabled: @Sendable () -> Bool
    public let memory = BrainMemory()
    private struct Held { let run: @Sendable () async -> RoutedReply; let channel: TurnChannel; let until: Date }
    private let lock = NSLock()
    private var _why: Why?, _said: [String] = [], _asked = false, _held: Held?, _warm = Date.distantPast, _heard: (calls: [ToolCall], asks: Int) = ([], 0), _refused: [String] = [], _lastDown = ModelDown.silent

    let services: ServicesRouter
    let web: (any WebSearching)?, inbox = WebInbox(), lookups = WebLookups(), talkOfResearch = ResearchTalk()
    private var _whole: String?
    func keep(whole: String) { lock.withLock { _whole = whole } }

    init(runtime: Runtime, log: LogRouter, talk: DialogueDesk, advisor: Advising?, door: PlanDoor, brain: BrainDoor, services: ServicesRouter) {
        self.services = services
        self.runtime = runtime; self.log = log; self.talk = talk; self.advisor = advisor; self.door = door; enabled = brain.enabled; limit = brain.limit; longLimit = brain.longLimit; time = brain.time
        model = brain.model ?? LLMConfig.loadChecked(testMode: runtime.options.testMode, offline: runtime.options.offline).config.map { ServerToolModel(config: $0) }
        web = brain.web ?? TurnWiring.webDesk(runtime, log: log, inbox: inbox, model: model)
    }

    /// A few words of the model without tools, for the spoken form of an answer (`SpokenForm`). nil when it is off, resting, locked down or slow. `rested`: nobody else can answer, so it is asked
    /// although it failed a moment ago.
    func inWords(_ messages: [ToolMessage], tokens: Int = 160, first: TimeInterval = 5, whole limit: TimeInterval = 8, rested: Bool = false) async -> String? {
        guard let model, enabled(), rested || !runtime.modelRests, await !door.state().killSwitch, TurnWiring.safety(on: runtime)?.keepsFromModel != true else { return nil }
        var t = "", whole = false
        do { for try await d in model.stream(ToolChatRequest(messages: messages, maxTokens: tokens, first: first, whole: limit, tools: false)) { switch d { case .text(let x): t += x; case .finished(let why): whole = why != "length"; default: break } } } catch { return nil }
        return whole && !t.isEmpty ? t : nil
    }

    /// The tools the model asked for in the last turn, and how often it was asked. For the measuring kit and tests.
    public private(set) var heard: (calls: [ToolCall], asks: Int) { get { lock.withLock { _heard } } set { lock.withLock { _heard = newValue } } }
    func hear(_ c: [ToolCall]) { lock.withLock { _heard = (c.isEmpty ? _heard.calls : c, _heard.asks + 1) } }
    /// What code refused in the last turn, in order. For the measuring kit and tests; kept in memory only.
    public private(set) var refused: [String] { get { lock.withLock { _refused } } set { lock.withLock { _refused = newValue } } }
    func refuse(_ e: ToolRefusal) { lock.withLock { _refused.append(e.rawValue) } }
    /// Why the model was not asked, for `BrainExcuse`.
    var why: Why? { lock.withLock { _why } }
    private var now: Date { runtime.clock.now() }
    private var zone: TimeZone { runtime.options.timeZone }
    private func mayRead(_ s: String) -> Bool { runtime.mayRead?(s) ?? false }

    // MARK: the turn

    /// The sentence this turn began with was read already, and the model had no answer to it. The rules have it now.
    private var _tried: (turn: Int, raw: String)?
    private var _partly = false
    func partlyDone() { lock.withLock { _partly = true } }
    /// The last answer did one part and asked about another.
    func takePartlyDone() -> Bool { lock.withLock { defer { _partly = false }; return _partly } }
    func dropHeld() -> Bool { lock.withLock { defer { _held = nil }; return _held != nil } }
    /// Is this sentence for the model first? No: a yes, a no and "undo", the answer to a question of somebody else, and what tells of health.
    func canRead(_ raw: String) async -> Bool {
        guard model != nil, enabled(), !runtime.modelRests, raw.count <= 1000 else { return false }
        let text = SpokenForms.plain(raw).text
        guard !text.isEmpty, !isAnswer(text, raw), !correctsLog(text), !aboutVitalis(text), !correctsSecret(text) else { return false }
        // "At what time?" "Six thirty this evening.": the rules asked, and they know what for.
        if await runtime.pipeline.answersTime(raw) != nil { return false }
        if mayRead(raw), !HealthCue.matches(raw), HealthClauses.split(raw) == nil { return true }
        if Errand.read(raw, mayRead: mayRead) != nil { return true }
        guard let open = try? await runtime.store.openTasks() else { return false }
        return ListTalk.about(raw, open).map { mayRead($0.tested) } ?? false
    }
    /// Commands and questions about Vitalis are its own. And right after words went there, a short sentence without a request is more of the same:
    /// "no, seven hours" has no word of health in it, and tells how long somebody slept.
    private func aboutVitalis(_ text: String) -> Bool {
        if Rx(#"\bvitalis\b"#).matches(text) { return true }
        guard let l = runtime.replyHistory().last, now.timeIntervalSince(l.at) < Self.window, l.reply.answerLines.contains(where: { $0.contains("Vitalis") }) else { return false }
        return Self.changesLast(text) || text.split(separator: " ").count <= 8 && !Asked.plainly(text)
    }
    private static func changesLast(_ text: String) -> Bool {
        Correction.parse(text) != nil || LifelogCues.corrects.matches(text) || Rx(#"^(?:(?:no|sorry|actually|wait)[, ]+)*(?:make|change|set|put) (?:it|that)\b"#).matches(text)
    }
    /// "Actually make it 4412", right after a door code: the new code, without a word that says so.
    private func correctsSecret(_ text: String) -> Bool {
        guard let l = runtime.replyHistory().last, now.timeIntervalSince(l.at) < Self.window, ([l.utterance] + l.reply.lines).contains(where: MemoryPolicy.holdsSecret) else { return false }
        return Self.changesLast(text)
    }
    /// A correction right after something was logged belongs to whoever logged it.
    private func correctsLog(_ text: String) -> Bool {
        guard let l = runtime.replyHistory().last?.reply, !l.outcomes.contains(where: { $0.task != nil }), l.privateInput || ["Noted: ", "Logged ", "Decision"].contains(where: { l.answerLines.first?.hasPrefix($0) == true }) else { return false }
        return Correction.parse(text) != nil || LifelogCues.corrects.matches(text)
    }

    public func route(_ raw: String) async -> RoutedReply? {
        // `Reader` asked first in this turn.
        if lock.withLock({ _tried?.turn == runtime.turns && _tried?.raw == raw }) { return nil }
        lock.withLock { _tried = (runtime.turns, raw); _partly = false }
        heard = ([], 0); refused = []
        let last = runtime.replyHistory().last?.reply.answerLines
        let (asked, held) = lock.withLock { () -> (Bool, Held?) in
            defer { _why = nil; _asked = false; _held = nil }
            let mine = last != nil && last == _said
            return (mine && _asked, mine ? _held : nil)
        }
        if let held, held.until > now, let op = Self.answer(raw, to: last?.last ?? "", rules: FallbackParser(resolver: TimeResolver(timeZone: zone)), now: now) {
            if held.channel != TurnChannel.current { lock.withLock { _held = held }; return said(RoutedReply(lines: ["That was asked \(held.channel == .typed ? "on screen" : "aloud"), so it is answered there."])) }
            return said(op == .confirm ? await held.run() : RoutedReply(lines: [DialogueDesk.gone]))
        }
        if let r = await perhapsAsked(raw) { return said(r) }
        // "Could you clarify what you would like?" "Yes.": that answers nothing, and nothing older is approved by it.
        let empty = asked && last?.last.map(Self.open.matches) == true && FallbackParser(resolver: TimeResolver(timeZone: zone)).parse(raw, now: now).first?.op == .confirm
        let over = last?.last.map { $0.hasSuffix("?") && !AnswerFit.fits(raw, to: $0, zone: zone) } == true   // also a question that code asked
        let elsewhere = over || asked && !empty && names(raw, besides: last ?? [])
        guard let r = await lead(raw, asked: asked && !empty && !elsewhere, elsewhere: elsewhere) else { return nil }
        // "When is the deck due?" was about the deck, so "move it" is too.
        if r.modelWritten, r.outcomes.isEmpty, r.about.isEmpty, let open = try? await runtime.store.openTasks() {
            let about = open.filter { t in OwnerWords.evidence(raw, title: t.title, others: open.filter { $0.id != t.id }.map(\.title)) == .named }
            if about.count == 1 { await runtime.pipeline.point(at: about[0].id) }
            // Said in words, and about nothing on the list: the next sentence may ask for more of it.
            let words = r.lines.filter { $0 != BrainTurn.moment }.joined(separator: " ")
            if about.isEmpty, !services.thread.has(raw), !open.contains(where: { words.localizedCaseInsensitiveContains($0.title) }), !r.asksBack, ![Self.unsure, Self.lost, ClaimLint.line, AnswerChecks.noNumber].contains(words) {
                services.thread.note(latest: .init(about: .talk, question: raw, answer: words, at: now), isAdvice: false, isPrivate: r.privateInput, turn: runtime.turns)
            }
        }
        return said(r)
    }
    /// "Which one do you mean: "Call the bank", or "Call the plumber"?" "I have already sent the call notes.": a report or an order that names
    /// something the question did not. It is read as a sentence of its own, or one word in common would make it a choice.
    private func names(_ raw: String, besides question: [String]) -> Bool {
        let resolver = TimeResolver(timeZone: zone), i = FallbackParser(resolver: resolver).parse(raw, now: now).first
        guard let q = i.flatMap({ [.complete, .reschedule, .snooze, .delete].contains($0.op) ? $0.targetQuote : nil }) ?? Self.report.groups(SpokenForms.plain(raw).text)?[1] else { return false }
        // "The one at three", "number two": a time or a number is a way to choose.
        let own = Set(TaskMatcher.tokens(resolver.extract(from: q).rest)).subtracting(Self.pointing).filter { !$0.contains(where: \.isNumber) }
        return !own.isSubset(of: Set(TaskMatcher.tokens(question.joined(separator: " "))))
    }
    /// "I have mailed the invoice", "I am done with the notes": the verbs the rules do not know.
    private static let report = Rx(#"^(?:i|we)(?:'ve|'m| have| am| are)? (?:(?:just|already|finally|also) )*(?!mean)\w+ (?:with |off |up |out )?((?:the|my|our|his|her|their|that|this) .+)$"#)
    private static let pointing: Set<String> = Set(["first", "second", "third", "fourth", "last", "latter", "former", "top", "bottom", "middle", "newest", "latest", "oldest", "other", "next", "both", "number", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "o", "clock",
                                                    "due", "late", "later", "early", "earlier", "today", "tomorrow", "tonight", "morning", "afternoon", "evening", "sir", "too", "well", "also", "instead", "only", "now", "right", "actually", "yes", "thanks", "thank", "you", "mean", "meant"].flatMap { TaskMatcher.tokens($0) })
    /// "Yes", "no", and the wordy ways to say them ("yes please, change that one").
    private static func answer(_ raw: String, to question: String, rules: FallbackParser, now: Date) -> IntentOp? {
        if let op = rules.parse(raw, now: now).first?.op, op == .confirm || op == .deny { return op }
        return SpokenAnswer.read(raw, to: question).map { $0 ? .confirm : .deny }
    }
    private func said(_ r: RoutedReply) -> RoutedReply { lock.withLock { _said = r.outcomes.isEmpty ? r.lines : r.outcomes.map(\.line) }; return r }

    private func lead(_ raw: String, asked: Bool, elsewhere: Bool = false) async -> RoutedReply? {
        guard let model, enabled() else { return nil }
        let text = SpokenForms.plain(raw).text
        guard !text.isEmpty, raw.count <= 1000, !raw.contains(where: { "{}<>".contains($0) }) else { return nil }
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return nil }
        var ask = OwnerAsks.parse(raw)
        if case .answer(let q, _)? = ask, let op = FallbackParser(resolver: TimeResolver(timeZone: zone)).parse(q, now: now).first?.op, ![.chat, .query].contains(op), !OwnerAsks.wantsWords(q) { ask = nil }
        // A bare "cancel" ends research in the background, unless it answers a question. "Stop" is about the voice: the research goes on.
        if ask == nil, !asked, !isWaitedFor(), await web?.isResearching() == true {
            if Self.justCancel.matches(text) { ask = .stopSearch } else if Self.justStop.matches(text) { return RoutedReply(lines: [Self.goesOn]) }
        }
        if let ask, let r = await answered(ask) { return r }
        if !asked, ask == nil, let r = await afterLookup(raw) { return r }
        if ask == nil || ask == .showWhole, let r = await research(raw, asked: asked) { return r }
        let wanted = asked || ask != nil ? nil : ResearchAsk.start(raw)
        if !asked, ask == nil, wanted == nil, belongsToRules(text, raw) { return nil }
        if !asked, await runtime.pipeline.answersTime(raw) != nil { return nil }
        if ask == nil, correctsSecret(text) { lock.withLock { _why = .secret }; return nil }
        // Behind words that went to Vitalis a short sentence may be more of them, so the tools stay out. The own model may still talk about it; a
        // correction ("no, seven hours") and what names Vitalis is nothing to talk about.
        if ask == nil, aboutVitalis(text) { lock.withLock { _why = Self.changesLast(text) || Rx(#"\bvitalis\b"#).matches(text) ? .secret : .personal }; return nil }
        // A cough or half a word is no sentence, and no reason to talk.
        if Self.noise.matches(text) { return RoutedReply(lines: ["I am listening."]) }
        guard TurnWiring.safety(on: runtime)?.keepsFromModel != true else { lock.withLock { _why = .quiet }; return nil }
        // A name the model may not read is replaced by its reference; what is left is held to the same rule.
        var hidden: ListTalk.Named?
        if !mayRead(raw) || HealthCue.matches(raw), let open = try? await runtime.store.openTasks(), let n = ListTalk.about(raw, open, ref: { memory.ref(for: $0) }), mayRead(n.tested) { hidden = n; ask = nil }
        let errand = hidden == nil && (!mayRead(raw) || HealthCue.matches(raw)) ? Errand.read(raw, mayRead: mayRead) : nil
        if errand != nil { ask = nil }
        // Its new name may hold private words too, and a stand-in must never be written into it: code reads that alone.
        if !asked, hidden != nil || errand != nil, let r = await renamed(raw) { return r }
        // "Explain in detail how I should prepare for a salary talk": a long answer without tools, by a model that may hear it.
        if case .answer(let q, let deep)? = ask, hidden == nil, errand == nil, !mayRead(raw), !HealthClauses.matches(raw), !MemoryPolicy.looksSecret(raw), services.talksPrivately(), !CrisisCue.matches(raw), MedicalEmergency.check(raw) == .none, !runtime.modelRests {
            var r = await busy { await BrainTurn(self, model, raw, asked: false, plans: nil).fullAnswer(q, deep: deep) }
            r?.privateInput = true; return r
        }
        guard hidden != nil || errand != nil || mayRead(raw) && !HealthCue.matches(raw), !CrisisCue.matches(raw), MedicalEmergency.check(raw) == .none else {
            lock.withLock { _why = mayRead("hello") ? .personal : .noConsent }; return nil
        }
        // "That eye appointment, nudge it an hour later": the model is never shown that name, and would say there is no such thing. Rules find it and ask.
        if !asked, ask == nil, hidden == nil, errand == nil, let r = await ownReading(raw, onlyPrivate: true) { return r }
        if let wanted, hidden == nil, errand == nil {
            guard !runtime.modelRests else { lock.withLock { _why = .down(_lastDown) }; return nil }
            return await busy { await BrainTurn(self, model, raw, asked: false, plans: nil).web(ResearchLimits.depth(of: wanted), wanted) }
        }
        switch ask {
        case .web(let q)?:
            guard !runtime.modelRests else { lock.withLock { _why = .down(_lastDown) }; return nil }
            return await busy { await BrainTurn(self, model, raw, asked: false, plans: nil).web(.lookup, q) }
        case .answer(let q, let deep)?:
            guard !runtime.modelRests else { lock.withLock { _why = .down(_lastDown) }; return nil }
            return await busy { await BrainTurn(self, model, raw, asked: false, plans: nil).fullAnswer(q, deep: deep) }
        default: break
        }
        let plans = LogRouter.plans(in: runtime.routers)
        // Commands of the app in a sentence with others ("mute yourself and ...") are the plan's: it knows them, the model does not.
        if let plans, case let c = plans.context(raw), PlanCut.isSeveral(c), PlanCut.hasOwnTools(c, lists: false) { return nil }
        // "Move the second one to Friday", right after a list.
        if !asked, errand == nil, let r = await talk.route(raw) { return r }
        guard !runtime.modelRests else { lock.withLock { _why = .down(_lastDown) }; return nil }
        guard let hidden else {
            let t = BrainTurn(self, model, raw, asked: asked, elsewhere: elsewhere, plans: plans, errand: errand)
            var r = await busy { await t.run() }
            // What other apps keep is said to the user and stays out of the conversation, as when they are asked by name.
            if t.readApps { r?.privateInput = true; keepFocus(t, r) }
            // The sentence with its private word is not kept for later requests.
            if errand != nil { r?.privateInput = true; if r?.outcomes.contains(where: { $0.task != nil }) == true { TurnWiring.elsewhere(on: runtime)?.clear() } }
            return r
        }
        var r = await busy { await BrainTurn(self, model, raw, asked: asked, elsewhere: elsewhere, plans: plans, hidden: hidden).run() }
        // Its words are not kept, and it is the newest thing that happened: "undo" means this.
        if hidden.tasks.contains(where: { !mayRead($0.title) }) { r?.privateInput = true }
        if r?.outcomes.contains(where: { $0.task != nil }) == true { TurnWiring.elsewhere(on: runtime)?.clear() }
        return r
    }
    /// An answer from everything the user's apps hold, worded by the model. `raw` is all it reads of the sentence. nil: it may not, or there is nothing.
    func overview(_ raw: String) async -> RoutedReply? {
        guard let model, enabled(), !runtime.modelRests, raw.count <= 1000, !raw.contains(where: { "{}<>".contains($0) }), mayRead(raw), !HealthCue.matches(raw), !HealthClauses.matches(raw),
              !CrisisCue.matches(raw), MedicalEmergency.check(raw) == .none, TurnWiring.safety(on: runtime)?.keepsFromModel != true else { return nil }
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return nil }
        let t = BrainTurn(self, model, raw, asked: false, plans: nil)
        t.beginsWithAll = true
        var r = await busy { await t.run() }
        r?.privateInput = true
        keepFocus(t, r)
        return r.map(said)
    }
    /// What the answer from all apps named. The whole list may stand behind the answer.
    private func keepFocus(_ t: BrainTurn, _ r: RoutedReply?) {
        guard let o = t.seen, !o.items.isEmpty, let answer = r?.lines.joined(separator: " ").components(separatedBy: "\n").first else { return }
        let days = Overview.days(in: t.raw, resolver: t.resolver, now: t.now)
        services.noteFocus(o.items, answer: answer, day: days.count == 1 ? days.lowerBound : nil)
    }
    /// "Rename the eye check-up to eye test": no model. nil: it is no such order.
    private func renamed(_ raw: String) async -> RoutedReply? {
        guard let g = TitleCheck.order(raw), let open = try? await runtime.store.openTasks() else { return nil }
        let hits = open.filter { t in if case .named = OwnerWords.evidence(g.which, title: t.title, others: open.filter { $0.id != t.id }.map(\.title)) { return true }; return false }
        guard let t = hits.sole, TimeResolver(timeZone: zone).extract(from: g.name).whenText == nil else { return nil }
        let r = await runtime.pipeline.amend(t.id, title: g.name)
        var x = RoutedReply(lines: r.lines, privateInput: true); x.outcomes = r.outcomes
        TurnWiring.elsewhere(on: runtime)?.clear()
        return x
    }
    /// Research in the background waits with its model calls while the user is answered.
    private func busy(_ f: () async -> RoutedReply?) async -> RoutedReply? {
        guard let web else { return await f() }
        await web.ownerTurn(true); let r = await f(); await web.ownerTurn(false); return r
    }
    /// Questions about earlier searches and answers. No model.
    private func answered(_ a: OwnerAsks) async -> RoutedReply? {
        switch a {
        case .stopSearch: return RoutedReply(lines: [await stopSearch() ? "Stopped searching." : "No search is running."])
        case .whatFound:
            if let web, await web.isResearching() { return RoutedReply(lines: [await Self.stillAt(web)]) }
            let found = await web?.latestFinding(), last = await web?.recentSearches(80).first { $0.part != true }
            // Something was searched for since: the older finding is not the answer. The log has the start of a search, so it is never later than its own finding.
            if let last, last.at > found?.finishedAt ?? .distantPast {
                // A lookup was answered in the conversation, which the model has.
                return last.kind == .lookup ? nil : RoutedReply(lines: ["I have no result from the research on: \(last.query)."])
            }
            guard let f = found.map(told) else { return nil }
            let line = await Self.line(of: f)
            if !f.answer.isEmpty {
                talkOfResearch.note(turn: runtime.turns)
                let whole = await Self.screen(f)
                TurnReport.current?.whole = whole; keep(whole: whole)
            }
            return RoutedReply(lines: [line], modelWritten: true)
        case .whatSearched:
            guard let web else { return nil }
            let l = await web.recentSearches(3)
            return RoutedReply(lines: [l.isEmpty ? "I have not searched the web lately." : "I searched for: " + l.map(\.query).joined(separator: "; ") + "."])
        case .showWhole:
            guard let w = lock.withLock({ _whole }) else { return nil }
            TurnReport.current?.whole = w
            return RoutedReply(lines: [AdviceTurn.current == nil ? w : "It is on the screen."], modelWritten: AdviceTurn.current == nil)
        case .web, .answer: return nil
        }
    }
    @discardableResult public func stopSearch() async -> Bool { inbox.drop(); return await web?.stop() ?? false }
    /// "Never mind" while a turn is being worked on is about that turn, not about research in the background.
    func stopLookup() async -> Bool { await web?.stopLookup() ?? false }

    static let goesOn = "I am still researching. Say cancel the research to end it."
    private static let justCancel = Rx(#"^(?:please )?cancel(?: (?:it|that))?(?: please)?$"#)
    private static let justStop = Rx(#"^(?:please )?stop(?: it)?(?: please)?$"#)
    /// Whether the last reply was a question.
    private func isWaitedFor() -> Bool {
        guard let l = runtime.replyHistory().last?.reply else { return false }
        return l.outcomes.last?.kind == .askWhich || l.lines.last?.hasSuffix("?") == true
    }
    /// Yes, no, undo, or a short answer to a question that somebody else asked.
    private func isAnswer(_ text: String, _ raw: String) -> Bool {
        let rules = FallbackParser(resolver: TimeResolver(timeZone: zone)), op = rules.parse(raw, now: now).first?.op
        if let op, [.confirm, .deny, .undo].contains(op) || Self.own.matches(text) || Correction.parse(text) == .undo { return true }
        guard let l = runtime.replyHistory().last?.reply, l.outcomes.last?.kind == .askWhich || l.lines.last?.hasSuffix("?") == true else { return false }
        guard AnswerFit.fits(raw, to: l.lines.last ?? "", zone: zone) else { return false }
        // Its own question the model answers itself. A question that code asked for it is answered where it was asked.
        return lock.withLock({ _said != l.answerLines || !_asked }) && text.split(separator: " ").count <= 6
    }
    /// Sentences that must never wait for a model, or that answer a question somebody else asked.
    private func belongsToRules(_ text: String, _ raw: String) -> Bool {
        let rules = FallbackParser(resolver: TimeResolver(timeZone: zone)), op = rules.parse(raw, now: now).first?.op
        if rules.isTimer(raw) || rules.repeatsWithinDay(raw) { return true }
        if let op, [.confirm, .deny, .undo].contains(op) { return true }
        // "Stop nagging me" is a setting; "stop nagging me about pricing" is about one task.
        if op == .setPref, !Rx(#"\babout (?!it\b|me\b|this\b|that\b|every|all\b|anything)\w"#).matches(text) { return true }
        if Self.own.matches(text) || SuiteRouter.isOwnQuestion(raw) || Correction.parse(text) == .undo { return true }
        // A short answer to a question of the rules.
        if let l = runtime.replyHistory().last?.reply, l.outcomes.last?.kind == .askWhich || l.lines.last?.hasSuffix("?") == true, text.split(separator: " ").count <= 6, AnswerFit.fits(raw, to: l.lines.last ?? "", zone: zone) { return true }
        if Self.opinion.matches(text) { return false }
        // The day's advice has its own rules. Any other "should I" may be about the day, the career or a person: the model says which.
        // A follow-up on the last advice, however long: the model never sees that advice.
        if advisor?.follows(raw) == true { return true }
        guard advisor?.wants(raw) == true else { return false }
        // What touches a relationship, health or another private matter is held back or let through by the consent rules of the advice, as before.
        if IntentClassifier.sensitivities(for: raw).contains(where: Sensitivity.isPrivate) { return true }
        return DayAdviceCue.matches(raw) || text.split(separator: " ").count <= 4
    }
    /// A question that "yes" does not answer.
    private static let open = Rx(#"^(?!.*\b(?:should i|shall i|do you want me|want me to|did you mean|do you mean|is (?:it|that|this)|or)\b).*\b(?:what|which|when|who|where|how|clarify|say (?:it|that) (?:again|another way))\b.*\?$"#)
    private static let noise = Rx(#"^(?:(?:u+h+|u+m+|e+r+m*|h+m+|m+h*m+|a+h+)[ ,.]*)+$"#)
    private static let opinion = Rx(#"^what (?:do|would) you (?:think|say|make) (?:about|of|to) (?!.*\b(?:my|mine|our|me|today|tomorrow|this|that|it|plan|priorit\w*|first|next|task|tasks|day|week)\b)"#)
    private static let own = Rx(#"^(?:restored?|undelete|recover|bring back|undo)\b"#)

    /// "Undo" as if it had been said, for the many ways to say it that no list has.
    func undoLast() async -> RoutedReply? {
        for r in runtime.routers where !(r is Reader) { if let x = await r.route(SafeWords.undo) { return x } }
        let r = await runtime.pipeline.handle(utterance: SafeWords.undo)
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        var out = RoutedReply(lines: r.lines); out.outcomes = r.outcomes; return out
    }

    // MARK: for one turn

    /// The reason is kept for the sentences that come while the model rests: they are not sent, and the cause is the same.
    func down(_ d: ModelDown) { lock.withLock { _why = .down(d); _lastDown = d }; runtime.restModel(5) }
    /// What the model read could not be verified. The rules may still know the sentence; if not, `BrainExcuse` says that nothing was done.
    func notSure() { lock.withLock { _why = .unsure } }
    var lastSaid: String { lock.withLock { _said.joined(separator: " ") } }
    func willAnswer() { lock.withLock { _asked = true } }
    /// A question with one yes, asked and answered here. For changes that can be taken back.
    func hold(_ line: String, _ run: @escaping @Sendable () async -> RoutedReply) -> RoutedReply {
        lock.withLock { _held = Held(run: run, channel: TurnChannel.current, until: now.addingTimeInterval(60)) }
        return RoutedReply(lines: [line], asksBack: true)
    }
    /// The same for a question that comes from outside of `route`.
    func offer(_ line: String, _ run: @escaping @Sendable () async -> RoutedReply) -> RoutedReply { said(hold(line, run)) }
    /// What the rules find in a sentence without the model, as a question (`OwnReading`).
    func ownReading(_ raw: String, onlyPrivate: Bool = false, timed: Bool = false) async -> RoutedReply? {
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true, TurnWiring.safety(on: runtime)?.keepsFromModel != true,
              let open = try? await runtime.store.openTasks(), let read = OwnReading.read(raw, open: open, resolver: TimeResolver(timeZone: zone), now: now) else { return nil }
        // The model was asked and code did not believe it: without a time of its own the sentence is no reminder either.
        if timed, case .add(_, nil) = read { return nil }
        if onlyPrivate { switch read { case .add: return nil; case .move(let t, _), .remove(let t): if mayRead(t.title) { return nil } } }
        let personal = !mayRead(raw) || onlyPrivate, runtime = runtime
        func said(_ d: Date?) -> String { d.map { Voice.describe($0, now: now, timeZone: zone) } ?? "no time" }
        @Sendable func change(_ c: TaskChange) async -> RoutedReply {
            let r = await runtime.pipeline.run(c, words: raw)
            for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
            var x = RoutedReply(lines: r.lines, privateInput: personal); x.outcomes = r.outcomes
            TurnWiring.elsewhere(on: runtime)?.clear()
            return x
        }
        var r: RoutedReply
        switch read {
        case .add(let title, let when):
            let due = when.flatMap { TimeResolver(timeZone: zone).resolve($0, now: now)?.date }
            r = hold("Shall I set \"\(title)\", \(said(due))?") { await change(.create(title: title, due: due)) }
        case .move(let t, let to):
            r = hold("Shall I move \"\(t.title)\"" + (t.due.map { ", " + said($0) + "," } ?? "") + " to \(said(to))?") { await change(.reschedule(t.id, to: to)) }
        case .remove(let t): r = await talk.askToDelete([t], raw)
        }
        r.privateInput = personal
        return self.said(r)
    }
    /// "I told you to remind me at nine to call the bank": never written unasked, and never passed over either. No model.
    private func perhapsAsked(_ raw: String) async -> RoutedReply? {
        guard raw.count <= 300, let request = Story.perhapsAsked(raw), !FallbackParser.asksToKnow(raw), !Asked.besideAStory(raw),
              !CrisisCue.matches(raw), MedicalEmergency.check(raw) == .none, !HealthCue.matches(raw), !HealthClauses.matches(raw) else { return nil }
        let state = await door.state(), found = FallbackParser(resolver: TimeResolver(timeZone: zone)).parse(request, now: now), runtime = runtime
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true, found.count == 1, found[0].op == .add else { return nil }
        let clean = request.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        var r = hold("Shall I set it now: \"\(clean.prefix(1).uppercased() + clean.dropFirst())\"?") {
            let done = await runtime.pipeline.handle(utterance: clean)
            for id in done.clearedTaskIds { await runtime.sink.clear(taskId: id) }
            var x = RoutedReply(lines: done.lines); x.outcomes = done.outcomes; return x
        }
        r.privateInput = !mayRead(raw)
        return r
    }
    func adviceIfWanted(_ raw: String) async -> RoutedReply? { advisor?.wants(raw) == true ? await advice(raw) : nil }
    func advice(_ raw: String) async -> RoutedReply? {
        guard let r = runtime.routers.lazy.compactMap({ $0 as? AdviceRouter }).first else { return nil }
        return await r.answer(raw)
    }

    /// Sends the unchanging beginning of every request ahead, so the server has read it when the sentence comes. Nothing of the user is in it.
    /// The tools of the life log are in that beginning too: without them the server would read everything behind the list again.
    static let hellos = ["hello", "good day, are you there"]
    /// Seconds after which the first greeting shows a cold server. Tests set it.
    var coldAfter: TimeInterval = 1.5
    public func warmUp() {
        guard let model, enabled(), !runtime.modelRests, mayRead("hello"), TurnWiring.safety(on: runtime)?.keepsFromModel != true else { return }
        guard lock.withLock({ () -> Bool in let d = Date(); guard d.timeIntervalSince(_warm) > 45 else { return false }; _warm = d; return true }) else { return }
        let cold = coldAfter, tools = TurnWiring.lifelog(on: runtime)?.tools ?? [], turn = runtime.turns, runtime = runtime
        @Sendable func greet(_ i: Int) -> AsyncThrowingStream<ToolDelta, Error> { model.stream(ToolChatRequest(messages: [.system(BrainPrompt.system), .user("<owner>\(Self.hellos[i])</owner>")], more: tools, maxTokens: 1)) }
        // Whether it worked shows at the next sentence.
        @Sendable func finish(_ s: AsyncThrowingStream<ToolDelta, Error>) async { do { for try await _ in s {} } catch {} }
        let first = greet(0)
        Task {
            let began = Date(); await finish(first)
            guard Date().timeIntervalSince(began) > cold, runtime.turns == turn, enabled(), mayRead("hello"), !runtime.modelRests, TurnWiring.safety(on: runtime)?.keepsFromModel != true else { return }
            await finish(greet(1))
        }
    }
}
