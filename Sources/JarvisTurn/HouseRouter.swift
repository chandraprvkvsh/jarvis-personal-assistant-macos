import Foundation
import JarvisAdvisor
import JarvisCommands
import JarvisCore
import JarvisGuard
import JarvisPlan
import JarvisLLM
import JarvisScheduler
import JarvisSuite
import KitAdvice

/// Lockdown, what the model may see, and quiet hours, at every door. The rules and the words are those of `JarvisCommands`; the app asks its own
/// commands first, so there this only sees what they left. No model, whole sentences only: "remind me to lock down the pricing" is a reminder.
///
/// While Jarvis is locked down, nothing is deleted and no "yes" counts, whatever asked for it before.
public final class HouseRouter: UtteranceRouter, @unchecked Sendable {
    static let noYes = "I am locked down, so a yes counts for nothing and I changed nothing. Spoken approvals are off until you lift the lockdown by hand."
    static let noDelete = "I am locked down, so I take nothing off your lists. Lift the lockdown by hand first."

    /// What a door without windows and a voice of its own can do.
    private static let ids: Set<String> = ["lock.down", "lock.siblings", "lock.approvals", "unlock", "model.view", "model.withhold", "model.allow", "quiet.times", "used.last", "health_check.model"]
    private struct House: Command {
        let all: [any Command] = [SafetyCommands(), SettingsCommands(), SystemCommands()]
        func match(_ text: String, context: CommandContext) -> CommandPlan? { all.lazy.compactMap { $0.match(text, context: context) }.first { HouseRouter.ids.contains($0.id) } }
    }

    private let runtime: Runtime, commands: CommandRouter, host: HouseHost
    private static let clock: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }

    init(runtime: Runtime, dialogue: Dialogue) {
        self.runtime = runtime
        host = HouseHost(settings: HouseSettings(runtime: runtime))
        commands = CommandRouter(commands: [House()], host: host, dialogue: dialogue, now: Self.clock)
    }
    static func find(in runtime: Runtime) -> HouseRouter? { runtime.routers.lazy.compactMap { $0 as? HouseRouter }.first }

    private var switches: SuiteSwitches { SuiteSwitches.load(path: SuiteWiring.switchesPath(on: runtime)) }
    private var locked: Bool { switches.killSwitch }

    /// For the door of `TurnDesk`, where "undo" knows whose change was the last one. nil = not one of these sentences.
    func command(_ text: String) async -> String? {
        guard !PlanCut.isSeveral(utterance: text) else { await commands.leaveToOthers(); return nil }
        return await run(text, commands)
    }
    private func run(_ text: String, _ c: CommandRouter) async -> String? {
        let door = DoorTurn.current, trigger: CommandTrigger
        switch door?.trigger { case nil: trigger = .typed; case .pushToTalk?: trigger = .hotkey; case .wakeWord?: trigger = .wakeWord; case .followUp?: trigger = .followUp }
        return await c.handle(CommandTurn(text: text, context: CommandContext(trigger: trigger, killSwitch: locked, noisy: door?.noisy ?? false), startedAt: door?.startedAt, confidence: door?.confidence))?.spoken
    }

    public func route(_ text: String) async -> RoutedReply? {
        // Other doors do not say who changed something last, so a command there keeps no way back of its own.
        if DoorTurn.current == nil, !PlanCut.isSeveral(utterance: text), let line = await run(text, CommandRouter(commands: [House()], host: host, now: Self.clock)) { return RoutedReply(lines: [line]) }
        let sw = switches
        guard sw.killSwitch else { return nil }
        let why = sw.damaged ? [SuiteSwitches.damagedLine] : []
        let op = FallbackParser(resolver: TimeResolver(timeZone: runtime.options.timeZone)).parse(text, now: runtime.clock.now()).first?.op
        if op == .confirm { await runtime.pipeline.dropQuestion(); return RoutedReply(lines: [Self.noYes] + why) }
        if op == .delete || op == .forgetFact || Pipeline.asksToRemove(SpokenForms.plain(text).text) { await runtime.pipeline.dropQuestion(); return RoutedReply(lines: [Self.noDelete] + why) }
        return nil
    }
}

/// The settings behind those sentences, for every door. Everything here restricts, except the quiet hours.
public struct HouseSettings: Sendable {
    let runtime: Runtime, dataDir: String, modelURL: String?
    public init(runtime: Runtime, modelURL: String? = nil) { self.runtime = runtime; dataDir = runtime.options.dataDir; self.modelURL = modelURL ?? runtime.modelURL }

    public func quietHours() async -> QuietSpan? {
        (try? await runtime.store.preferences()).map { QuietSpan(start: $0.quietStartHour, startMinute: $0.quietStartMinute, end: $0.quietEndHour, endMinute: $0.quietEndMinute) }
    }
    public func setQuietHours(_ q: QuietSpan) async -> Bool {
        let store = runtime.store
        guard q.isValid, let was = await quietHours() else { return false }
        do {
            try await store.setPreference(key: "quiet_start", value: q.from)
            do { try await store.setPreference(key: "quiet_end", value: q.to) } catch { try await store.setPreference(key: "quiet_start", value: was.from); throw error }
            try? await store.commit([StoreChange(event: EventRecord(ts: runtime.clock.now(), kind: "preference_set", payload: "{\"key\":\"quiet_hours\",\"value\":\"\(q.from)-\(q.to)\"}"))])
            return true
        } catch { return false }
    }
    public func restrict(_ r: Restriction) -> Bool {
        let what: SuiteSwitches.Restriction
        switch r { case .lockdown: what = .killSwitch; case .noSiblings: what = .noSiblings; case .noSpokenApprovals: what = .noSpokenApprovals }
        do { try SuiteSwitches.restrict(what, path: SuiteWiring.switchesPath(on: runtime)) } catch { return false }
        return true
    }
    public func damagedSwitches() -> String? { SuiteSwitches.load(path: SuiteWiring.switchesPath(on: runtime)).damaged ? SuiteSwitches.damagedLine : nil }
    private var consent: AdviceDesk.Consent { AdviceDesk.Consent(dataDir: dataDir, modelURL: modelURL) }
    public func modelView() -> JarvisCommands.ModelView {
        let c = consent, s = c.store.adviceState()
        return JarvisCommands.ModelView(place: c.live.current == nil ? nil : LLMHost.classLabel[s.hostClass] ?? s.hostClass, allowed: ConsentCategories.all.filter { s.effective[$0] ?? false }.sorted())
    }
    /// Counts of what the last advice was built from.
    public func lastAdviceUse() -> AdviceUse? {
        let path = (dataDir as NSString).appendingPathComponent(AdviceStore.fileName)
        guard FileManager.default.fileExists(atPath: path), let r = try? AdviceStore(path: path).latest() else { return nil }
        func count(_ included: Bool) -> [String: Int] {
            Dictionary(grouping: Set(r.uses.filter { $0.included == included }.map { [$0.category, $0.source, $0.ref] }), by: { $0[0] }).mapValues(\.count)
        }
        return AdviceUse(used: count(true), heldBack: count(false))
    }
    /// One word back from the model is enough. Nothing of the user's is sent.
    public func checkModel() async -> ModelState {
        guard let c = LLMConfig.loadChecked(testMode: runtime.options.testMode, offline: runtime.options.offline).config else { return .notSetUp }
        let ask = ChatRequest(messages: [ChatTurn(role: "user", content: "Say ok.")], maxTokens: 1, effort: c.effort, temperature: 0, timeout: 8)
        return (try? await URLSessionTransport(config: c).send(ask)) == nil ? .silent : .ready
    }
    public func withdraw(_ categories: [String]) -> Bool {
        let c = consent
        do { for x in categories { try c.store.set(x, allow: false) } } catch { return false }
        return !c.file.lastWriteFailed
    }
}

/// `CommandHost` for the doors without an app around them. Only the sentences in `HouseRouter.ids` get here; the rest answers "no".
private struct HouseHost: CommandHost {
    let settings: HouseSettings
    func quietHours() async -> QuietSpan? { await settings.quietHours() }
    func setQuietHours(_ q: QuietSpan) async -> Bool { await settings.setQuietHours(q) }
    func restrict(_ r: Restriction) async -> Bool { settings.restrict(r) }
    func damagedSwitches() async -> String? { settings.damagedSwitches() }
    func modelView() async -> JarvisCommands.ModelView { settings.modelView() }
    func withdraw(_ categories: [String]) async -> Bool { settings.withdraw(categories) }

    func speaksReplies() async -> Bool { false }
    func setSpeaksReplies(_ on: Bool) async {}
    func pace() async -> SpeechPace { .normal }
    func setPace(_ p: SpeechPace) async {}
    func voices() async -> (current: VoiceOption?, others: [VoiceOption]) { (nil, []) }
    func useVoice(_ id: String) async -> Bool { false }
    func listensOnBattery() async -> Bool { false }
    func setListensOnBattery(_ on: Bool) async -> Bool { false }
    func needsHeyFirst() async -> Bool { false }
    func setNeedsHeyFirst(_ on: Bool) async -> Bool { false }
    func language() async -> String { "" }
    func setLanguage(_ locale: String) async -> Bool { false }
    func speechModelInstalled(_ locale: String) async -> Bool { false }
    func downloadSpeechModel(_ locale: String, use: Bool) async {}
    func show(_ w: CommandWindow) async {}
    func hide(_ w: CommandWindow) async {}
    func lastHeard() async -> HeardText { .nothing }
    func lastSaid() async -> String? { nil }
    func lastAdviceUse() async -> AdviceUse? { settings.lastAdviceUse() }
    func items(_ list: JarvisCommands.DayList) async -> [ListItem] { [] }
    func permission(_ p: PermissionPane) async -> Bool? { nil }
    func openSettings(_ p: PermissionPane) async -> Bool { false }
    func startsAtLogin() async -> Bool { false }
    func checkModel() async -> ModelState { await settings.checkModel() }
    func backUp() async -> Bool { false }
    func quit() async {}
    func restart() async {}
    func openVitalis() async -> VitalisOpening { .notThere }
}
