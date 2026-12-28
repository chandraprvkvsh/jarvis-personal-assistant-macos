import Foundation
import JarvisCore
import JarvisGuard
import JarvisTrace
import JarvisScheduler
import JarvisSuite
import JarvisAdvisor
import KitAdvice
import ConsoleCore

/// What the runtime did for one turn, for the door that asked. Task-local, so two turns at once never see each other's.
final class TurnReport: @unchecked Sendable {
    @TaskLocal static var current: TurnReport?
    let door: DoorTurn
    let typed: Bool
    init(door: DoorTurn = DoorTurn(), typed: Bool = false) { self.door = door; self.typed = typed }
    private let lock = NSLock()
    private var _reply: Reply?, _doorLine: String?, _ownWords: String?
    var reply: Reply? { get { lock.withLock { _reply } } set { lock.withLock { _reply = newValue } } }
    /// The reply, when Jarvis' own code wrote all of it.
    var ownWords: String? { get { lock.withLock { _ownWords } } set { lock.withLock { _ownWords = newValue } } }
    /// Health stands in the reply: it is shown, and not read out.
    private var _hush = false
    var hush: Bool { get { lock.withLock { _hush } } set { lock.withLock { _hush = newValue } } }
    /// Sentences shown and said while the reply was being written, and how that ended when it did not run to its end.
    private var _handed = 0, _cut: LiveReplyEvent?
    var handed: Int { get { lock.withLock { _handed } } set { lock.withLock { _handed = newValue } } }
    var cut: LiveReplyEvent? { get { lock.withLock { _cut } } set { lock.withLock { _cut = newValue } } }
    /// The whole text for the screen when only its beginning is said. Gated already.
    private var _whole: String?
    var whole: String? { get { lock.withLock { _whole } } set { lock.withLock { _whole = newValue } } }
    /// Parts of the reply that name many things, and what is read out instead. The text itself is shown as it is.
    private var _brief: [(whole: String, aloud: String)] = []
    func keepBrief(whole: String, aloud: String) { lock.withLock { _brief.append((whole, aloud)) } }
    /// The answer is written for the eye and may be long: `SpokenForm` holds it until it is whole, and says a summary.
    private var _sumsUp = false, _ownHost = false, _onScreen = false, _short: String?
    var sumsUp: Bool { lock.withLock { _sumsUp } }
    /// The model that wrote it runs on the machine of Jarvis' own model, and the user's consent for health and relationship holds for that machine
    /// (`ServicesRouter.mayUseStored`): the same model may then sum up what it wrote.
    var isOwnHost: Bool { lock.withLock { _ownHost } }
    func sumUp(ownHost: Bool) { lock.withLock { _sumsUp = true; _ownHost = ownHost } }
    /// The screen has more than was said, so the panel has to be seen.
    var onScreen: Bool { get { lock.withLock { _onScreen } } set { lock.withLock { _onScreen = newValue } } }
    /// What is said at the end in place of what the router returned.
    var short: String? { get { lock.withLock { _short } } set { lock.withLock { _short = newValue } } }
    /// Lines of Jarvis' own code around an answer that is summed up. `tail` is said after the summary, `only` in place of the answer; neither is summed up.
    private var _tail: String?, _only: String?
    var tail: String? { get { lock.withLock { _tail } } set { lock.withLock { _tail = newValue } } }
    var only: String? { get { lock.withLock { _only } } set { lock.withLock { _only = newValue } } }
    /// The answer was said whole while it was made; `whole` has only lines for the eye besides it.
    private var _saidAll = false
    var saidAll: Bool { get { lock.withLock { _saidAll } } set { lock.withLock { _saidAll = newValue } } }
    /// The first words of an answer whose rest is still to come: said at once, and no part of what is summed up. Gated already.
    private var _head: String?
    var head: String? { get { lock.withLock { _head } } set { lock.withLock { _head = newValue } } }
    func keepBrief(of r: Reply) {
        let lines = r.lines, aloud = r.aloud
        guard lines != aloud else { return }
        lock.withLock { for s in ["\n", " "] { _brief.append((lines.joined(separator: s), aloud.joined(separator: " "))) } }
    }
    /// A text that a gate changed no longer holds the part, and is read out as it is.
    func aloud(_ text: String) -> String { lock.withLock { _brief }.reduce(text) { $0.replacingOccurrences(of: $1.whole, with: $1.aloud) } }
    /// The same for whole lines, of which several may be one part.
    func aloud(all lines: [String]) -> [String] { let whole = lines.joined(separator: "\n"), a = aloud(whole); return a == whole ? lines : a.components(separatedBy: "\n") }
    var doorLine: String? { get { lock.withLock { _doorLine } } set { lock.withLock { _doorLine = newValue } } }
}

/// The console's output gate is meant for model text. Jarvis' own fixed sentences ("... belongs in Vitalis, and I could not reach it") must arrive
/// as they are: replaced, they would tell the user that something was saved when it was not. Only the exact text the backend marked, only in
/// its own turn; the dose rule before this step still applies. Advice, and anything a model had a part in, is never marked.
struct OwnWordsPass: VitalisSafetyChecking {
    let base: any VitalisSafetyChecking
    func check(_ text: String, phase: SafetyPhase) async throws -> SafetyResult {
        if phase == .output, let own = TurnReport.current?.ownWords, own == text { return SafetyResult(verdict: "pass", category: nil, copyKey: nil) }
        return try await base.check(text, phase: phase)
    }
}

/// Between `AppModel`, which shows and says the same text, and the voice: many things are said in one sentence. Read-backs of approvals pass as
/// they are; `AppModel` compares answers with the whole text.
@MainActor
final class BriefSpeaker: SpeechSynthesizing {
    private let base: SpeechSynthesizing
    init(_ base: SpeechSynthesizing) { self.base = base }
    var silenced: () -> Bool = { false }
    private var unsaid = 0
    var onFinished: ((Int, TimeInterval) -> Void)? { get { base.onFinished } set { base.onFinished = newValue } }
    var onCancelled: (() -> Void)? { get { base.onCancelled } set { base.onCancelled = newValue } }
    var isSpeaking: Bool { base.isSpeaking }
    func speak(_ text: String) -> Int {
        guard silenced() else { return base.speak(TurnReport.current?.aloud(text) ?? text) }
        unsaid -= 1
        Task { @MainActor [weak self] in self?.onCancelled?() }
        return unsaid
    }
    func stop() { base.stop() }
    func availableVoices() -> [VoiceDescriptor] { base.availableVoices() }
    func selectVoice(identifier: String) -> Bool { base.selectVoice(identifier: identifier) }
}

/// The console's turn controller (`AppModel`) in front of this Mac's runtime. Everything the user types or says in the app goes through
/// here: emergency, spoken approval, crisis, stay reply, size cap, backend, output gate, in that order. Main actor only.
@MainActor
public final class TurnDesk {
    public struct Result: Sendable {
        /// What to read out, one entry per sentence group. For a card: its text.
        public var lines: [String] = []
        /// What to show.
        public var screen = ""
        public var kinds: [Outcome.Kind] = []
        public var source: IntentBatch.Source = .fallback
        public var card: ConsoleCore.CrisisCard?
        /// Health stands in it: never read out, also not by "say that again".
        public var isHushed = false
        /// True for a command the app itself answered.
        public var isDoorCommand = false
        /// Jarvis waits for a yes, a no or a choice.
        public var asksBack = false
        public var isSilenced = false
        /// For a typed turn: the part of `lines` that `live` has not handed over. The same as `lines` when nothing was.
        public var unsaid: [String] = []
        /// `lines` as they are read out: many things in one sentence.
        public var aloud: [String] = []
        /// More is on the screen than is said: the panel must be visible.
        public var isOnScreen = false
        /// Times of this turn, for whoever speaks `unsaid`.
        public var trace: TurnTrace?
    }

    /// A reply that is still being written.
    public struct Live: Sendable {
        /// The reply so far, to show.
        public let screen: String
        /// A sentence to read out for a typed turn (`AppModel` reads a spoken one itself).
        public let say: String?
        /// Stop what is being said first: `say` corrects it.
        public let corrects: Bool
    }
    /// Called while a reply is being written.
    public var live: ((Live) -> Void)?
    public let traces = TraceLog()
    /// The last turns, for the panel and for "report that".
    public let log: TurnLog

    public let model: AppModel
    private let runtime: Runtime
    private let speaker: SpeechSynthesizing?
    /// A turn that is no card is being worked on.
    private var working = false
    /// How long a spoken request waits for the one before it.
    private let patience: TimeInterval
    /// When each card was first seen. The backend holds a change for `approvalWindow`; after that the card can only fail.
    private var shownAt: [String: Date] = [:]
    public func dropExpired() async {
        // During a turn its line would be read as part of that turn's answer. The timer and the next turn come back for it.
        guard !working else { return }
        let now = runtime.clock.now(), all = model.pendingApprovals
        shownAt = shownAt.filter { k, _ in all.contains { $0.id == k } }
        for p in all {
            guard let at = shownAt[p.id] else { shownAt[p.id] = now; continue }
            if now.timeIntervalSince(at) >= LocalBackend.approvalWindow { await model.rejectTapped(p.id) }
        }
    }
    /// Said when a question has only its button: too many spoken ones this hour, or another one is waiting.
    static let onScreen = "I left it for you on screen."
    public static let lost = "I was busy and lost that. Please say it again."

    /// `monotonic` must be the clock that stamps the start of spoken requests. `systemState`: nil values mean unknown, and then nothing is approved by voice.
    public init(runtime: Runtime, speaker: SpeechSynthesizing?, monotonic: @escaping () -> TimeInterval, systemState: @escaping () -> (screenLocked: Bool?, inCall: Bool?),
                patience: TimeInterval = 5, doorCommand: (@Sendable (String) async -> String?)? = nil) {
        self.speaker = speaker; self.runtime = runtime; self.patience = patience
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = runtime.options.timeZone
        let log = TurnLog(dataDir: runtime.options.dataDir); self.log = log
        let brief = speaker.map(BriefSpeaker.init)
        let backend = LocalBackend(runtime: runtime, store: try? AdviceStore(dataDir: runtime.options.dataDir), doorCommand: { text in
            if TurnLog.isReport(text) { return log.report() }
            return await doorCommand?(text)
        })
        model = AppModel(settings: AppSettings(store: InMemorySettings()), data: UnavailableDataSource(), serviceControl: nil, backend: backend, crisis: GuardCrisis(safety: TurnWiring.safety(on: runtime)),
                         recognizer: nil, synthesizer: brief, notifier: nil, now: { runtime.clock.now() }, monotonic: monotonic, calendar: calendar)
        model.emergencyCheck = GuardEmergencies()
        model.repliesGatedByServer = false
        model.vitalis = OwnWordsPass(base: TurnGate.vitalis)
        model.systemState = systemState
        // Every door, not only the app: locked down, a spoken yes approves nothing.
        let switches = SuiteWiring.switchesPath(on: runtime)
        model.killSwitchOn = { SuiteSwitches.load(path: switches).killSwitch }
        model.onLiveReply = { [weak self] e in self?.heard(e) }
        // The longer answer of Wellbeing, after the short one was said. It asks for nothing and is never read out.
        TurnWiring.services(on: runtime)?.onLater = { @MainActor [weak self] text in
            // The turn it belongs to may still be ending. A new one cancels it.
            while self?.working == true, !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000) }
            guard let self, !Task.isCancelled, self.model.crisisCard == nil else { return }; self.live?(Live(screen: text, say: nil, corrects: false)) }
        brief?.silenced = { [weak self] in self?.silenced == true }
    }

    /// The turn whose reply is being written. "Stop" comes from outside of it.
    private var writing: TurnReport?
    private func heard(_ e: LiveReplyEvent) {
        let screen = model.conversation.last { $0.role == .jarvis }?.text ?? ""
        switch e {
        case .released(let s):
            guard let r = TurnReport.current else { return }
            TurnTrace.current?.markStreamed()
            r.handed += 1; writing = r
            live?(Live(screen: screen, say: r.typed ? AdvisorService.plain(s) : nil, corrects: false))
        case .blocked(let line):
            guard let r = TurnReport.current else { return }
            r.cut = e; live?(Live(screen: screen, say: r.typed ? line : nil, corrects: true))
        case .stopped: writing?.cut = e
        }
    }

    /// A typed request. Nothing is spoken here: the caller may read out `lines`.
    public func typed(_ text: String) async -> Result {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return Result() }
        // One turn at a time, so a turn never reads out another one's reply. A card does not wait.
        let card = needsCard(text)
        if !card { await dropExpired() }
        while working, !card, !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000) }
        if !card { working = true }
        TurnWiring.services(on: runtime)?.stopLater()
        defer { if !card { working = false } }
        let report = TurnReport(typed: true), before = model.conversation.count, trace = traces.begin(.typed)
        let complaint = log.complaint(text)
        await TurnTrace.$current.withValue(trace) { await TurnReport.$current.withValue(report) { await model.submitTyped(text) } }
        defer { trace.mark(.done); TurnTrace.log(trace.entry) }
        if card, model.crisisCard != nil { log.addCard(at: runtime.clock.now()); return cardResult(model.crisisCard) }
        var r = await result(report, before)
        noteTurn(text, r, report, complaint: complaint)
        // What `live` handed over was read out already. A reply that was stopped or corrected has nothing left to say.
        r.unsaid = report.cut != nil ? [] : report.handed == 0 ? r.lines : report.reply?.lines == Array(r.lines.prefix(report.reply?.lines.count ?? 0)) ? Array(r.lines.dropFirst(report.handed)) : []
        if report.cut == nil, let s = report.short, r.lines.contains(s) { r.unsaid = [s] + r.lines.dropFirst(report.handed + 1) }
        if report.hush { r.unsaid = [] }
        if r.unsaid == r.lines { r.unsaid = report.aloud(all: r.unsaid) }
        r.aloud = report.aloud(all: r.lines)
        if let complaint, r.card == nil { r.lines.append(complaint); r.unsaid.append(complaint); r.screen = [r.screen, complaint].filter { !$0.isEmpty }.joined(separator: "\n") }
        r.trace = trace
        return r
    }

    private static func stops(_ t: String) -> Bool { ["stop", "stop it", "cancel", "cancel that", "never mind", "stop searching", "stop the search"].contains(t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!,"))) }

    /// "Stop", heard at this time (`monotonic`): a request said before it is answered on screen only.
    public func hush(saidAt: TimeInterval) { hushedUpTo = max(hushedUpTo, saidAt) }
    private var hushedUpTo = -TimeInterval.infinity
    /// When the spoken request being answered was said. nil for typed turns and cards.
    private var answering: TimeInterval?
    /// A safety card is read out whatever was said.
    private var silenced: Bool { model.crisisCard == nil && answering.map { $0 <= hushedUpTo } == true }

    /// A question that was only shown, because of a "stop". The console watches its own read-backs; the questions of commands, the log and others have
    /// nobody who does. A "yes" to one of them gets the question first.
    private var unheard: String?
    private static let agreeing: Set<String> = ["yes", "yeah", "yep", "yup", "sure", "ok", "okay", "confirm", "do it", "go ahead", "please do", "haan", "ha", "ji"]
    private static func agrees(_ said: String, to question: String) -> Bool {
        var w = said.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init)
        while let f = w.first, ["hey", "jarvis"].contains(f) { w.removeFirst() }
        // More words than that are a request of their own.
        let short = w.count <= 4 && (w.first.map(agreeing.contains) == true || agreeing.contains(w.prefix(2).joined(separator: " ")))
        return short || SpokenAnswer.read(said, to: question) == true
    }

    /// A spoken request. `AppModel` speaks the answer. nil when it could not be taken.
    public func spoken(_ speech: RecognizedSpeech, trigger: VoiceTrigger, noisy: Bool = false) async -> Result? {
        let deadline = Date().addingTimeInterval(patience), card = needsCard(speech.text)
        if !card { await dropExpired() }
        // A search may take a while; "stop" must not wait behind it.
        if working, Self.stops(speech.text), let brain = TurnWiring.brain(on: runtime) {
            let all = OwnerAsks.parse(speech.text) == .stopSearch
            if all ? await brain.stopSearch() : await brain.stopLookup() { return Result() }
        }
        while true {
            if card || !working {
                if !card { working = true; answering = speech.startedAt }
                TurnWiring.services(on: runtime)?.stopLater()
                defer { if !card { working = false; answering = nil } }
                await withdrawCorrected(speech.text)
                let speech = plainAnswer(speech)
                if !card, let q = unheard {
                    unheard = nil
                    if !model.approvals.hasLiveChallenge, Self.agrees(speech.text, to: q) {
                        if silenced { unheard = q } else { _ = speaker?.speak(q) }
                        return Result(lines: [q], screen: q, asksBack: true, isSilenced: silenced, aloud: [q])
                    }
                }
                let report = TurnReport(door: DoorTurn(trigger: trigger, startedAt: speech.startedAt, confidence: speech.confidence, noisy: noisy)), before = model.conversation.count
                let trace = TurnTrace(.spoken), waited = model.approvals.hasLiveChallenge, known = Set(model.pendingApprovals.map(\.id))
                let taken = await TurnTrace.$current.withValue(trace) { await TurnReport.$current.withValue(report, operation: { await model.submitVoice(speech, trigger: trigger) }) }
                // Only once it is taken: this loop comes back every 50 ms, and each round wrote a line.
                let complaint = taken ? log.complaint(speech.text) : nil
                if taken { trace.note(heard: speech.confidence, answer: waited ? answer(report, before) : nil); trace.mark(.done); traces.add(trace); TurnTrace.log(trace.entry) }
                // Not taken: another turn is being worked on or spoken. A card was shown at once all the same; everything else waits its turn.
                if card, model.crisisCard != nil { log.addCard(at: runtime.clock.now()); return cardResult(model.crisisCard) }
                if taken {
                    var r = await result(report, before)
                    r.isSilenced = silenced
                    noteTurn(speech.text, r, report, complaint: complaint)
                    r.aloud = report.aloud(all: r.lines)
                    // Health is never read out, so there it is no "stop" that kept the question from being heard.
                    unheard = r.isSilenced && r.asksBack && !r.isHushed && !model.approvals.hasLiveChallenge ? r.aloud.joined(separator: " ") : nil
                    // Said by `AppModel` already; this part is only shown.
                    if let complaint, r.card == nil { r.screen = [r.screen, complaint].filter { !$0.isEmpty }.joined(separator: "\n") }
                    // Only shown so far, and the answer before it was "Let me read it back": silence sounded like a failure.
                    if model.crisisCard == nil, !r.isSilenced, model.pendingApprovals.contains(where: { !known.contains($0.id) && $0.challengeID == nil && $0.action.tool == AdviceAction.recoverable }) { _ = speaker?.speak(Self.onScreen) }
                    await dropRepeats()
                    return r
                }
            }
            guard Date() < deadline, !Task.isCancelled else { return nil }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func noteTurn(_ heard: String, _ r: Result, _ report: TurnReport, complaint: String?) {
        if r.card != nil { log.addCard(at: runtime.clock.now()); return }
        // The report itself and the complaint are not turns to report: what they are about stays the newest.
        if TurnLog.isReport(heard) || complaint == TurnLog.saved { return }
        log.add(heard: heard, reply: r.screen, did: r.kinds.filter { $0 != .chat }.map(\.rawValue), spoken: !report.typed, confidence: report.door.confidence,
                private: r.isHushed || report.reply?.privateInput == true || HealthClauses.matches(heard), at: runtime.clock.now())
    }

    private func answer(_ report: TurnReport, _ before: Int) -> TurnAnswer {
        if report.reply != nil || report.doorLine != nil { return .other }
        switch said(since: before).first {
        case nil: return model.crisisCard == nil ? .ignored : .other
        case VoiceApprovalManager.unclear?: return .unclear
        case VoiceApprovalManager.noMatch?: return .noMatch
        case VoiceApprovalManager.leftOnScreen?: return .onScreen
        case let line?: return line.contains("approve") ? .onScreen : .counted
        }
    }
    /// The same change asked for again: the newest question stays, the older ones about exactly it go. Nothing is approved by that.
    private func dropRepeats() async {
        let all = model.pendingApprovals, live = model.approvals.liveApprovalID
        for (i, p) in all.enumerated() where p.id != live && p.action.tool == AdviceAction.recoverable {
            if all[(i + 1)...].contains(where: { $0.action.argsDigest == p.action.argsDigest && $0.action.tool == p.action.tool }) { await model.rejectTapped(p.id) }
        }
    }
    private var asked: PendingApproval? { model.approvals.liveApprovalID.flatMap { id in model.pendingApprovals.first { $0.id == id } } }
    /// "Yeah, go ahead" and "haan, kar do" are the console's "yes", to the one question that was read out and to nothing else. When it was said
    /// and how clearly it was heard are judged there, as before.
    private func plainAnswer(_ s: RecognizedSpeech) -> RecognizedSpeech {
        guard let p = asked, p.voiceClass == .a, let q = p.readback, !Self.runs(s.text, in: q),
              let yes = SpokenAnswer.read(s.text, to: q.hasSuffix("Yes or no.") ? String(q.dropLast(10)) : q) else { return s }
        return RecognizedSpeech(text: yes ? "yes" : "no", confidence: s.confidence, startedAt: s.startedAt)
    }

    private static func runs(_ said: String, in line: String) -> Bool {
        func words(_ s: String) -> [String] { s.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init) }
        let a = words(said), b = words(line)
        return !a.isEmpty && a.count <= b.count && (0...(b.count - a.count)).contains { Array(b[$0..<($0 + a.count)]) == a }
    }

    /// "No, I meant Rahul" about a change that still waits for a yes: the old one goes, so only the corrected one can be approved.
    private func withdrawCorrected(_ text: String) async {
        if TurnWiring.lifelog(on: runtime)?.corrects(text) == true {
            for p in model.pendingApprovals where p.action.origin == LifelogDesk.origin { await model.rejectTapped(p.id) }
        }
        // Another deletion, or "not that one": the question before it is over, so that the new one can be asked aloud. It stays on the screen.
        if let p = asked, p.action.tool == AdviceAction.recoverable, SpokenAnswer.read(text, to: p.readback ?? "") == nil, FollowUps.another(text) { model.approvals.decidedElsewhere(approvalID: p.id) }
        guard let id = await LocalBackend.logRouter(of: runtime.routers)?.proposal(correctedBy: text), model.pendingApprovals.contains(where: { $0.id == id }) else { return }
        await model.rejectTapped(id)
    }

    /// The Yes and No buttons under a crisis card.
    public func answerOffer(yes: Bool) -> String { model.answerCrisisOffer(yes: yes) ?? (yes ? Crisis.stayYes : Crisis.stayNo) }

    /// The Approve and Reject buttons. Returns what to show.
    public func decide(_ id: String, approve: Bool) async -> String {
        let before = model.conversation.count
        if approve { await model.approveTapped(id) } else { await model.rejectTapped(id) }
        return said(since: before).joined(separator: "\n")
    }

    // MARK: what came out

    private func said(since n: Int) -> [String] { model.conversation.dropFirst(n).filter { $0.role == .jarvis }.map(\.text) }
    private func cardLines(_ c: ConsoleCore.CrisisCard?) -> [String] { c.map { [$0.body] + $0.lines } ?? [] }

    private func cardResult(_ c: ConsoleCore.CrisisCard?) -> Result {
        TurnWiring.safety(on: runtime)?.noteCard(emergency: c?.emergency == true, crisis: c?.offersToStay != false)
        runtime.noteTurn()      // the runtime never saw it, and nothing it was waiting for may take the next sentence as its answer
        let lines = cardLines(c)
        return Result(lines: lines, screen: lines.joined(separator: "\n"), card: c)
    }

    /// The same words `AppModel` checks: cleaned.
    private func needsCard(_ raw: String) -> Bool {
        let text = TextClean.clean(raw)
        return CrisisWording.matches(text, figures: TurnWiring.safety(on: runtime)?.keepsFromModel != true) || GuardEmergencies.card(for: text, region: nil) != nil
    }

    /// Wording that gets a safety card. For the microphone, which drops other talk in the room.
    public nonisolated static func isUrgent(_ raw: String) -> Bool {
        let text = TextClean.clean(raw)
        return CrisisWording.matches(text, figures: true) || GuardEmergencies.card(for: text, region: nil) != nil
    }

    /// Something else was asked or answered after a deletion was read back. A "yes" from now on would mean that, so the deletion stays on
    /// screen only.
    private func endOldDeletion(_ report: TurnReport, _ shown: [String]) {
        guard let id = model.approvals.liveApprovalID, let p = model.pendingApprovals.first(where: { $0.id == id }), p.action.tool == AdviceAction.recoverable,
              !shown.contains(p.readback ?? ""), report.reply != nil || report.door.asksBack else { return }
        model.approvals.decidedElsewhere(approvalID: id)
    }

    private func result(_ report: TurnReport, _ before: Int) async -> Result {
        let shown = said(since: before)
        for p in model.pendingApprovals where shownAt[p.id] == nil { shownAt[p.id] = runtime.clock.now() }
        endOldDeletion(report, shown)
        var r = Result(lines: shown, screen: shown.joined(separator: "\n"), asksBack: model.approvals.hasLiveChallenge)
        r.isOnScreen = report.onScreen
        if let line = report.doorLine { r.isDoorCommand = true; r.lines = [line]; r.screen = report.door.screen ?? line; r.asksBack = r.asksBack || report.door.asksBack; return r }
        guard let reply = report.reply else {
            // No backend: a fixed reply or an approval answer when something was said, else the card.
            if shown.isEmpty, let card = model.crisisCard { return cardResult(card) }
            return r
        }
        r.isHushed = report.hush; r.kinds = reply.outcomes.map(\.kind); r.source = reply.source
        r.asksBack = r.asksBack || r.kinds.contains(.askWhich)
        // The spoken form has no citation marks and no extra detail. If the gate would not let it out whole, only what it showed is said.
        if report.cut == nil, let w = report.whole { r.screen = (reply.lines.prefix(reply.notes) + [w]).joined(separator: "\n") }
        if report.cut != nil { return r }       // only what was shown
        // Said while it was written, then the short form of the rest, then what waits for approval.
        if let s = report.short, report.handed > 0 || shown.first == s { 
            // Of an answer that was held, only what filled the wait was said; one of those lines may have come from a step before the reply.
            let before = reply.lines.prefix(report.handed).filter { !report.sumsUp || SpokenForm.fillers.contains($0) || $0 == report.head }
            r.lines = before + [s] + shown.dropFirst(); return r }
        let whole = reply.lines.joined(separator: "\n")
        if report.ownWords == whole, shown.first == whole { r.lines = reply.lines + shown.dropFirst() } else if await TurnGate.line(whole) == whole { r.lines = reply.lines + shown.dropFirst() }      // after it: what waits for approval
        return r
    }
}
