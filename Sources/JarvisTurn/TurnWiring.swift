import Foundation
import JarvisCore
import JarvisGuard
import JarvisScheduler
import JarvisSuite
import JarvisAdvisor
import JarvisRituals
import JarvisCommands
import KitAdvice
import ConsoleCore

/// The output gate for text a model wrote: dose and diagnosis lint, then Vitalis' rules in this process. Fails closed with a fixed line.
public enum TurnGate {
    static let vitalis = VitalisSafetyAdapter()
    public static func line(_ text: String) async -> String { await ReplyGate.gate(text, serverGated: false, vitalis: vitalis) }
    /// For tools that use the bare pipeline.
    public static func reply(_ r: Reply) async -> Reply { r.source == .model ? await r.filtered(by: line) : r }
}

/// Data that cannot be read is said to be so, once, for every step behind it: none of them may take it for an empty list or default settings.
struct DataGuard: UtteranceRouter {
    let runtime: Runtime
    func route(_ text: String) async -> RoutedReply? {
        if await runtime.dataReadable() { return nil }
        var r = RoutedReply(lines: [Pipeline.unreadableLine], privateInput: true)
        r.outcomes = [Outcome(kind: .refused, task: nil, line: Pipeline.unreadableLine)]
        return r
    }
}

/// Set-up shared by every door (app, terminal, web page). Doors call this, never `SuiteWiring.install` alone: that would leave the output gate out.
public enum TurnWiring {
    @discardableResult
    public static func install(on runtime: Runtime, allowLaunch: Bool, showDay: @escaping @Sendable () async -> Void = {},
                               access: SiblingAccess? = nil, extra: [UtteranceRouter] = [], advisor: Advising? = nil, plans: PlanDoor = PlanDoor(), brain: BrainDoor = BrainDoor(), lifelog: LifelogDoor = LifelogDoor()) -> SuiteWiring.Handles {
        let rituals = RitualDesk(runtime: runtime), talk = DialogueDesk(runtime: runtime)
        let log = LogRouter(runtime: runtime, advisor: advisor)
        // The model leads: it comes after the safety steps and the rituals, and before the rules, which answer when it cannot.
        let switches = SuiteWiring.switchesPath(on: runtime)
        let picker = (brain.picker ?? ModelPicker.configured(for: runtime)).map { NoNotePicker(picker: $0) { SuiteSwitches.load(path: switches).wellbeingHealth } }
        let services = ServicesRouter(runtime: runtime, door: plans, services: brain.services ?? Self.localServices(runtime), picker: picker)
        let lead = BrainRouter(runtime: runtime, log: log, talk: talk, advisor: advisor, door: plans, brain: brain, services: services)
        // What the rules are certain of does not wait for it.
        let sure = FollowUps(runtime: runtime, door: plans, dialogue: talk.dialogue)
        let several = PlanRouter(runtime: runtime, log: log, door: plans, dialogue: talk.dialogue)
        let rest: [any UtteranceRouter] = [lead, several, talk, log] + extra
        // Several requests in one sentence come before the code that takes one, or it would do a part of them.
        let handles = SuiteWiring.install(on: runtime, allowLaunch: allowLaunch, showDay: showDay, access: access, ahead: [HealthReminder(runtime: runtime, door: plans), services], before: [ClockRouter(runtime: runtime), rituals, ForgetThat(runtime: runtime)],
                                          extra: [sure] + rest, modules: false)
        runtime.routers.insert(ReviewKeeper(desk: rituals), at: 1)
        // Before the health hand-over: with the log switched on, it is the one record of the day.
        let life = LifelogDesk(runtime: runtime, door: lifelog)
        runtime.routers.insert(life, at: 2)
        rituals.workLogged = { [weak life] in await life?.workedToday() }
        runtime.routers.lazy.compactMap { $0 as? SuiteRouter }.first?.isListTalk = { [store = runtime.store] raw in
            if ListTalk.isErrand(raw) || Errand.read(raw, mayRead: { !HealthClauses.isUnclear($0) && !Sensitivity.isPrivate(Sensitivity.category(of: $0, default: "general")) }) != nil { return true }
            return ListTalk.about(raw, (try? await store.openTasks()) ?? []) != nil
        }
        let suite = runtime.routers.lazy.compactMap { $0 as? SuiteRouter }.first
        suite?.coach = services
        suite?.otherWork = { [weak services] in await services?.otherWork() }
        services.vitalis = { [weak suite] in await suite?.propose($0) ?? RoutedReply(lines: [SuiteRouter.unreachable], privateInput: true) }
        services.vitalisUp = { [weak suite] in suite?.access.isRunning(.vitalis) ?? false }
        let elsewhere = LastElsewhere(runtime: runtime)
        runtime.routers.insert(elsewhere, at: 2)
        // The model reads the sentence before the health hand-over and all lists of phrases, which have it when the model has not. The life log comes
        // first: what somebody did with their day is read by no model.
        let clock = ClockRouter(runtime: runtime), forget = ForgetThat(runtime: runtime)
        runtime.routers.insert(Reader(lead: lead, fixed: [{ await services.route($0) }, { await clock.route($0) }, { await rituals.route($0) }, { await forget.route($0) }, { await sure.fixed($0) }, { await log.fixed($0) }]), at: 4)
        // Before the model, which never sees a private answer and would take an older subject for the last one.
        runtime.routers.insert(LastTalk(runtime: runtime, services: services, advisor: advisor), at: 4)
        runtime.routers.insert(WaitingUndo(runtime: runtime, lead: lead, plans: several), at: 1)
        // What the rules know for certain and no model could: it never sees what is done, and it cannot hold a reminder back.
        runtime.routers.insert(ListOrders(runtime: runtime), at: 2)
        // Before the life log, to which a gym bag is exercise.
        runtime.routers.insert(RecallDesk(runtime: runtime), at: 3)
        runtime.routers.insert(PlainAsks(runtime: runtime), at: 3)
        // What Jarvis did is known from its records, never from what a model makes of the conversation.
        runtime.routers.insert(OwnDeeds(runtime: runtime, door: plans), at: 3)
        // Right behind the safety router: locked down, nothing is deleted and no yes counts, whoever would have taken the sentence.
        runtime.routers.insert(HouseRouter(runtime: runtime, dialogue: talk.dialogue), at: 1)
        // Behind the safety card and the lock-down, before everything that reads the list.
        runtime.routers.insert(DataGuard(runtime: runtime), at: 2)
        // A question, a feeling or an appointment is no note: answered here, before the life log and the hand-over to Vitalis can file it. Put in
        // last, because the places above are counted.
        if let suite, let i = runtime.routers.firstIndex(where: { $0 is LifelogDesk }) { runtime.routers.insert(HealthTalk(runtime: runtime, door: plans, services: services, suite: suite), at: i) }
        if let i = runtime.routers.firstIndex(where: { $0 is DataGuard }) { runtime.routers.insert(MisheardRouter(), at: i + 1) }
        // Last of all, so it stands right behind the lock-down and the unreadable data: before every look-up, all advice and the notes.
        if let suite, let i = runtime.routers.firstIndex(where: { $0 is DataGuard }) { runtime.routers.insert(VerdictFirst(runtime: runtime, suite: suite, switches: services.switches), at: i + 1) }
        let crmFile = (runtime.options.dataDir as NSString).appendingPathComponent("crm.sqlite")
        rituals.pipeline = { FileManager.default.fileExists(atPath: crmFile) ? await handles.crmLines() : [] }
        if let advisor { runtime.routers.append(AdviceRouter(advisor: advisor, actions: AdviceActions(runtime: runtime), dialogue: talk.dialogue)) }
        let excuse = BrainExcuse(lead: lead)
        runtime.routers.append(excuse)
        sure.next = [services] + rest + runtime.routers.compactMap { $0 as? AdviceRouter } + [excuse]
        runtime.daily = { [weak log] in await log?.emptyTrash() }
        runtime.afterTurn = { [weak talk, weak elsewhere, weak runtime] in talk?.noteReply($0); elsewhere?.noteReply($0); services.thread.turnEnded(runtime?.turns ?? 0) }
        // After a safety card the model reads nothing for a while, whatever the consent says.
        let safety = safety(on: runtime), consent = ModelReading.rule(dataDir: runtime.options.dataDir, modelURL: runtime.modelURL)
        runtime.mayRead = { safety?.keepsFromModel != true && consent($0) }
        (advisor as? AdvisorService)?.holdModel = { safety?.keepsFromModel == true }
        runtime.mayShowAhead = { !HealthClauses.isUnclear($0) && !Sensitivity.isPrivate(Sensitivity.category(of: $0, default: "general")) && !MemoryPolicy.looksSecret($0) }
        runtime.leftOut = { [weak runtime] raw, reply in services.takeNote() ?? LeftOut.check(raw, reply, previews: TurnApprovals.current?.all.map(\.preview) ?? [], mayQuote: runtime?.mayRead?(raw) ?? false) }
        runtime.replyFilter = { await TurnGate.line($0) }
        return handles
    }

    /// What "that one" means in this runtime. Shared with the door's own commands.
    public static func dialogue(on runtime: Runtime) -> DialogueDesk? {
        runtime.routers.lazy.compactMap { ($0 as? SuiteRouter)?.extra.lazy.compactMap { $0 as? DialogueDesk }.first }.first
    }

    /// The model-led understanding of this runtime.
    public static func brain(on runtime: Runtime) -> BrainRouter? {
        runtime.routers.lazy.compactMap { ($0 as? SuiteRouter)?.extra.lazy.compactMap { $0 as? BrainRouter }.first }.first
    }

    /// The way to Project Wellbeing and Momentum of this runtime.
    public static func services(on runtime: Runtime) -> ServicesRouter? { brain(on: runtime)?.services }

    /// The router every sentence passes first. It knows when the last safety card was shown.
    public static func safety(on runtime: Runtime) -> SafetyRouter? { runtime.routers.first as? SafetyRouter }

    static func waitingUndo(on runtime: Runtime) -> WaitingUndo? { runtime.routers.lazy.compactMap { $0 as? WaitingUndo }.first }

    static func orders(on runtime: Runtime) -> ListOrders? { runtime.routers.lazy.compactMap { $0 as? ListOrders }.first }

    /// The life log of this runtime.
    public static func lifelog(on runtime: Runtime) -> LifelogDesk? { runtime.routers.lazy.compactMap { $0 as? LifelogDesk }.first }

    /// The newest change that was made outside Jarvis' own files.
    static func elsewhere(on runtime: Runtime) -> LastElsewhere? { runtime.routers.lazy.compactMap { $0 as? LastElsewhere }.first }

    /// The digest, evening review and personal dates of this runtime. The app also runs its timed check (`Runtime.proactive`).
    public static func rituals(on runtime: Runtime) -> RitualDesk? { runtime.routers.lazy.compactMap { ($0 as? ReviewKeeper)?.desk }.first }
}

/// Carries the parts of a turn that do not fit through `UtteranceRouter` between `LocalBackend` and `AdviceRouter`: voice and history in,
/// the whole answer out. One per turn, task-local, so turns at different doors never see each other's.
final class AdviceTurn: @unchecked Sendable {
    @TaskLocal static var current: AdviceTurn?
    let voice: Bool
    let history: [ChatMessage]
    /// The part of it that is recent enough for the conversation (`BrainRouter`).
    let recent: [ChatMessage]?
    /// Hands a model-written answer over sentence by sentence. nil at doors that take only whole replies.
    let release: (@Sendable (String) async -> Bool)?
    private let lock = NSLock()
    private var stored: AdviceAnswer?
    private var storedTurnID: String?
    init(voice: Bool, history: [ChatMessage], recent: [ChatMessage]? = nil, release: (@Sendable (String) async -> Bool)? = nil) { self.voice = voice; self.history = history; self.recent = recent; self.release = release }
    /// The brain handed over its first sentences: what is left, and whether a rule stopped it.
    private var _handed: (rest: String, blocked: Bool)?
    var handed: (rest: String, blocked: Bool)? { get { lock.withLock { _handed } } set { lock.withLock { _handed = newValue } } }
    var answer: AdviceAnswer? { lock.lock(); defer { lock.unlock() }; return stored }
    var turnID: String? { lock.lock(); defer { lock.unlock() }; return storedTurnID }
    func finish(_ a: AdviceAnswer, turnID: String) { lock.lock(); stored = a; storedTurnID = turnID; lock.unlock() }
}

/// The task a bare "done" about advice was asked about. The question itself waits in the pipeline, which decides whether it still stands.
private final class AskedDone: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (id: UUID, action: AdviceAction, words: String)?
    var item: (id: UUID, action: AdviceAction, words: String)? { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

/// Advice at every door. The lines are the spoken form (no citation marks); `LocalBackend` shows the full screen form.
public struct AdviceRouter: UtteranceRouter {
    /// Said at a door with no approval card (terminal, web page).
    public static let approveInApp = "That change needs your approval in the app. Nothing was changed."
    let advisor: Advising
    let actions: AdviceActions
    /// Advice remembers its own items, so its answer ends any list that was read before.
    let dialogue: Dialogue?
    private let askedDone = AskedDone()
    public init(advisor: Advising, actions: AdviceActions, dialogue: Dialogue? = nil) { self.advisor = advisor; self.actions = actions; self.dialogue = dialogue }

    public func route(_ text: String) async -> RoutedReply? {
        // The pipeline would tick it off as well, but only here the advice goes on ("Log it as contact?", "Next is ...").
        if let w = askedDone.item, await actions.runtime.pipeline.takeDone(id: w.id, answer: text) {
            askedDone.item = nil
            dialogue?.listIsOver()
            let a = await actions.run(w.action, words: w.words, advisor: advisor)
            AdviceTurn.current?.finish(a, turnID: AdviceQuestion(text: text, voice: false, history: []).turnID)
            return RoutedReply(lines: a.spoken, privateInput: a.isPrivate, modelWritten: a.kind == .model)
        }
        return advisor.wants(text) ? await answer(text) : nil
    }
    func answer(_ text: String) async -> RoutedReply {
        dialogue?.listIsOver()
        let turn = AdviceTurn.current
        var q = AdviceQuestion(text: text, voice: turn?.voice ?? false, history: turn?.history ?? [], release: SplitTurn.isRest ? nil : turn?.release)
        q.remindersNamed = TurnWiring.services(on: actions.runtime)?.saidWithoutMomentum == true
        var a = await advisor.answer(q)
        // A bare "done" about advice is asked about first, like any other one word.
        if let action = a.action, case .completeTask(let id, _) = action, Pipeline.isOneWord(text), let line = await actions.runtime.pipeline.askDone(id: id, utterance: text) {
            askedDone.item = (id, action, text)
            return RoutedReply(lines: [line], privateInput: a.isPrivate, asksBack: true)
        }
        if a.kind != .fixed, a.action == nil, let services = TurnWiring.services(on: actions.runtime) {
            services.thread.note(latest: .init(about: .talk, question: text, answer: AdvisorService.plain(a.screen), at: actions.runtime.clock.now()), isAdvice: true, isPrivate: true, turn: actions.runtime.turns)
        }
        if let action = a.action {
            if !action.needsApproval { a = a.followed(by: await actions.run(action, words: text, advisor: advisor)) }
            else if turn == nil { a = a.followed(by: AdviceAnswer(kind: .rulesOnly, spoken: [Self.approveInApp], screen: Self.approveInApp)) }
        }
        turn?.finish(a, turnID: q.turnID)
        return RoutedReply(lines: a.spoken, privateInput: a.isPrivate, modelWritten: a.kind == .model)
    }
}
