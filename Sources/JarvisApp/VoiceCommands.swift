import AppKit
import AVFoundation
import ConsoleCore
import Foundation
import JarvisAdvisor
import JarvisCommands
import JarvisCore
import JarvisLaunch
import JarvisLLM
import JarvisPlan
import JarvisScheduler
import JarvisSpeech
import JarvisSuite
import JarvisTurn
import KitAdvice

/// Does what the voice commands decide. Rules, tiers and the "yes" are in `CommandRouter`; nothing here is reached any other way.
/// In test mode nothing outside the test folder is touched: no System Settings page, no download; `report` says what would have happened.
final class AppCommandHost: CommandHost, @unchecked Sendable {
    private unowned let app: AppController
    private let dataDir: String, offline: Bool, testMode: Bool
    /// Main thread only.
    @MainActor private var pretended: [String] = []
    @MainActor func pretend(_ what: String) { pretended.append(what) }
    /// What was said and heard last, set by the app after each turn. Memory only.
    @MainActor var heard = HeardText.nothing
    @MainActor var said: String?

    init(app: AppController) { self.app = app; dataDir = app.args.dataDir; offline = app.args.offline; testMode = app.args.testMode }

    private func voice<T: Sendable>(_ f: @MainActor (HandsFree) -> T) async -> T { await MainActor.run { f(app.voice) } }

    private func runtime() async -> Runtime { await MainActor.run { app.runtime } }

    // MARK: settings

    func speaksReplies() async -> Bool { await MainActor.run { app.runtime.speechEnabled } }
    func setSpeaksReplies(_ on: Bool) async { await MainActor.run { app.speakReplies(on) } }
    func pace() async -> SpeechPace { await voice { $0.pace } }
    func setPace(_ p: SpeechPace) async { await voice { $0.pace = p } }
    func voices() async -> (current: VoiceOption?, others: [VoiceOption]) {
        await voice { v in
            let id = v.voiceID, all = v.voices
            return (all.first { $0.id == id }.map { VoiceOption(id: $0.id, name: $0.name) }, all.filter { $0.id != id }.map { VoiceOption(id: $0.id, name: $0.name) })
        }
    }
    func useVoice(_ id: String) async -> Bool { await MainActor.run { let ok = app.voice.use(voice: id); app.tickVoice(); return ok } }

    private func house() async -> HouseSettings { HouseSettings(runtime: await runtime(), modelURL: config?.baseURL.absoluteString) }
    func quietHours() async -> QuietSpan? { await house().quietHours() }
    func setQuietHours(_ q: QuietSpan) async -> Bool { await house().setQuietHours(q) }
    func listensOnBattery() async -> Bool { await voice { $0.settings.wakeOnBattery } }
    func setListensOnBattery(_ on: Bool) async -> Bool { await voice { $0.listenOnBattery(on) } }
    func needsHeyFirst() async -> Bool { await voice { $0.settings.heyFirst } }
    func setNeedsHeyFirst(_ on: Bool) async -> Bool { await voice { $0.needHeyFirst(on) } }
    func language() async -> String { await voice { $0.settings.locale } }
    func setLanguage(_ l: String) async -> Bool { await voice { $0.use(language: l) } }
    func speechModelInstalled(_ l: String) async -> Bool { await HandsFree.modelInstalled(l) }
    func downloadSpeechModel(_ l: String, use: Bool) async {
        await MainActor.run { if testMode { pretended.append("download \(l)") } else { app.voice.downloadModel(language: l, thenUse: use) } }
    }

    // MARK: safety

    func restrict(_ r: Restriction) async -> Bool {
        guard await house().restrict(r) else { return false }
        await MainActor.run { app.refreshTasks() }
        return true
    }
    func damagedSwitches() async -> String? { await house().damagedSwitches() }
    private var config: LLMConfig? { LLMConfig.loadChecked(testMode: testMode, offline: offline).config }
    func modelView() async -> JarvisCommands.ModelView { await house().modelView() }
    func withdraw(_ categories: [String]) async -> Bool {
        let ok = await house().withdraw(categories)
        await MainActor.run { app.setupModel.reload(); app.refreshTasks() }
        return ok
    }

    // MARK: system

    func show(_ w: CommandWindow) async { await MainActor.run { w == .panel ? app.popPanel() : app.showSetup() } }
    func hide(_ w: CommandWindow) async { await MainActor.run { w == .panel ? app.panel.orderOut(nil) : app.setupWindow?.close() } }
    func lastHeard() async -> HeardText { await MainActor.run { heard } }
    func lastSaid() async -> String? { await MainActor.run { said } }
    func lastAdviceUse() async -> AdviceUse? { await house().lastAdviceUse() }
    func items(_ list: DayList) async -> [ListItem] {
        let rt = await runtime(), d = await rt.daySummary(), tz = rt.options.timeZone
        let items: [DayItem]
        switch list { case .overdue: items = d.overdue; case .today: items = d.today; case .later: items = d.later; case .noTime: items = d.noTime; case .done: return d.doneToday.map { ListItem(id: $0.id.uuidString, title: $0.title) } }
        await rt.pipeline.shown(items.map(\.id))
        return items.map { i in ListItem(id: i.id.uuidString, title: i.title, line: i.due.map { "\(i.title), \(Voice.describe($0, now: d.now, timeZone: tz))" }) }
    }
    func permission(_ p: PermissionPane) async -> Bool? {
        let s: String
        switch p {
        case .microphone: s = AppleTranscriber.status().microphone
        case .speechRecognition: s = AppleTranscriber.status().speech
        case .notifications: s = await UNNotificationSink.authorizationStatus()
        }
        return ["authorized", "provisional", "ephemeral"].contains(s) ? true : s == "notDetermined" ? nil : false
    }
    func openSettings(_ p: PermissionPane) async -> Bool {
        let kind: PermissionKind
        switch p { case .microphone: kind = .microphone; case .speechRecognition: kind = .speechRecognition; case .notifications: kind = .notifications }
        return await MainActor.run {
            if testMode { pretended.append("settings \(p.rawValue)"); return true }
            return URL(string: kind.settingsURL).map { NSWorkspace.shared.open($0) } ?? false
        }
    }
    func startsAtLogin() async -> Bool { LoginItem.isOn }

    func checkModel() async -> ModelState { await house().checkModel() }

    /// The backup script of this project, for Jarvis' own folder only, into a folder beside it.
    func backUp() async -> Bool {
        guard let script = Bundle.main.path(forResource: "backup_data", ofType: "sh") else { return false }
        let none = "/var/empty/none"
        return await Self.run("/bin/bash", [script, "--out", dataDir + "-Backups", "--jarvis-dir", dataDir, "--vitalis-dir", none, "--apps-dir", none], limit: 120)
    }
    private static func run(_ tool: String, _ args: [String], limit: TimeInterval) async -> Bool {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        return await withCheckedContinuation { c in
            p.terminationHandler = { c.resume(returning: $0.terminationStatus == 0 && $0.terminationReason == .exit) }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume(returning: false); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { if p.isRunning { p.terminate() } }
        }
    }

    func openVitalis() async -> VitalisOpening {
        let mayStart = !testMode, path = SuiteWiring.switchesPath()
        let v = VitalisVoice(access: LiveSiblings(launcher: { app in mayStart ? await AppLauncher.launch(app) : false }), switches: { SuiteSwitches.load(path: path) })
        switch await v.open() { case .open(let n): return .open(waiting: n); case .linkOff: return .linkOff; case .notThere: return .notThere }
    }

    func quit() async { leave() }
    /// A small helper waits for this process to end and opens the same bundle with the same arguments, so a test run stays a test run.
    func restart() async {
        let bundle = Bundle.main.bundlePath
        guard bundle.hasSuffix(".app") else { return leave() }
        let home = ProcessInfo.processInfo.environment["JARVIS_SUITE_HOME"].map { ["--env", "JARVIS_SUITE_HOME=" + $0] } ?? []
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; shift; exec /usr/bin/open -n \"$@\"", "restart", String(getpid()), bundle] + home + ["--args"] + CommandLine.arguments.dropFirst()
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { await MainActor.run { app.show(reply: "I could not restart myself.") }; return }
        leave()
    }
    /// After the reply was spoken, at most ten seconds later.
    private func leave() {
        Task { [app] in
            for i in 0..<50 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if i >= 7, await MainActor.run(body: { !app.voice.speech.isBusy }) { break }
            }
            await MainActor.run { NSApp.terminate(nil) }
        }
    }

    /// For scripts, in test mode only.
    @MainActor func report() async -> [String: String] {
        let q = await quietHours(), sw = SuiteSwitches.load(path: SuiteWiring.switchesPath()), v = app.voice!
        return ["speaks": String(app.runtime.speechEnabled), "pace": v.pace.rawValue, "voice": v.voices.first { $0.id == v.voiceID }?.name ?? "", "voices": v.voices.map(\.name).joined(separator: ","),
                "quiet": q.map { "\($0.start)-\($0.end)" } ?? "", "battery": String(v.settings.wakeOnBattery), "hey_first": String(v.settings.heyFirst), "language": v.settings.locale,
                "kill": String(sw.killSwitch), "siblings": String(sw.siblingsEnabled), "spoken_approvals": String(sw.spokenApprovals),
                "allowed": await modelView().allowed.joined(separator: ","), "setup_open": String(app.setupWindow?.isVisible == true), "pretended": pretended.joined(separator: ",")]
    }
}

struct PretendLauncher: Launching {
    let host: AppCommandHost
    func launch(_ t: LaunchTarget) async -> LaunchOutcome {
        await MainActor.run {
            switch t {
            case .app(let id): host.pretend("app \(id)")
            case .link(let u): host.pretend("link \(u.absoluteString)")
            case .shortcut(let n, _): host.pretend("shortcut \(n)")
            }
        }
        return .done
    }
}

extension AppController {
    /// Voice and typed commands, after the safety cards and before everything else.
    func voiceCommand(_ text: String) async -> String? {
        // "Quiet hours from ten to seven and read my list": a rule for one command would take the first half and drop the second.
        if PlanCut.isSeveral(utterance: text, commands: CommandRouter.standard) { await commands.leaveToOthers(); return nil }
        let door = DoorTurn.current
        let trigger: CommandTrigger
        switch door?.trigger { case nil: trigger = .typed; case .pushToTalk?: trigger = .hotkey; case .wakeWord?: trigger = .wakeWord; case .followUp?: trigger = .followUp }
        let state = voice.approvalState(), sw = SuiteSwitches.load(path: SuiteWiring.switchesPath())
        let turn = CommandTurn(text: text, context: CommandContext(trigger: trigger, headphones: voice.headphones, locked: state.screenLocked, killSwitch: sw.killSwitch, noisy: door?.noisy ?? false),
                               startedAt: door?.startedAt, confidence: door?.confidence, inCall: state.inCall, spokenApprovals: sw.spokenApprovals)
        guard let r = await commands.handle(turn) else { return nil }
        door?.asksBack = r.asks; door?.screen = r.screen
        return r.spoken
    }

    /// After every turn: what "say that again" and "what did you hear" may repeat. Nothing of a safety card or a private sentence.
    func noteTurn(_ r: TurnDesk.Result, _ text: String) {
        guard r.card == nil else { commandHost.heard = .nothing; commandHost.said = nil; Task { await commands.forget() }; return }
        let isPrivate = HealthClauses.matches(text) || desk.log.turns.last?.isPrivate == true || (!r.isDoorCommand && runtime.replyHistory().last?.utterance == "(private note)")
        commandHost.heard = isPrivate ? .privateWords : .words(text)
        commandHost.said = r.lines.isEmpty || r.isHushed ? nil : (r.aloud.isEmpty ? r.lines : r.aloud).joined(separator: " ")
    }

    /// Takes the place of `SystemLauncher` in a test run: nothing is opened, `report` says what would have been.
    func launcher() -> any Launching { args.testMode ? PretendLauncher(host: commandHost) : SystemLauncher() }

    func speakReplies(_ on: Bool) { runtime.speechEnabled = on; muteItem.state = on ? .on : .off; voice.keep(muted: !on) }
    func tickVoice() { for i in voiceMenu.items { i.state = i.representedObject as? String == voice.voiceID ? .on : .off } }
}
