import Foundation
import JarvisCore
import JarvisScheduler
import JarvisSuite
import JarvisGuard
import JarvisTrace
import JarvisAdvisor
import KitAdvice
import ConsoleCore

public final class LocalBackend: AssistantBackend, @unchecked Sendable {
    /// `reject` throws only `nothingToApprove`, so its card may go (`ApprovalGone`).
    public enum Failure: ApprovalGone, Equatable, LocalizedError {
        case nothingToApprove, changedSinceAsked
        public var errorDescription: String? { self == .nothingToApprove ? "that approval is no longer waiting" : "the change is not the one that was read back" }
    }

    let runtime: Runtime
    let store: AdviceStore?
    let region: @Sendable () -> HelplineRegion?
    /// Commands of the door itself (the app: open and close the day window). Asked after the safety cards, before anything else.
    let doorCommand: (@Sendable (String) async -> String?)?
    private let lock = NSLock()
    /// Sentences this process handed over or answered privately, so a later advice turn does not replay them to a model. Memory only.
    private var privateTexts: Set<String> = []
    /// What each answer of this process may say again to a model, by message id. Memory only.
    private var replayLines: [Int: [String]] = [:]
    private var judged: [String: Bool] = [:]
    private enum Change { case advice(AdviceAction), pipeline(TaskChange), router(RoutedApproval) }
    private struct Waiting { let change: Change; let words: String; let digest: String; let until: Date; var preview = ""; var isHealth = false }
    /// Changes shown for approval. Memory only, so a restart forgets them; each runs at most once.
    private var waiting: [String: Waiting] = [:]
    static let approvalWindow: TimeInterval = 600

    /// `runtime` must have been set up by `TurnWiring.install`. `store` gives answers the id behind "What I used".
    public init(runtime: Runtime, store: AdviceStore? = nil, region: @escaping @Sendable () -> HelplineRegion? = { nil }, doorCommand: (@Sendable (String) async -> String?)? = nil) {
        self.runtime = runtime; self.store = store; self.region = region; self.doorCommand = doorCommand
        TurnWiring.waitingUndo(on: runtime)?.onUndo { [weak self] in self?.lock.withLock { self?.waiting = [:] } }
    }

    public func reply(to text: String, source: TurnSource, history: [ConversationTurn]) async throws -> AssistantReply { try await reply(to: text, source: source, history: history, handing: nil) }

    /// An advice answer the model writes is handed over while it is written. Everything else comes back whole.
    public func reply(to text: String, source: TurnSource, history: [ConversationTurn], release: ReplyRelease) async throws -> AssistantReply {
        try await reply(to: text, source: source, history: history, handing: { TurnTrace.mark(.answerReady); return await release($0) })
    }

    /// Every reply gets its spoken form here, whoever wrote it.
    private func reply(to text: String, source: TurnSource, history: [ConversationTurn], handing: (@Sendable (String) async -> Bool)?) async throws -> AssistantReply {
        let form = SpokenForm(release: handing)
        var take: (@Sendable (String) async -> Bool)?
        if handing != nil { take = { await form.take($0) } }
        let r = try await answer(to: text, source: source, history: history, handing: take)
        return await form.finish(r, question: text, runtime: runtime)
    }

    private func answer(to text: String, source: TurnSource, history: [ConversationTurn], handing: (@Sendable (String) async -> Bool)?) async throws -> AssistantReply {
        // A medical emergency says "call now" first, with the crisis support after it when self-harm is possible.
        if let card = GuardEmergencies.card(for: text, region: region()) { return AssistantReply(text: "", crisis: card) }
        // The older word list knows a few phrases v7 does not. Both get the same v7 card; nothing is stored or sent.
        if CrisisWording.matches(text, figures: TurnWiring.safety(on: runtime)?.keepsFromModel != true) || CrisisCue.matches(text) { return AssistantReply(text: "", crisis: CrisisCopy.card(region: region())) }
        if ScreenWords.asks(text) {
            TurnReport.current?.doorLine = ScreenWords.no; TurnReport.current?.ownWords = ScreenWords.no; remember(text)
            return AssistantReply(text: ScreenWords.no)
        }
        // After the cards, which judge the words as they were heard. The conversation and what is remembered as private keep those words too.
        var heard = text
        // A sentence that is private as it was heard stays private. What needs a question is asked by `MisheardRouter`.
        if case .meant(let s) = Misheard.read(text, spoken: source == .voice), !Self.holdsPrivate(text) || Self.holdsPrivate(s) { heard = s }
        let plain = SafeWords.canonical(heard, last: runtime.replyHistory().last?.reply)
        var line = await doorCommand?(plain)
        if line == nil { line = await HouseRouter.find(in: runtime)?.command(plain) }
        if let line {
            // Code wrote the line. Neither side of a command is replayed to a model with a later question.
            TurnReport.current?.doorLine = line; TurnReport.current?.ownWords = line; remember(text)
            return AssistantReply(text: line)
        }
        let turn = AdviceTurn(voice: source == .voice, history: replayable(history), recent: replayable(history.filter { runtime.clock.now().timeIntervalSince($0.at) < BrainRouter.window }), release: handing)
        // Only a spoken request needs the approval card here; a typed guess is a plain question in the conversation.
        let logging = source == .voice ? LogTurn() : nil, asked = TurnApprovals()
        let before = WriteMark(dataDir: runtime.options.dataDir)
        let reply = await TurnChannel.$current.withValue(source == .voice ? .spoken : .typed) {
            await TurnApprovals.$current.withValue(asked) { await AdviceTurn.$current.withValue(turn) { await LogTurn.$current.withValue(logging) { await runtime.handle(heard, speak: false) } } }
        }
        TurnTrace.mark(.answerReady)
        noteWrites(since: before)
        TurnReport.current?.reply = reply
        TurnReport.current?.keepBrief(of: reply)
        if reply.privateInput, turn.answer == nil || reply.notes > 0 { remember(text) }
        guard let answer = turn.answer else {
            let shown = reply.lines.joined(separator: "\n")
            if reply.source != .model { TurnReport.current?.ownWords = shown }
            let asks = logging?.proposal.map { ProposedAction(approvalID: $0.id, tool: $0.change.tool, dataClass: .general, origin: "log", preview: $0.preview, argsDigest: $0.change.digest) }
            let proposals = (asks.map { [$0] } ?? []) + reply.outcomes.compactMap { propose($0, words: text) }
                + asked.all.map { hold(.router($0), words: text, tool: $0.tool ?? ($0.recoverable ? AdviceAction.recoverable : "memory.forget"), origin: $0.origin, preview: $0.preview, digest: AdviceAction.digest($0.digest), isHealth: $0.isHealth) }
            // Words that were handed over while they were written: only what is left comes back, and what waits for a yes.
            if let h = turn.handed, reply.notes == 0 { return AssistantReply(text: h.rest, proposals: h.blocked ? [] : proposals, blocked: h.blocked) }
            return AssistantReply(text: shown, proposals: proposals)
        }
        if let s = answer.streamed {
            let id = messageID(turn)
            if let id { keepReplay(answer, id) } else if answer.isPrivate { remember(answer.screen) }
            return AssistantReply(text: s.rest, messageID: id, blocked: s.blocked)
        }
        var shown = source == .voice ? reply.lines.joined(separator: " ") : answer.kind == .model ? await Self.gateScreen(answer.screen) : answer.screen
        if source != .voice, reply.notes > 0 { shown = reply.lines.prefix(reply.notes).joined(separator: "\n") + "\n" + shown }
        let id = messageID(turn)
        if let id { keepReplay(answer, id) } else if answer.isPrivate { remember(shown) }
        return AssistantReply(text: shown, messageID: id, proposals: answer.action.flatMap { propose($0, words: text, spoken: source == .voice) }.map { [$0] } ?? [])
    }

    // MARK: approvals

    private func propose(_ action: AdviceAction, words: String, spoken: Bool) -> ProposedAction? {
        guard action.needsApproval else { return nil }
        if spoken, case .deleteTask(let id, let title) = action { return remove(.advice(action), "delete", id, title, words) }
        return hold(.advice(action), words: words, tool: action.tool, preview: action.preview, digest: action.digest)
    }
    /// A deletion asked for by voice. The pipeline proposes one only in a spoken turn.
    private func propose(_ o: Outcome, words: String) -> ProposedAction? {
        guard let change = o.proposal else { return nil }
        let title = o.task?.title ?? ""
        switch change {
        case .delete(let id): return remove(.pipeline(change), "delete", id, title, words)
        case .forget(let id): return remove(.pipeline(change), "forget", id, title, words)
        case .deleteMany(let ids):
            // The names were in the reply just before this question.
            return hold(.pipeline(change), words: words, tool: AdviceAction.recoverable, preview: "Shall I delete \(ids.count == 1 ? "it" : "all \(ids.count) of them")", digest: AdviceAction.digest(["deleteMany"] + ids.map(\.uuidString)))
        default: return nil
        }
    }
    /// Read back as a question, so that Jarvis hearing itself is no new order. What "restore ..." could not find by its name keeps the button.
    private func remove(_ change: Change, _ verb: String, _ id: UUID, _ title: String, _ words: String) -> ProposedAction {
        hold(change, words: words, tool: TaskMatcher.tokens(title).isEmpty ? "momentum.delete_task" : AdviceAction.recoverable, preview: "Shall I \(verb) \"\(title)\"", digest: AdviceAction.digest([verb, id.uuidString, title]))
    }
    private func hold(_ change: Change, words: String, tool: String, origin: String = "advisor", preview: String, digest: String, isHealth: Bool = false) -> ProposedAction {
        let id = UUID().uuidString, now = runtime.clock.now()
        let w = Waiting(change: change, words: words, digest: digest, until: now.addingTimeInterval(Self.approvalWindow), preview: preview, isHealth: isHealth)
        lock.lock(); waiting = waiting.filter { $0.value.until > now }; waiting[id] = w; lock.unlock()
        return ProposedAction(approvalID: id, tool: tool, dataClass: isHealth ? .health : .general, origin: origin, preview: preview, argsDigest: digest)
    }
    private func take(_ id: String) -> Waiting? { lock.lock(); defer { lock.unlock() }; return waiting.removeValue(forKey: id) }

    /// "Undo" goes to whoever changed something last. The commands of the door keep their own way back, so they must know.
    private func noteWrites(since before: WriteMark, card: Bool = false) {
        guard WriteMark(dataDir: runtime.options.dataDir) != before else { return }
        TurnWiring.dialogue(on: runtime)?.dialogue.othersActed()
        if card { TurnWiring.lifelog(on: runtime)?.othersActed() }
    }

    public func approve(approvalID: String, argsDigest: String) async throws -> String {
        let asked = lock.withLock { waiting[approvalID] }
        let proof = SuccessProof(dataDir: runtime.options.dataDir), r = proof.check(try await run(approvalID, argsDigest)); TurnWiring.waitingUndo(on: runtime)?.approved()
        TurnWiring.deeds(on: runtime)?.ran(asked?.preview ?? "a change I read back", r, isPrivate: asked.map { $0.isHealth || !(runtime.mayRead?($0.words) ?? false) } ?? true)
        return r
    }
    private func run(_ approvalID: String, _ argsDigest: String) async throws -> String {
        let before = WriteMark(dataDir: runtime.options.dataDir)
        defer { noteWrites(since: before, card: true) }
        if !isWaiting(approvalID), let log = Self.logRouter(of: runtime.routers) { return try await log.approve(approvalID, digest: argsDigest) }
        guard let w = take(approvalID), w.until > runtime.clock.now() else { throw Failure.nothingToApprove }
        guard w.digest == argsDigest else { throw Failure.changedSinceAsked }
        if case .pipeline(let change) = w.change {
            let proof = SuccessProof(dataDir: runtime.options.dataDir), r = await proof.check(await runtime.pipeline.run(change, words: w.words), in: runtime.store)
            for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
            TurnReport.current?.keepBrief(of: r)
            return r.lines.joined(separator: " ")
        }
        if case .router(let p) = w.change { return try await p.run() }
        guard case .advice(let action) = w.change, let router = runtime.routers.lazy.compactMap({ $0 as? AdviceRouter }).first else { throw Failure.nothingToApprove }
        let a = await router.actions.run(action, words: w.words, advisor: router.advisor)
        let text = a.spoken.joined(separator: " ")
        return a.kind == .model ? await TurnGate.line(text) : text
    }
    private func isWaiting(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return waiting[id] != nil }
    public func reject(approvalID: String) async throws {
        if !isWaiting(approvalID), let log = Self.logRouter(of: runtime.routers), await log.reject(approvalID) { return }
        guard let w = take(approvalID), w.until > runtime.clock.now() else { throw Failure.nothingToApprove }
    }

    private func messageID(_ turn: AdviceTurn) -> Int? { turn.turnID.flatMap { id in store.flatMap { try? $0.messageID(turnID: id) } } }

    /// Citation marks can hide a dose from the rules ("400 [c1] mg"), so the gate reads the text without them.
    static func gateScreen(_ screen: String) async -> String {
        let bare = screen.replacingOccurrences(of: #"\s*\[c\d+(?:\s*,\s*c\d+)*\]"#, with: "", options: .regularExpression)
        let gated = await TurnGate.line(bare)
        return gated == bare ? screen : gated
    }

    // MARK: history a model may see

    private func keepReplay(_ a: AdviceAnswer, _ id: Int) { lock.lock(); replayLines[id] = a.kind == .fixed ? [] : a.replayLines; lock.unlock() }
    private func replay(_ id: Int) -> [String]? { lock.lock(); defer { lock.unlock() }; return replayLines[id] }
    private func remember(_ text: String) { lock.lock(); privateTexts.insert(text); lock.unlock() }
    private func isRemembered(_ text: String) -> Bool { lock.lock(); defer { lock.unlock() }; return privateTexts.contains(text) }

    /// True when a sentence must not be replayed: health, relationship or crisis wording, or one that was answered privately.
    private func isPrivate(_ text: String) -> Bool {
        isRemembered(text) || soundsPrivate(text) || (runtime.modelURL != nil && !(runtime.mayRead?(text) ?? false))
    }

    /// The part that depends on the words alone. Every advice turn asks it for the same last 20 sentences, about 0.3 s in all, so the answers are kept
    /// (memory only). Consent, the model host and what was answered privately are asked again each time.
    private func soundsPrivate(_ text: String) -> Bool {
        if let known = lock.withLock({ judged[text] }) { return known }
        let p = Self.holdsPrivate(text)
        lock.withLock { if judged.count >= 200 { judged = [:] }; judged[text] = p }
        return p
    }
    /// Health, relationship or crisis wording, or a text the rules cannot read.
    static func holdsPrivate(_ text: String) -> Bool {
        HealthClauses.matches(text) || CrisisCue.matches(text) || MedicalEmergency.check(text) != .none || HealthGate.healthFlavoured(text) || !IntentClassifier.sensitivities(for: text).isEmpty
            || Sensitivity.isPrivate(Sensitivity.category(of: text, default: "general"))
    }

    /// Earlier turns for the advice prompt. A private question goes, with everything said in reply to it. An answer built from private items
    /// becomes its count line. The Vitalis count line is for the user only.
    func replayable(_ history: [ConversationTurn]) -> [ChatMessage] {
        var out: [ChatMessage] = []
        var skipping = false
        for t in history where t.role != .system {
            if t.role == .owner {
                skipping = t.excludedFromModel || isPrivate(t.text)
                if !skipping { out.append(ChatMessage(role: "user", content: t.text)) }
                continue
            }
            if t.excludedFromModel { continue }
            if let id = t.messageID {
                if let safe = replay(id)?.filter({ !isPrivate($0) }), !safe.isEmpty {
                    out.append(ChatMessage(role: "assistant", content: safe.joined(separator: " "))); continue
                }
                // An answer with a record is judged by the record. No readable record: leave it out.
                guard let uses = store.flatMap({ try? $0.uses(messageID: id) }), !uses.isEmpty else { continue }
                var counts: [String: Int] = [:]
                for u in uses where u.included && !["general", "startup", "finance"].contains(u.category) { counts[u.category, default: 0] += 1 }
                if !counts.isEmpty { out.append(ChatMessage(role: "assistant", content: HistoryReplay.replayLine(counts))); continue }
            }
            if skipping || isPrivate(t.text) || t.text.range(of: "vitalis", options: .caseInsensitive) != nil { continue }
            out.append(ChatMessage(role: "assistant", content: t.text))
        }
        return out
    }
}
