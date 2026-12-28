import Foundation
@testable import JarvisCommands

/// Remembers what it was told. `failing` makes every change fail.
final class FakeHost: CommandHost, @unchecked Sendable {
    struct State: Equatable {
        var speaks = true, pace = SpeechPace.normal, voice = "sam", quiet = QuietSpan(start: 22, end: 8), battery = false, hey = false, language = "en-US"
        var restricted: [Restriction] = [], allowed = ["finance", "general", "startup"]
        var panel = false, setup = false, opened: [PermissionPane] = [], downloads: [String] = [], switchAfterDownload: String?, backups = 0, vitalis = 0, quits = 0, restarts = 0
    }
    private let lock = NSLock()
    private var _s = State()
    var s: State { get { lock.withLock { _s } } set { lock.withLock { _s = newValue } } }
    var failing = false
    var installed: Set<String> = ["en-US", "en-IN"]
    var others = [VoiceOption(id: "ava", name: "Ava"), VoiceOption(id: "karen", name: "Karen"), VoiceOption(id: "moira", name: "Moira"), VoiceOption(id: "tessa", name: "Tessa")]
    var lists: [DayList: [String]] = [:]
    var heard = HeardText.nothing, said: String?, use: AdviceUse?, model = ModelState.ready, place: String? = "this Mac", granted: Set<PermissionPane> = Set(PermissionPane.allCases)

    private func change(_ f: (inout State) -> Void) -> Bool { guard !failing else { return false }; lock.withLock { f(&_s) }; return true }

    func speaksReplies() async -> Bool { s.speaks }
    func setSpeaksReplies(_ on: Bool) async { _ = change { $0.speaks = on } }
    func pace() async -> SpeechPace { s.pace }
    func setPace(_ p: SpeechPace) async { _ = change { $0.pace = p } }
    func voices() async -> (current: VoiceOption?, others: [VoiceOption]) { (VoiceOption(id: s.voice, name: "Samantha"), others) }
    func useVoice(_ id: String) async -> Bool { change { $0.voice = id } }
    func quietHours() async -> QuietSpan? { s.quiet }
    func setQuietHours(_ q: QuietSpan) async -> Bool { change { $0.quiet = q } }
    func listensOnBattery() async -> Bool { s.battery }
    func setListensOnBattery(_ on: Bool) async -> Bool { change { $0.battery = on } }
    func needsHeyFirst() async -> Bool { s.hey }
    func setNeedsHeyFirst(_ on: Bool) async -> Bool { change { $0.hey = on } }
    func language() async -> String { s.language }
    func setLanguage(_ l: String) async -> Bool { change { $0.language = l; $0.switchAfterDownload = nil } }
    func speechModelInstalled(_ l: String) async -> Bool { installed.contains(l) }
    func downloadSpeechModel(_ l: String, use: Bool) async { _ = change { $0.downloads.append(l); if use { $0.switchAfterDownload = l } } }
    func restrict(_ r: Restriction) async -> Bool { change { $0.restricted.append(r) } }
    func modelView() async -> ModelView { ModelView(place: place, allowed: s.allowed) }
    func withdraw(_ c: [String]) async -> Bool { change { $0.allowed.removeAll(where: c.contains) } }
    func show(_ w: CommandWindow) async { _ = change { if w == .panel { $0.panel = true } else { $0.setup = true } } }
    func hide(_ w: CommandWindow) async { _ = change { if w == .panel { $0.panel = false } else { $0.setup = false } } }
    func lastHeard() async -> HeardText { heard }
    func lastSaid() async -> String? { said }
    func lastAdviceUse() async -> AdviceUse? { use }
    func items(_ l: DayList) async -> [ListItem] { (lists[l] ?? []).map { ListItem(id: "id of " + $0, title: $0) } }
    var vitalis = VitalisOpening.open(waiting: 0)
    func openVitalis() async -> VitalisOpening { _ = change { $0.vitalis += 1 }; return failing ? .notThere : vitalis }
    func permission(_ p: PermissionPane) async -> Bool? { granted.contains(p) }
    func openSettings(_ p: PermissionPane) async -> Bool { change { $0.opened.append(p) } }
    func startsAtLogin() async -> Bool { false }
    func checkModel() async -> ModelState { model }
    func backUp() async -> Bool { change { $0.backups += 1 } }
    func quit() async { _ = change { $0.quits += 1 } }
    func restart() async { _ = change { $0.restarts += 1 } }
}

final class Hand: @unchecked Sendable { var time: TimeInterval = 1000 }

/// A router on a fake host with a clock that moves two seconds per sentence.
struct Desk {
    let host = FakeHost(), clock = Hand(), router: CommandRouter, dialogue: Dialogue
    init(_ commands: [any Command] = CommandRouter.standard) {
        let c = clock; dialogue = Dialogue(now: { c.time }); router = CommandRouter(commands: commands, host: host, dialogue: dialogue, now: { c.time })
    }

    @discardableResult
    func say(_ text: String, _ trigger: CommandTrigger = .wakeWord, confidence: Double? = 0.9, locked: Bool? = false, inCall: Bool? = false, kill: Bool = false,
             tainted: Bool = false, noisy: Bool = false, approvals: Bool = true, began: TimeInterval? = nil) async -> CommandReply? {
        clock.time += 2
        return await router.handle(CommandTurn(text: text, context: CommandContext(trigger: trigger, locked: locked, killSwitch: kill, tainted: tainted, noisy: noisy),
                                               startedAt: trigger == .typed ? nil : began ?? clock.time, confidence: trigger == .typed ? nil : confidence, inCall: inCall, spokenApprovals: approvals))
    }
}
