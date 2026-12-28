import Foundation
import JarvisCore
import JarvisCommands
import JarvisLLM
import JarvisPlan
import JarvisScheduler
import JarvisSuite
import ConsoleCore

/// What a door brings for several requests in one sentence. Without a host the app's own commands are not on offer.
public struct PlanDoor: Sendable {
    /// nil: the configured model of this Mac, or none.
    public var model: (any PlanModel)?
    public var commands: [any Command]
    public var host: (any CommandHost)?
    public struct State: Sendable {
        /// nil = unknown, and then nothing is confirmed by voice.
        public var locked: Bool?, inCall: Bool?
        public var killSwitch: Bool, tainted: Bool, noisy: Bool
        public init(locked: Bool? = nil, inCall: Bool? = nil, killSwitch: Bool = SuiteSwitches.load(path: SuiteWiring.switchesPath()).killSwitch, tainted: Bool = false, noisy: Bool = false) {
            self.locked = locked; self.inCall = inCall; self.killSwitch = killSwitch; self.tainted = tainted; self.noisy = noisy
        }
    }
    /// Read for every plan, and again before it runs.
    public var state: @Sendable () async -> State
    public init(model: (any PlanModel)? = nil, commands: [any Command] = [], host: (any CommandHost)? = nil, state: @escaping @Sendable () async -> State = { State() }) {
        self.model = model; self.commands = commands; self.host = host; self.state = state
    }
}

/// "Add a task to send the report by Friday, move the plumber to Monday and read me my day."
///
/// Comes after crisis, health and the door's own commands, and before everything that takes one request at a time. Once it has taken a sentence,
/// the sentence never goes on to code that would do a part of it.
final class PlanRouter: UtteranceRouter, @unchecked Sendable {
    static let window: TimeInterval = 600
    static let privateWords = "I would have to show that sentence to the model, and it may not see it. Nothing was done. Please say them one at a time."
    static let whichOne = "Which of them? Say it with its name, or say undo to take back all of it."
    static let left = "All right. Nothing was done."

    private let runtime: Runtime, log: LogRouter, door: PlanDoor, dialogue: Dialogue?, planner: Planner?
    private struct Question { let plan: ValidPlan, words: String, digest: String, lines: [String], channel: TurnChannel, until: Date }
    private struct Last { let undo: PlanUndo, mark: String, until: Date }
    private let lock = NSLock()
    private var _question: Question?, _last: Last?, _said: [String] = []

    init(runtime: Runtime, log: LogRouter, door: PlanDoor, dialogue: Dialogue? = nil) {
        self.dialogue = dialogue
        self.runtime = runtime; self.log = log; self.door = door
        let model = door.model ?? LANPlanModel.connect(config: LLMConfig.loadChecked(testMode: runtime.options.testMode, offline: runtime.options.offline).config)
        planner = model.map { Planner(model: $0) }
    }

    private var now: Date { runtime.clock.now() }
    private func takeQuestion() -> Question? { lock.withLock { defer { _question = nil }; return _question } }
    private var last: Last? { get { lock.withLock { _last } } set { lock.withLock { _last = newValue } } }
    /// Is what Jarvis said last from here? Then a "yes" or a correction is about it.
    private var mine: Bool { let l = runtime.replyHistory().last?.reply.answerLines; return l != nil && l == lock.withLock { _said } }

    func route(_ raw: String) async -> RoutedReply? {
        let r = await turn(raw)
        if let r { lock.withLock { _said = r.lines }; await runtime.pipeline.dropQuestion() }
        return r
    }

    /// Several changes the model read and code checked (`BrainRouter`).
    /// `direct`: every step was asked for in so many words and can be taken back together, so it is done like a single request.
    func take(_ p: ValidPlan, words: String, direct: Bool = false) async -> RoutedReply {
        lock.withLock { _question = nil }
        let r = await offer(p, words, direct: direct)
        lock.withLock { _said = r.lines }
        await runtime.pipeline.dropQuestion()
        return r
    }
    /// The waiting question is over. true: there was one.
    func dropQuestion() -> Bool { takeQuestion() != nil }
    func context(_ raw: String) -> PlanContext {
        PlanContext(utterance: raw, now: now, timeZone: runtime.options.timeZone, tasks: [], people: [], tools: door.host == nil ? PlanCatalog.withoutCommands : PlanCatalog.tools,
                    command: PlanCatalog.rule(door.commands.isEmpty ? CommandRouter.standard : door.commands))
    }

    private func turn(_ raw: String) async -> RoutedReply? {
        let mine = mine
        if let q = takeQuestion(), mine, q.until > now {
            switch FallbackParser(resolver: TimeResolver(timeZone: runtime.options.timeZone)).parse(raw, now: now).first?.op {
            case .confirm? where q.channel != TurnChannel.current, .deny? where q.channel != TurnChannel.current:
                lock.withLock { _question = q }
                return RoutedReply(lines: ["That was asked \(q.channel == .typed ? "on screen" : "aloud"), so it is answered there."])
            case .confirm?: return RoutedReply(lines: await confirmed(q.plan, q.words))
            case .deny?, .undo?: return RoutedReply(lines: [Self.left])
            default: break
            }
        }
        if let l = last {
            if l.until <= now { last = nil }
            else if let c = Correction.parse(SpokenForms.plain(raw).text) {
                if case .undo = c {
                    // Something was changed after the plan: that is what "undo" means now.
                    guard await mark() == l.mark else { last = nil; return nil }
                    let line = await l.undo()
                    last = Last(undo: l.undo, mark: await mark(), until: l.until)       // a second "undo" finds nothing, and nothing older
                    return RoutedReply(lines: [line])
                }
                if mine { return RoutedReply(lines: [Self.whichOne]) }
            }
        }
        var ctx = context(raw)
        guard PlanCut.isSeveral(ctx) else { return nil }
        guard let planner, !runtime.modelRests else { return RoutedReply(lines: [Planner.down]) }
        guard let mayRead = runtime.mayRead, mayRead(raw) else { return RoutedReply(lines: [Self.privateWords]) }
        // A reminder the model may not see has no reference, but it still counts when the user's words fit more than one.
        var n = 0
        ctx.tasks = ((try? await runtime.store.openTasks()) ?? []).map { t in
            let shown = n < 60 && mayRead(t.title); if shown { n += 1 }
            return PlanTask(ref: shown ? "t\(n)" : nil, id: t.id, title: t.title, due: t.due)
        }
        ctx.people = await log.contacts()
        switch await planner.plan(ctx) {
        case .ask(let line): return RoutedReply(lines: [line])
        case .failed(let why): return RoutedReply(lines: [why == "model" ? Planner.down : Planner.unsure])
        case .plan(let p): return await offer(p, raw)
        }
    }

    private var trigger: CommandTrigger {
        switch DoorTurn.current?.trigger {
        case nil: return TurnChannel.current == .spoken ? .followUp : .typed
        case .pushToTalk?: return .hotkey
        case .wakeWord?: return .wakeWord
        case .followUp?: return .followUp
        }
    }
    private func verdict(_ p: ValidPlan) async -> PlanVerdict {
        let s = await door.state()
        return PlanGate.verdict(p, CommandContext(trigger: trigger, locked: s.locked, killSwitch: s.killSwitch, tainted: s.tainted, noisy: s.noisy), inCall: s.inCall)
    }

    private func offer(_ p: ValidPlan, _ raw: String, direct: Bool = false) async -> RoutedReply {
        switch await verdict(p) {
        case .refuse(let why): return RoutedReply(lines: [why + " Nothing was done."])
        case .code: return RoutedReply(lines: [PlanGate.hands + " Nothing was done."])
        case .run: return RoutedReply(lines: await run(p, raw, trigger) + PlanGate.leftOut(p))
        case .confirm where direct && p.steps.allSatisfy(\.undoable): return RoutedReply(lines: await run(p, raw, trigger) + PlanGate.leftOut(p))
        case .confirm:
            let read = PlanGate.readBack(p), digest = PlanGate.digest(p, channel: TurnChannel.current.rawValue)
            guard TurnChannel.current == .spoken else {
                let lines = read + [PlanGate.question(p) + "? Yes or no."]
                lock.withLock { _question = Question(plan: p, words: raw, digest: digest, lines: lines, channel: .typed, until: now.addingTimeInterval(120)) }
                return RoutedReply(lines: lines, asksBack: true)
            }
            guard let approvals = TurnApprovals.current else { return RoutedReply(lines: [PlanGate.unsure + " Nothing was done."]) }
            // The console's table of spoken approvals has no name for a plan. Its class for a reminder the user asks for is the one meant here: one
            // clear "yes" after the read-back. Only a plan of tier A or below gets this far.
            approvals.add(RoutedApproval(preview: PlanGate.question(p), digest: [digest], tool: "momentum.add_reminder", origin: "router") { [self] in await confirmed(p, raw).joined(separator: " ") })
            return RoutedReply(lines: read)
        }
    }

    /// After the yes. The switches may have changed since the question.
    private func confirmed(_ p: ValidPlan, _ raw: String) async -> [String] {
        guard await !door.state().killSwitch else { return [PlanGate.down + " Nothing was done."] }
        return await run(p, raw, trigger)
    }

    private func run(_ p: ValidPlan, _ raw: String, _ t: CommandTrigger) async -> [String] {
        let commands = door.commands.isEmpty ? CommandRouter.standard : door.commands
        let r = await PlanRunner(PlanHands(runtime: runtime, log: log, words: raw, commands: commands, host: door.host, trigger: t)).run(p)
        // A plan of settings alone writes no data file, so the commands of the door are told here that theirs is no longer the newest change.
        if r.undo != nil { dialogue?.othersActed() }
        if let u = r.undo { last = Last(undo: u, mark: await mark(), until: now.addingTimeInterval(Self.window)) }
        await runtime.pipeline.dropQuestion()
        return r.lines
    }

    /// Moves with every change to the reminders, the notes and the deals's lists.
    private func mark() async -> String {
        let newest = (try? await runtime.store.changes(limit: 1))?.first?.seq ?? 0
        return "\(newest)|\(log.changes)"
    }
}

extension LogRouter {
    static func plans(in routers: [UtteranceRouter]) -> PlanRouter? {
        for r in routers { if let p = r as? PlanRouter { return p }; if let s = r as? SuiteRouter, let p = plans(in: s.extra) { return p } }
        return nil
    }
}
