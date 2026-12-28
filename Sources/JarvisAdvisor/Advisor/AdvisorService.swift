import Foundation
import JarvisGuard
import KitAdvice

/// Advice drawn from every component: facts and their order from code, at most one model call for the wording, one checked answer.
/// It never writes to a component; a change the user asks for comes back as an `AdviceAction`.
public final class AdvisorService: Advising, @unchecked Sendable {
    typealias T = AdviceTuning
    let providers: [ComponentProvider]
    let model: ChatModel?
    let consent: ConsentReader
    let gate: HealthGate
    let region: String
    let timeZone: TimeZone
    let words: DayWords
    let now: @Sendable () -> Date
    let recorder: AdviceRecording?
    let hiddenStore: HiddenAdviceStoring
    let providerTimeout: Double
    let dayModelTimeout: Double

    private let lock = NSLock()
    private var session: AdviceSession?
    private var lastPlan: DayPlan?
    /// The last day plan; nil when none was made for the last question.
    var plan: DayPlan? { lock.withLock { lastPlan } }

    /// `region` is the user's helpline region for the fixed crisis card. `dayModelTimeout` is short because the code-built answer is ready.
    public init(providers: [ComponentProvider], model: ChatModel?, consent: ConsentReader, gate: HealthGate, region: String = AdviceCrisis.unsetRegion, timeZone: TimeZone,
                now: @escaping @Sendable () -> Date = { Date() }, recorder: AdviceRecording? = nil, hidden: HiddenAdviceStoring = InMemoryHiddenAdvice(),
                providerTimeout: Double = 1.5, dayModelTimeout: Double = 20) {
        self.providers = providers; self.model = model; self.consent = consent; self.gate = gate; self.region = region; self.timeZone = timeZone
        words = DayWords(timeZone: timeZone); self.now = now; self.recorder = recorder; hiddenStore = hidden
        self.providerTimeout = providerTimeout; self.dayModelTimeout = dayModelTimeout
    }

    var speech: DaySpeech { DaySpeech(words: words, now: now()) }

    // MARK: routing

    public func wants(_ text: String) -> Bool {
        lock.withLock {
            if let s = session {
                if s.expires > now(), !isAdvice(text), s.takes(text) { return true }
                session = nil
            }
            return isAdvice(text)
        }
    }
    public func follows(_ text: String) -> Bool {
        lock.withLock {
            guard let s = session, s.expires > now(), !isAdvice(text), s.takes(text), let f = FollowUp.parse(text) else { return false }
            if case .name = f { return false }      // words without a verb may be anything
            return true
        }
    }
    private func isAdvice(_ text: String) -> Bool {
        if DayAdviceCue.matches(text) { return true }
        let tz = timeZone, t = now()
        return IntentClassifier(router: nil, clock: { WallClock(date: t, timeZone: tz) }).decideRules(text).kind == .ADVISE
    }

    public func answer(_ q: AdviceQuestion) async -> AdviceAnswer {
        // Safety first, before any component is asked.
        if MedicalEmergency.check(q.text) != .none { clear(); return crisisCard(q.text) }
        if let refusal = TurnCap.refusal(for: q.text) { return fixed(refusal, "too_long") }
        if !isAdvice(q.text), let s = lock.withLock({ session }), s.expires > now(), s.takes(q.text) { return await followUp(q.text, s) }
        clear()
        let gated = await gate.checkInput(q.text)
        switch gated {
        // Vitalis' crisis text names no number; the emergency card for others stays as it is.
        case let .blocked(verdict, _, key, text, _): return fixed(key == "crisis" ? ([text] + helplines()).joined(separator: "\n") : text, "gate_input:\(verdict)")
        case .unavailable where HealthGate.healthFlavoured(q.text): return fixed(gate.unavailableLine, "gate_unavailable")
        default: break
        }
        let got = await gather(q.text)
        let a = DayAdviceCue.matches(q.text) ? await dayAnswer(q, got) : await generalAnswer(q, got)
        if a.kind != .fixed { try? await recorder?.record(turnID: q.turnID, kind: a.kind, uses: a.uses, at: now()) }
        return a
    }

    private func clear() { lock.withLock { session = nil; lastPlan = nil } }
    private func fixed(_ text: String, _ flag: String) -> AdviceAnswer { AdviceAnswer(kind: .fixed, spoken: [text], screen: text, isPrivate: true, flags: [flag]) }
    /// The same cards as `SafetyRouter`: an emergency says "call now" first.
    private func crisisCard(_ text: String, _ flag: String = "crisis") -> AdviceAnswer {
        let found = MedicalEmergency.check(text)
        let lines = found == .emergency || found == .emergencyAndCrisis ? MedicalEmergency.cardLines(region: region, withCrisisSupport: found == .emergencyAndCrisis)
                                                                        : SafetyRouter.cardLines(region: region)
        return AdviceAnswer(kind: .fixed, spoken: lines, screen: lines.joined(separator: "\n"), isPrivate: true, flags: [flag])
    }

    // MARK: gathering

    struct Gathered: Sendable { var report: ComponentReport; var json: JSON }

    /// All components at once, each with its own time limit. A slow or broken one is down for this answer and never holds the others up.
    func gather(_ query: String) async -> [Gathered] {
        let t = now(), limit = providerTimeout
        return await withTaskGroup(of: (Int, Gathered).self) { g in
            for (i, p) in providers.enumerated() {
                g.addTask {
                    let r = await Self.race(limit) { Gathered(report: try await p.report(now: t), json: try await p.packJSON(query: query)) }
                    return (i, r ?? Gathered(report: ComponentReport(id: p.id, status: .down, asOf: t), json: .null))
                }
            }
            var out: [(Int, Gathered)] = []
            for await x in g { out.append(x) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Nil on failure or timeout. The work runs detached, so a call that blocks its thread (a socket, a disk) cannot hold the answer.
    static func race<V: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> V) async -> V? {
        return await withCheckedContinuation { c in
            let once = Once<V>(c)
            let work = Task.detached { once.done(try? await op()) }
            Task.detached { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)); once.done(nil); work.cancel() }
        }
    }

    /// The pack sources of one answer: what was already read, not a second read.
    func sources(_ got: [Gathered], replacing: [String: JSON] = [:]) -> [String: PackSource] {
        struct Unread: Error {}
        return Dictionary(got.filter { $0.report.status != .off }.map { g in
            let json = replacing[g.report.id] ?? g.json, down = g.report.status == .down
            return (g.report.id, { _ in if down { throw Unread() }; return json })
        }, uniquingKeysWith: { a, _ in a })
    }

    func coordinator(_ got: [Gathered], replacing: [String: JSON] = [:], timeout: Double, note: String, question: String, wordingOnly: Bool = false) -> AdviceCoordinator {
        AdviceCoordinator(model: (mayAsk(question) ? model : nil).map { NotedModel(inner: wordingOnly ? ($0 as? ChoosesEffort)?.withoutThinking() ?? $0 : $0, note: note) }, consent: consent, gate: gate, sources: sources(got, replacing: replacing), clock: now, timeZone: timeZone, region: region, timeout: timeout)
    }

    /// The question itself goes to the model too. A private one only with consent for what it is about.
    func mayAsk(_ question: String) -> Bool { !(holdModel?() ?? false) && (consent.effective()[Sensitivity.category(of: question, default: "general")] ?? false) }
    /// True while no model may be asked, whatever the consent says (after a safety card). Set once at start-up.
    public var holdModel: (@Sendable () -> Bool)?
    /// The verified numbers for a crisis text that names none. Set once at start-up.
    public var helplines: @Sendable () -> [String] = { [] }

    // MARK: what should I do today

    func dayAnswer(_ q: AdviceQuestion, _ got: [Gathered]) async -> AdviceAnswer {
        let t = now(), speech = self.speech, reports = got.map(\.report)
        let plan = DayPlanner.plan(reports, now: t, timeZone: timeZone, hidden: hiddenStore.hidden(at: t))
        lock.withLock { lastPlan = plan }
        if let bad = storedCrisis(plan.top + [plan.backlog, plan.next].compactMap { $0 }) { return crisisCard(bad, "stored_text") }

        if let release = q.release, let a = await streamedDay(q, got, plan, release) { return a }

        // The wording: the model's when it kept the engine's items and order, code's otherwise.
        let cons = consent.effective()
        var phrased: [String]?, result: AdviceResult?, k = 0
        if model != nil, mayAsk(q.text), let n = DayPack.phraseable(plan.top, consent: cons) {
            k = n
            let shown = Array(plan.top.prefix(n))
            var replacing: [String: JSON] = [:]
            func facts(_ id: String) -> [Fact] { reports.first { $0.id == id && $0.status == .ready }?.facts ?? [] }
            if !facts("momentum").isEmpty { replacing["momentum"] = DayPack.tasks(facts("momentum"), top: shown, consent: cons, words: words, now: t) }
            if !facts("crm_hub").isEmpty { replacing["crm_hub"] = DayPack.deadlines(facts("crm_hub"), top: shown, words: words, now: t) }
            let r = await coordinator(got, replacing: replacing, timeout: dayModelTimeout, note: ModelNote.day(shown.count), question: q.text, wordingOnly: true)
                .advise(AdviceRequest(text: q.text, domains: ["planning"], voice: q.voice, history: q.history.map { ($0.role, $0.content) }, turnID: q.turnID))
            result = r; phrased = DayPack.accepted(r, items: shown)
        }

        let down = reports.filter { $0.status == .down }.map(\.id)
        let withheld = heldBack(result, reports, cons)
        let healthHeld = withheld.contains { $0.category == "health" }
        let question = speech.question(plan)
        let frame = plan.overload.map(speech.frame)
        let template = plan.top.enumerated().map { speech.sentence($0.element, place: $0.offset) }
        var usedModel = false

        // Fit the cap: the third item goes first, then the frame; the used line always stays.
        func compose(items: Int, frame f: DaySpeech.Line?, model useModel: Bool) -> [DaySpeech.Line] {
            var lines: [DaySpeech.Line] = [f].compactMap { $0 }
            if plan.top.isEmpty { lines += clearDay(plan, reports) }
            if useModel, let p = phrased { lines += p.map { DaySpeech.Line(text: $0, category: "startup") } + template[k...].prefix(max(0, items - k)) } else { lines += template.prefix(items) }
            lines += down.filter { DaySpeech.engineSources.contains($0) || $0 == "vitalis" }.prefix(2).map { DaySpeech.Line(text: DaySpeech.downLine($0), category: "general") }
            // A birthday or anniversary within days, without the name. Code says it; it is relationship data and is not replayed to a model.
            lines += reports.filter { $0.id == "rituals" }.flatMap(\.facts).filter { $0.kind == .personalDate }.prefix(1).map { DaySpeech.Line(text: $0.text, category: $0.category, isPrivate: true) }
            lines += DaySpeech.ordersLine(plan)
            let sources = Set(plan.top.prefix(items).flatMap(\.components) + (plan.overload == nil ? [] : ["momentum"]) + (useModel ? (result?.pack?.items.filter { result!.cited.contains($0.cid) }.map(\.source) ?? []) : []))
            let used = DaySpeech.usedLine(Array(q.remindersNamed ? sources.subtracting(["momentum"]) : sources), healthHeld: healthHeld)
            if !used.isEmpty { lines.append(.init(text: used, category: "general")) }
            if let question { lines.append(.init(text: question, category: "general", isPrivate: plan.top.first?.privateTitle ?? false)) }
            return lines
        }
        func fits(_ l: [DaySpeech.Line]) -> Bool { DaySpeech.wordCount(l.map(\.text)) <= T.maxWords }
        var shown = plan.top.count
        var lines = compose(items: shown, frame: frame, model: phrased != nil)
        usedModel = phrased != nil && fits(lines)
        if !usedModel {
            lines = compose(items: shown, frame: frame, model: false)
            if !fits(lines), shown == T.maxItems { shown = 2; lines = compose(items: 2, frame: frame, model: false) }
            if !fits(lines), frame != nil { lines = compose(items: shown, frame: nil, model: false) }
        }

        let flags = (result?.flags ?? []) + (result != nil && !usedModel ? ["code_wording"] : [])
        openSession(plan, shown: Array(plan.top.prefix(shown)), question: question)
        let uses = used(plan, result, withheld, usedModel: usedModel, spoken: shown)
        return finish(lines, kind: usedModel ? .model : .rulesOnly, consent: cons, uses: uses, modelCalls: result?.modelCalls ?? 0, flags: flags,
                      citations: usedModel ? citations(result) : [], extra: details(Array(plan.top.prefix(shown)), speech), usedLine: ownerView(result, plan, reports, withheld))
    }

    /// A stored text that the crisis rules flag is never read out: the fixed card takes the place of the whole answer.
    private func storedCrisis(_ items: [Insight]) -> String? {
        items.flatMap { [$0.title, $0.eventTitle ?? "", $0.org ?? ""] }.first { TextGuard.crisisHit([$0]) != nil || PassiveIdeation.matches($0) }
    }

    /// "Nothing is due and nothing is slipping." plus what is empty, plus one thing to do: an old item, the next reminder, or how to name one.
    func clearDay(_ plan: DayPlan, _ reports: [ComponentReport]) -> [DaySpeech.Line] {
        let unread = reports.contains { DaySpeech.engineSources.contains($0.id) && $0.status == .down }
        var out = [DaySpeech.Line(text: unread ? "Nothing is due in what I could read." : plan.orders > 0 ? "Nothing else is due and nothing is slipping." : "Nothing is due and nothing is slipping.", category: "general")]
        let empty = DaySpeech.engineSources.filter { id in reports.contains { $0.id == id && $0.status == .empty } }.compactMap { DaySpeech.sourceWord[$0] }
        if !empty.isEmpty { out.append(.init(text: "Your \(DaySpeech.list(empty)) \(empty == ["reminders"] || empty.count > 1 ? "are" : "is") empty.", category: "general")) }
        if let b = plan.backlog { out.append(speech.sentence(b, place: nil)) } else if let n = plan.next { out.append(speech.ahead(n)) }
        else if empty.contains("reminders"), plan.orders == 0 { out.append(.init(text: DaySpeech.pickOne, category: "general")) }
        return out
    }

    /// The figures and reasons that speech leaves out, for the screen.
    func details(_ items: [Insight], _ speech: DaySpeech) -> [String] {
        items.map { x in
            if x.kind == .spendSpike { return "Spending, \(x.title): \(JournalProvider.amount(x.amounts["week"] ?? 0)) in 7 days; your usual week is \(JournalProvider.amount((x.amounts["usual"] ?? 0).rounded()))." }
            return "\(x.kind == .healthPending ? "Vitalis" : DaySpeech.capital(x.kind == .decisionReview ? PlainText.line(x.title) : speech.title(x))): \(DaySpeech.list(speech.reasons(x)))."
        }
    }

    // MARK: advice about one thing

    func generalAnswer(_ q: AdviceQuestion, _ got: [Gathered]) async -> AdviceAnswer {
        lock.withLock { lastPlan = nil }
        let handed = HandedOver()
        let r = await coordinator(got, timeout: RuleTimeout.general, note: ModelNote.general(q.text), question: q.text)
            .advise(AdviceRequest(text: q.text, domains: IntentClassifier.domains(for: q.text), sensitivities: IntentClassifier.sensitivities(for: q.text), voice: q.voice,
                                  history: q.history.map { ($0.role, $0.content) }, turnID: q.turnID, release: q.release.map { release in
                                      { s in
                                          let whole = s.lead.isEmpty ? s.text : s.lead + " " + s.text, plain = Self.plain(whole)
                                          guard await release(plain) else { return false }
                                          handed.add(plain); return true
                                      } }))
        if r.streamed?.end == .blocked { return blocked(handed.lines, r) }
        if r.kind == "fixed" { return AdviceAnswer(kind: .fixed, spoken: [r.text], screen: r.text, modelCalls: r.modelCalls, isPrivate: true, flags: r.flags) }
        let reports = got.map(\.report), cons = consent.effective(), withheld = heldBack(r, reports, cons)
        // Which of the user's lists it drew on is in "advice used"; behind every answer it is noise. What was held back is still said.
        let line = DaySpeech.usedLine([], healthHeld: withheld.contains { $0.category == "health" })
        let uses = (r.pack?.items.map { ContextUse(source: $0.source, ref: $0.ref, category: $0.category, included: true) } ?? []) + withheld
        if r.kind == "answer" {
            if let s = r.streamed {
                let rest = Self.plain(s.rest), more = s.end == .stopped ? [] : [rest, line].filter { !$0.isEmpty }
                var a = AdviceAnswer(kind: .model, spoken: handed.lines + more, screen: Self.uncited(r.text), citations: citations(r), usedLine: r.pack.map(ContextPack.renderOwnerView) ?? "", uses: uses,
                                     modelCalls: r.modelCalls, isPrivate: r.categories.contains(where: Sensitivity.isPrivate) || HealthGate.healthFlavoured(r.text), flags: r.flags)
                a.streamed = .init(count: handed.lines.count, rest: q.voice ? more.joined(separator: " ") : Self.uncited(s.rest))
                return a
            }
            var r = r
            r.text = ClaimLint.clean(r.text)
            let plain = Self.plain(r.text)
            let isPrivate = r.categories.contains(where: Sensitivity.isPrivate) || HealthGate.healthFlavoured(r.text)
            return AdviceAnswer(kind: .model, spoken: [plain, line].filter { !$0.isEmpty }, screen: Self.uncited(r.text), citations: citations(r), usedLine: r.pack.map(ContextPack.renderOwnerView) ?? "", uses: uses,
                                modelCalls: r.modelCalls, isPrivate: isPrivate, flags: r.flags)
        }
        // A question about the body is not answered with the day's tasks.
        if Sensitivity.category(of: q.text, default: "general") == "health", !(cons["health"] ?? false), !DayAdviceCue.matches(q.text), Self.choice.firstMatch(in: q.text, range: NSRange(q.text.startIndex..., in: q.text)) == nil {
            return finish([.init(text: "That is a health question. I keep those from the model, so I have no answer. Vitalis is the place for it.", category: "general")], kind: .rulesOnly, consent: cons, uses: uses,
                          modelCalls: r.modelCalls, flags: r.flags + ["health_question"], citations: [], extra: [], usedLine: "")
        }
        // No usable model answer: what the data says, by code, and no advice pretended.
        let t = now(), plan = DayPlanner.plan(reports, now: t, timeZone: timeZone, hidden: hiddenStore.hidden(at: t))
        if let bad = storedCrisis(plan.top + [plan.next].compactMap { $0 }) { return crisisCard(bad, "stored_text") }
        lock.withLock { lastPlan = plan }
        openSession(plan, shown: plan.top, question: nil)
        var lines = [DaySpeech.Line(text: "I can't give advice on that without the language model. This is what matters today.", category: "general")]
        lines += plan.top.isEmpty ? clearDay(plan, reports) : plan.top.enumerated().map { speech.sentence($0.element, place: $0.offset) }
        lines += reports.filter { $0.status == .down }.prefix(2).map { .init(text: DaySpeech.downLine($0.id), category: "general") }
        let used = DaySpeech.usedLine(Array(Set(plan.top.flatMap(\.components))), healthHeld: withheld.contains { $0.category == "health" })
        if !used.isEmpty { lines.append(.init(text: used, category: "general")) }
        return finish(lines, kind: .rulesOnly, consent: cons, uses: uses, modelCalls: r.modelCalls, flags: r.flags + ["code_wording"], citations: [],
                      extra: [AnswerChecks.renderRulesOnly(r.pack)], usedLine: r.pack.map(ContextPack.renderOwnerView) ?? "")
    }
    /// "The deck or a run first?" is about the day, although one half of it is exercise.
    private static let choice = try! NSRegularExpression(pattern: #"\b(?:or|ya)\b.*\b(?:first|pehle|before|today|aaj|now|abhi|instead)\b|\b(?:first|pehle|aaj|today)\b.*\b(?:or|ya)\b|\bya pehle\b"#, options: [.caseInsensitive])
    private enum RuleTimeout { static let general = 150.0 }

    /// The spoken form: no citation marks, nothing that reads badly aloud.
    public static func plain(_ s: String) -> String { SpokenTextScrub.scrub(AnswerChecks.stripCites(s, valid: []).0) }

    /// The screen form: the marks "[c1]" point at a list nobody sees. `citations` keeps them.
    static func uncited(_ s: String) -> String { AnswerChecks.stripCites(s, valid: []).0 }

    /// Something of a streamed answer must not be said. What was said is corrected; nothing of it goes to a model again.
    func blocked(_ said: [String], _ r: AdviceResult) -> AdviceAnswer {
        let lines = said + [HealthStream.correctionLine]
        var a = AdviceAnswer(kind: .fixed, spoken: lines, screen: lines.joined(separator: " "), modelCalls: r.modelCalls, isPrivate: true, flags: r.flags, replayLines: [])
        a.streamed = .init(count: said.count, rest: "", blocked: true)
        return a
    }

    // MARK: finishing

    func finish(_ lines: [DaySpeech.Line], kind: AdviceAnswer.Kind, consent: [String: Bool], uses: [ContextUse], modelCalls: Int, flags: [String],
                        citations: [AdviceAnswer.Citation], extra: [String], usedLine: String, action: AdviceAction? = nil) -> AdviceAnswer {
        let spoken = lines.map { SpokenTextScrub.scrub($0.text) }
        // A later model turn may see only lines whose category it may see, and never a private title or a health count.
        let replay = zip(lines, spoken).filter { l, _ in !l.isPrivate && (consent[l.category] ?? false) }.map(\.1)
        return AdviceAnswer(kind: kind, spoken: spoken, screen: (spoken + extra.filter { !$0.isEmpty }).joined(separator: "\n"), citations: citations, usedLine: usedLine, uses: uses,
                            modelCalls: modelCalls, isPrivate: replay.count != lines.count, flags: flags, replayLines: replay, action: action)
    }

    func citations(_ r: AdviceResult?) -> [AdviceAnswer.Citation] {
        guard let r, let pack = r.pack else { return [] }
        return pack.items.filter { r.cited.contains($0.cid) }.map { .init(id: $0.cid, source: $0.source, text: $0.text) }
    }

    /// What stayed private: what the pack withheld when a model was asked, else what it would have withheld.
    func heldBack(_ r: AdviceResult?, _ reports: [ComponentReport], _ cons: [String: Bool]) -> [ContextUse] {
        if let pack = r?.pack { return pack.withheld.map { ContextUse(source: $0.source, ref: $0.ref, category: $0.category, included: false) } }
        var seenHealth = false
        return reports.flatMap(\.facts).filter { f in
            guard !(cons[f.category] ?? false) else { return false }
            if f.source == "vitalis" { defer { seenHealth = true }; return !seenHealth }     // one count line, as in the pack
            return true
        }.map { ContextUse(source: $0.source, ref: $0.source == "vitalis" ? "today" : $0.id, category: $0.category, included: false) }
    }

    func used(_ plan: DayPlan, _ r: AdviceResult?, _ withheld: [ContextUse], usedModel: Bool, spoken: Int) -> [ContextUse] {
        plan.top.prefix(spoken).map { ContextUse(source: $0.component, ref: "\($0.kind.rawValue):\($0.id)", category: $0.category, included: true) }
            + (r?.pack?.items.map { ContextUse(source: $0.source, ref: $0.ref, category: $0.category, included: true) } ?? []) + withheld
    }

    func ownerView(_ r: AdviceResult?, _ plan: DayPlan, _ reports: [ComponentReport], _ withheld: [ContextUse]) -> String {
        if let p = r?.pack { return ContextPack.renderOwnerView(p) }
        let counts = Dictionary(grouping: withheld, by: \.category).map { ($0.key, $0.value.count) }.sorted { $0.0 < $1.0 }
        let read = DaySpeech.engineOrder(reports.filter { $0.status == .ready }.map(\.id)).compactMap { DaySpeech.sourceWord[$0] }
        let empty = DaySpeech.engineOrder(reports.filter { $0.status == .empty }.map(\.id)).compactMap { DaySpeech.sourceWord[$0] }
        let down = reports.filter { $0.status == .down }.map { DaySpeech.sourceWord[$0.id] ?? $0.id }
        return "I read: \(read.isEmpty ? "nothing" : read.joined(separator: ", "))" + (empty.isEmpty ? "" : "; empty: \(empty.joined(separator: ", "))")
            + (counts.isEmpty ? "" : "; withheld: " + counts.map { "\($0.1) \($0.0)" }.joined(separator: ", ")) + (down.isEmpty ? "" : "; not reachable right now: \(down.joined(separator: ", "))") + "."
    }

    // MARK: follow-ups

    func openSession(_ plan: DayPlan, shown: [Insight], question: String?) {
        var s = AdviceSession(ranked: plan.ranked, spoken: shown.map(\.id), batch: shown.map(\.id), focus: shown.count == 1 ? shown[0].id : nil, pending: nil,
                              expires: now().addingTimeInterval(T.sessionSeconds))
        if plan.top.isEmpty, let b = plan.backlog ?? plan.next { s.ranked.append(b); s.spoken = [b.id]; s.batch = [b.id] }
        if question != nil { s.pending = pending(plan) }
        s.offersStop = question == DaySpeech.offerToStop
        lock.withLock { session = s }
    }

    private func pending(_ plan: DayPlan) -> AdviceSession.Pending? {
        if let o = plan.overload { return .nameMoves(o.movable) }
        guard let x = plan.top.first else { return plan.backlog.map { .pickBacklog($0.id) } }
        switch x.kind {
        case .stalledDeal: return .followUpFor(x.id)
        case .appDeadline where x.noNextStep: return .firstStep(x.id)
        case .clash: return x.slips < T.slipping && !x.signals.contains(.ignored) ? x.eventEnd.map { .moveAfter(x.id, $0) } : nil
        default: return nil
        }
    }

    /// A change that runs at once. The pipeline says what it did, so this says nothing.
    private func run(_ action: AdviceAction, about x: Insight?) -> AdviceAnswer {
        var a = say("", about: x, action: action)
        a.spoken = []; a.screen = ""; a.replayLines = []
        return a
    }

    /// A short code-built line. No model is asked in a follow-up.
    private func say(_ text: String, about x: Insight? = nil, action: AdviceAction? = nil) -> AdviceAnswer {
        let line = DaySpeech.Line(text: text, category: x?.category ?? "general", isPrivate: x.map { $0.privateTitle || Sensitivity.isPrivate($0.category) } ?? false)
        return finish([line], kind: .rulesOnly, consent: consent.effective(), uses: x.map { [ContextUse(source: $0.component, ref: "\($0.kind.rawValue):\($0.id)", category: $0.category, included: true)] } ?? [],
                      modelCalls: 0, flags: ["follow_up"], citations: [], extra: [], usedLine: "", action: action)
    }

    private func followUp(_ text: String, _ old: AdviceSession) async -> AdviceAnswer {
        var s = old
        s.expires = now().addingTimeInterval(T.sessionSeconds)
        let was = s.pending
        s.pending = nil; s.offersStop = false
        defer { let end = s; lock.withLock { session = end } }
        guard let f = FollowUp.parse(text) else { return say("I did not follow. Nothing was changed.") }

        func target(_ raw: String, _ verb: AdviceSession.FollowUpVerb) -> (Insight?, AdviceAnswer?) {
            switch s.resolve(raw) {
            case let .one(id): s.focus = id; return (s.item(id), nil)
            default: break
            }
            if case .which = was { return (nil, say("I still can't tell which one, so I changed nothing.")) }
            s.pending = .which(verb)
            return (nil, say("Which one: \(DaySpeech.list(s.batchItems.map { $0.kind == .healthPending ? "the Vitalis count" : $0.kind == .spendSpike ? "the spending" : speech.title($0) }, "or"))?", about: s.batchItems.first { $0.privateTitle }))
        }
        func act(_ verb: AdviceSession.FollowUpVerb, _ raw: String) -> AdviceAnswer {
            if verb == .why, s.resolve(raw) == .ask, let first = s.batchItems.first {
                s.focus = first.id      // the talk is about this one now, so "push that" means it
                return why(first, prefix: s.batch.count > 1 ? "About the first one: " : "")
            }
            let (x, ask) = target(raw, verb)
            guard let x else { return ask ?? say("That one is gone. Nothing was changed.") }
            switch verb {
            case .why: return why(x, prefix: "")
            case .done: return done(x, &s)
            case .push: return push(x, &s)
            case .skip:
                hiddenStore.hide(x.id, until: words.startOfDay(now(), plus: 1))
                s.ranked.removeAll { $0.id == x.id }; s.batch.removeAll { $0 == x.id }; s.focus = nil
                return say("Okay, I will leave that out until tomorrow.", about: x)
            case .drop: return drop(x)
            }
        }

        switch f {
        case .why(let r): return act(.why, r)
        case .done(let r): return act(.done, r)
        case .push(let r): return act(.push, r)
        case .skip(let r): return act(.skip, r)
        case .drop(let r): return act(.drop, r)
        case .whatElse: return whatElse(&s)
        case .start(let r):
            let (x, ask) = target(r, .why)
            guard let x else { s.pending = nil; return ask ?? say("Nothing was changed.") }
            return say("Okay, \(x.kind == .healthPending ? "that one" : speech.title(x)) first.", about: x)
        case .name(let r):
            if case let .which(verb) = was { return act(verb, r) }
            if case let .firstStep(id) = was, let x = s.item(id) {
                let step = PlainText.line(text, max: 120).trimmingCharacters(in: CharacterSet(charactersIn: " .!"))
                return say("I will remind you to \(DaySpeech.title(step)), for \(speech.title(x)).", about: x, action: .createTask(title: step, due: firstStepTime(before: x.due)))
            }
            return say("I did not follow. Nothing was changed.")
        case .no: return say("Okay.")
        case .yes, .moveIt: return yes(was, &s)
        case .today:
            guard let x = s.focusOrTop else { return say("Okay.") }
            s.focus = x.id; return say("Okay, \(speech.title(x)) stays on today.", about: x)
        case .smaller: return say("Tell me the smaller step as a reminder, and then drop this one.")
        case .changeTime: return say("Say move it, and the time that suits you.")
        }
    }

    private func yes(_ was: AdviceSession.Pending?, _ s: inout AdviceSession) -> AdviceAnswer {
        switch was {
        case let .confirmMove(id):
            guard let x = s.item(id) else { break }
            return move(x)
        case let .nameMoves(ids):
            let items = ids.compactMap { s.item($0) }
            guard !items.isEmpty else { break }
            let names = items.prefix(4).map { speech.title($0) } + (items.count > 4 ? ["\(items.count - 4) more"] : [])
            return say("I would move \(DaySpeech.list(names)) to tomorrow.", about: items.first { $0.privateTitle }, action: .rescheduleTasksByOneDay(ids: items.compactMap { FactID.uuid($0.id) }))
        case let .followUpFor(id):
            guard let x = s.item(id) else { break }
            return say("A follow-up with \(speech.org(x)), tomorrow at \(words.time(tomorrow(at: nil))).", about: x, action: .createTask(title: "Follow up with \(speech.org(x))", due: tomorrow(at: nil)))
        case let .moveAfter(id, end):
            guard let x = s.item(id), let u = FactID.uuid(x.id) else { break }
            return run(.rescheduleTask(id: u, title: x.title, to: end), about: x)
        case let .logContact(id, name): return run(.logContact(contactID: id, name: name), about: nil)
        case let .pickBacklog(id):
            guard let x = s.item(id) else { break }
            s.focus = x.id; return say("Okay, \(speech.title(x)).", about: x)
        case .firstStep: s.pending = was; return say("Tell me the step in a few words.")
        default: break
        }
        return say("Nothing was changed.")
    }

    private func why(_ x: Insight, prefix: String) -> AdviceAnswer {
        var parts = speech.reasons(x)
        while parts.count > 1, DaySpeech.wordCount([prefix, DaySpeech.list(parts)]) > T.whyWords { parts.removeLast() }
        let line = prefix + DaySpeech.list(parts) + "."
        return say(DaySpeech.capital(line), about: x)
    }

    private func whatElse(_ s: inout AdviceSession) -> AdviceAnswer {
        let rest = s.ranked.filter { !s.spoken.contains($0.id) }
        let next = DayPlanner.select(rest, limit: T.maxItems)
        guard !next.isEmpty else { return say("That is everything that matters today." + (rest.isEmpty ? "" : " Smaller things are on screen.")) }
        s.spoken += next.map(\.id); s.batch = next.map(\.id); s.focus = next.count == 1 ? next[0].id : nil
        if let bad = storedCrisis(next) { return crisisCard(bad, "stored_text") }
        let lines = next.map { speech.sentence($0, place: nil) }
        return finish(lines, kind: .rulesOnly, consent: consent.effective(), uses: next.map { ContextUse(source: $0.component, ref: "\($0.kind.rawValue):\($0.id)", category: $0.category, included: true) },
                      modelCalls: 0, flags: ["follow_up"], citations: [], extra: details(next, speech), usedLine: "")
    }

    private func done(_ x: Insight, _ s: inout AdviceSession) -> AdviceAnswer {
        if x.isTask, let id = FactID.uuid(x.id) { return run(.completeTask(id: id, title: x.title), about: x) }
        switch x.kind {
        case .appDeadline: return say("An application has no done. Tell me its new status instead.", about: x)
        case .stalledDeal: return say("A deal has no done. Tell me the stage it moved to instead.", about: x)
        case .decisionReview: return say("Tell me whether that decision was right or wrong.", about: x)
        case .healthPending: return say("That belongs in Vitalis. Open it there.", about: x)
        default: return say("There is nothing to finish there.", about: x)
        }
    }

    private func push(_ x: Insight, _ s: inout AdviceSession) -> AdviceAnswer {
        switch x.kind {
        case .appDeadline: return say("That date is not mine to move. I can move your reminder for it.", about: x)
        case .healthPending: return say("That belongs in Vitalis. Open it there.", about: x)
        case .clash where x.eventEnd != nil: return say("What time should it move to? Say move it, and the time.", about: x)
        default: break
        }
        guard x.isTask else { return say("There is no date to move there.", about: x) }
        if x.slips >= T.slipping {
            s.pending = .confirmMove(x.id)
            return say("That would be move number \(x.slips + 1). Move it, or drop it?", about: x)
        }
        return move(x)
    }
    private func move(_ x: Insight) -> AdviceAnswer {
        guard let id = FactID.uuid(x.id) else { return say("Nothing was changed.") }
        return run(.rescheduleTask(id: id, title: x.title, to: tomorrow(at: x.due)), about: x)
    }

    private func drop(_ x: Insight) -> AdviceAnswer {
        guard x.isTask, let id = FactID.uuid(x.id) else { return say("I can only drop a reminder, and that is not one.", about: x) }
        return say("Drop \(speech.title(x))? It needs your approval.", about: x, action: .deleteTask(id: id, title: x.title))
    }

    /// Tomorrow at the same time of day, or in the morning when there was none.
    private func tomorrow(at due: Date?) -> Date {
        let day = words.startOfDay(now(), plus: 1)
        let c = due.map { words.calendar.dateComponents([.hour, .minute], from: $0) }
        return words.calendar.date(bySettingHour: c?.hour ?? T.morningHour, minute: c?.minute ?? 0, second: 0, of: day) ?? day.addingTimeInterval(9 * 3600)
    }
    /// Tomorrow morning, or in an hour when the deadline comes first. Without room for either, no time: the user is asked by the pipeline.
    private func firstStepTime(before deadline: Date?) -> Date? {
        let morning = tomorrow(at: nil)
        guard let deadline, deadline <= morning else { return morning }
        let soon = now().addingTimeInterval(3600)
        return soon < deadline ? soon : nil
    }

    /// After a change ran: read everything again and say only what comes next.
    public func afterAction(_ action: AdviceAction, succeeded: Bool) async -> AdviceAnswer? {
        guard succeeded else { return nil }
        let before = lock.withLock { session }
        let t = now(), reports = await gather("").map(\.report)
        let plan = DayPlanner.plan(reports, now: t, timeZone: timeZone, hidden: hiddenStore.hidden(at: t))
        if storedCrisis(plan.top) != nil { return nil }
        lock.withLock { lastPlan = plan }
        openSession(plan, shown: Array(plan.top.prefix(1)), question: nil)
        if case let .completeTask(id, _) = action, let x = before?.item("task:" + FactID.compact(id.uuidString)), let contact = x.contactID, x.signals.contains(.dealBlocker) {
            let name = x.org ?? x.contactName ?? ""
            lock.withLock { session?.pending = .logContact(id: contact, name: name) }
            return say("Log it as contact with \(DaySpeech.title(name))?", about: x)
        }
        guard let next = plan.top.first else { return say("Nothing else is pressing.") }
        let what = next.kind == .healthPending ? DaySpeech.healthLine(next.counts) : next.isTask || next.kind == .appDeadline ? "Next is \(speech.title(next))." : speech.sentence(next, place: nil).text
        return say(what, about: next)
    }
}

/// Resumes a continuation exactly once, whoever comes first.
private final class Once<V: Sendable>: @unchecked Sendable {
    private let lock = NSLock(); private var c: CheckedContinuation<V?, Never>?
    init(_ c: CheckedContinuation<V?, Never>) { self.c = c }
    func done(_ v: V?) {
        let k = lock.withLock { () -> CheckedContinuation<V?, Never>? in let k = c; c = nil; return k }
        k?.resume(returning: v)
    }
}
