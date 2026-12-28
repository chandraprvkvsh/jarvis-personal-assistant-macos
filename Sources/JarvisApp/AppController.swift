import AppKit
import SwiftUI
import UserNotifications
import AVFoundation
import JarvisCore
import JarvisSuite
import JarvisCommands
import JarvisLaunch
import JarvisTrace
import JarvisTurn
import JarvisRituals
import JarvisStore
import JarvisLLM
import JarvisScheduler
import JarvisSpeech
import JarvisVoice
import KitVoice
import JarvisControl
import ConsoleCore

struct AppArgs {
    /// Always false in an installed Jarvis: the arguments that lead to it are not compiled in (`JARVIS_TEST_DOORS` in Package.swift).
    private(set) var testMode = false
    var offline = false
    var dataDir = Runtime.defaultDataDir
    private(set) var socket: String?
    var clock: Date?
    var tz = TimeZone.current
    var noHotKey = false
    /// Test mode only: start as if macOS had taken the microphone permission away.
    var testNoMicrophone = false
    var showPanel = false

    init(_ argv: [String]) {
        var i = 0
        func val() -> String? { i += 1; return i < argv.count ? argv[i] : nil }
        while i < argv.count {
            switch argv[i] {
            #if JARVIS_TEST_DOORS
            case "--test-mode": testMode = true
            case "--test-no-microphone": testNoMicrophone = true
            case "--socket": socket = val()
            #else
            case "--test-mode", "--test-no-microphone", "--socket":
                FileHandle.standardError.write(Data("this build has no test mode and no control socket; use scripts/build_app.sh --with-test-doors\n".utf8)); exit(2)
            #endif
            case "--offline": offline = true
            case "--no-hotkey": noHotKey = true
            case "--show-panel": showPanel = true
            case "--data-dir": if let v = val() { dataDir = v }
            case "--tz": if let v = val(), let z = TimeZone(identifier: v) { tz = z }
            case "--clock":
                if let v = val() {
                    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = "yyyy-MM-dd HH:mm"
                    clock = f.date(from: v)
                }
            default: break
            }
            i += 1
        }
    }
}

/// The clock of a test run, known only after the data was opened.
final class PretendTime: @unchecked Sendable {
    private let lock = NSLock(); private var _clock: FakeClock?
    var clock: FakeClock? { get { lock.withLock { _clock } } set { lock.withLock { _clock = newValue } } }
    var now: Date? { clock?.now() }
}


@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    let args: AppArgs
    var runtime: Runtime!
    var status: NSStatusItem!
    var panel: ReactorPanel!
    let hud = HUDModel()
    let dashModel = DashboardModel()
    var dashWindow: DashboardWindow?
    var dashTimer: Timer?
    let hotKey = HotKey()
    var hotKeyStatus: Int32?
    let ptt = PushToTalk()
    var server: ControlServer?
    var voice: HandsFree!
    var stateItem: NSMenuItem!
    var handsFreeItem: NSMenuItem!
    private var talkKeyItem: NSMenuItem!
    private var resumeItem: NSMenuItem!
    /// Who serves the hotkey press: the hands-free session or push-to-talk.
    var talkKey = TalkKey()
    /// The answer to the last spoken turn was a question, and nothing has answered it. For push-to-talk; the hands-free session is told by `turnFinished`.
    private var asking = false
    /// The panel was opened by the wake word, so it goes away again by itself.
    var panelOpenedByVoice = false
    var suiteHandles: SuiteWiring.Handles?
    /// Every request, typed or spoken, goes through this.
    var desk: TurnDesk!
    var setupModel: AdviceSetupModel!
    var setupWindow: AdviceSetupWindow?
    var pttStartedAt: TimeInterval = 0
    /// The last push-to-talk recording on its way to `submit`.
    private var pttTurn: Task<Void, Never>?
    lazy var commandHost = AppCommandHost(app: self)
    lazy var commands = CommandRouter(commands: Launch.around(CommandRouter.standard, dataDir: args.dataDir, launcher: launcher()), host: commandHost, dialogue: talk?.dialogue, now: voice.now)
    /// What "that one" means; the reminders and the commands share it.
    var talk: DialogueDesk?
    let muteItem = NSMenuItem(title: "Speak replies", action: #selector(menuToggleSpeech(_:)), keyEquivalent: "")
    let voiceMenu = NSMenu()
    private var waiting = false
    /// Turns being worked on.
    private var turns = 0 { didSet { showThinking() } }
    /// Recordings of the talk key whose last words the recogniser still writes. It takes up to two seconds, and must not look like nothing happened.
    private var settling = 0 { didSet { showThinking() } }
    /// The same for the hands-free session, which reports when it is through.
    private var sessionSettles = false { didSet { showThinking() } }
    private func showThinking() { let on = turns > 0 || settling > 0 || sessionSettles; if hud.thinking != on { hud.thinking = on } }
    /// Approvals that were on a visible panel or brought it up. A panel closed on purpose does not come back for them.
    private var offered: Set<String> = []
    private var gate = SettleGate()
    /// When a safety card was shown last, on the clock of the runtime.
    private var lastCard: Date?

    init(args: AppArgs) { self.args = args }

    func applicationDidFinishLaunching(_ n: Notification) {
        let zone = args.tz, testMode = args.testMode, pretendTime = PretendTime()
        // A test run counts "until five" on its pretended clock.
        let speech = HandsFree(dataDir: args.dataDir, testMode: testMode, microphone: !(testMode && args.testNoMicrophone), wall: { (pretendTime.now ?? Date(), testMode ? zone : .current) })
        do {
            runtime = try Runtime(RuntimeOptions(dataDir: args.dataDir, testMode: args.testMode, offline: args.offline, startClock: args.clock, timeZone: args.tz, priority: true),
                                  sink: args.testMode ? nil : UNNotificationSink(), speaker: speech.speech)
        } catch {
            // Never quietly: without the database there are no reminders.
            NSLog("Jarvis could not open its data: \(error)")
            if !args.testMode {
                let a = NSAlert(); a.alertStyle = .critical; a.messageText = StartFailure.title; a.informativeText = StartFailure.text(dataDir: args.dataDir)
                a.addButton(withTitle: "Quit"); NSApp.activate(ignoringOtherApps: true); a.runModal()
            }
            exit(StartFailure.exitCode)
        }
        voice = speech
        runtime.speechEnabled = !speech.settings.muted      // before anything can speak
        pretendTime.clock = runtime.fakeClock
        suiteHandles = TurnWiring.install(on: runtime, allowLaunch: !args.testMode, showDay: { [weak self] in await MainActor.run { _ = self?.showDay() } },
                                          advisor: AdviceDesk.advisor(for: runtime), plans: PlanDoor(commands: CommandRouter.standard, host: commandHost, state: { [weak self] in
                                              await MainActor.run { let s = self?.voice.approvalState(); return PlanDoor.State(locked: s?.screenLocked, inCall: s?.inCall, noisy: self?.voice.noisy ?? false) }
                                          }))
        talk = TurnWiring.dialogue(on: runtime)
        talk?.dialogue.use(clock: speech.now)
        desk = TurnDesk(runtime: runtime, speaker: SpokenReplies(out: speech.speech, now: speech.now, enabled: { [weak self] in self?.runtime.speechEnabled ?? false }),
                        monotonic: speech.now, systemState: { [weak speech, weak self] in
                            // Read for every spoken approval, so a switch counts at once.
                            self?.desk?.model.settings.voiceApprovals = SuiteSwitches.load(path: SuiteWiring.switchesPath()).spokenApprovals
                            return speech?.approvalState() ?? (nil, nil)
                        },
                        doorCommand: { [weak self] t in await self?.localCommand(t) })
        // A reply that is still being written: show it, and read it out when it was typed. Whatever stops the speech stops the reply.
        desk.live = { [weak self] l in
            guard let self else { return }
            self.show(reply: l.screen)
            guard let say = l.say, self.runtime.speechEnabled else { return }
            if l.corrects { self.voice.speech.stopNow() }
            self.voice.speech.enqueue(say)
        }
        speech.speech.onStop { [weak self] in DispatchQueue.main.async { MainActor.assumeIsolated { self?.desk?.model.stopLiveReply() } } }
        desk.model.killSwitchOn = { SuiteSwitches.load(path: SuiteWiring.switchesPath()).killSwitch }
        setupModel = AdviceSetupModel(dataDir: args.dataDir, modelURL: runtime.modelURL)
        setupModel.saved = { [weak self] in self?.refreshTasks() }
        panel = ReactorPanel(model: hud); hide(panel)
        panel.sounding = { [weak self] in self?.voice.speech.isSounding ?? false }
        if args.testMode { hud.testLabel = "TEST RUN, made-up data. Not your Jarvis." }
        hud.timeZone = args.tz; hud.now = { [weak self] in self?.runtime.clock.now() ?? Date() }
        hud.close = { [weak self] in self?.closePanel() }; panel.onEscape = { [weak self] in self?.closePanel() }
        hud.submit = { [weak self] t in self?.submit(t) }
        hud.openDay = { [weak self] in self?.showDay() }
        hud.openSetup = { [weak self] in self?.showSetup() }
        hud.answerCard = { [weak self] yes in self?.answerCard(yes) }
        hud.closeCard = { [weak self] in self?.closeCard() }
        hud.decide = { [weak self] id, ok in if self?.gate.accepts(at: ProcessInfo.processInfo.systemUptime) == true { self?.decide(id, ok) } }
        dashModel.submit = { [weak self] t in self?.submit(t) }
        runtime.onNag = { [weak self] nag in DispatchQueue.main.async { self?.reminded(nag.line) } }
        if let rituals = TurnWiring.rituals(on: runtime) {
            // Not into a call, and not to an empty room: it waits and is said later the same day.
            runtime.proactive = { [weak self, weak engine = runtime] in
                let busy = await MainActor.run { () -> Bool in
                    guard let self else { return true }
                    let s = self.voice.approvalState()
                    return s.screenLocked == true || s.inCall == true || self.hud.card != nil
                }
                if busy { return [] }
                var lines: [String] = []
                if let engine { lines = await TurnWiring.findings(on: engine) }
                lines += await rituals.tick()
                if !lines.isEmpty {
                    guard let engine else { return [] }
                    // The findings of a research and their links are for the screen; the list was missing there.
                    let (aloud, whole) = await TurnWiring.unasked(lines, on: engine)
                    await MainActor.run { self?.unasked = (aloud.joined(separator: "\n"), whole) }
                    return aloud
                }
                guard let self else { return lines }
                // Nothing that must be said: perhaps a remark of its own.
                guard let line = await rituals.checkIn(await self.presence()) else { return [] }
                await self.voice.willOffer()
                return [line]
            }
        }
        // Unknown counts as locked: then a private title is neither shown nor said.
        runtime.overheard = { [weak self] in await MainActor.run { let s = self?.voice.approvalState(); return s?.screenLocked != false || s?.inCall == true } }
        runtime.onProactive = { [weak self, weak engine = runtime] line in
            Task { @MainActor in
                // A line said unasked has its whole text kept beside it; a research line has its findings in the engine.
                var shown = line
                if let self, self.unasked.aloud == line { shown = self.unasked.whole }
                else if let engine { shown = await TurnWiring.onScreen(line, on: engine) }
                self?.show(reply: shown); self?.surface()
            }
        }
        runtime.onReply = { [weak self] _ in DispatchQueue.main.async { self?.refreshTasks() } }
        buildStatusItem()
        companions.start()
        voice.submit = { [weak self] t in
            let trigger: VoiceTrigger
            switch t.trigger { case .hotkey: trigger = .pushToTalk; case .wakeWord: trigger = .wakeWord; case .followUp: trigger = .followUp }
            self?.submit(spoken: RecognizedSpeech(text: t.text, confidence: t.confidence, startedAt: t.startedAt), trigger, noisy: t.noisy)
        }
        voice.lost = { [weak self] why, words in MainActor.assumeIsolated { self?.dropTalk(why, words) } }
        voice.note = { [weak self] t, up in self?.show(note: t); if up { self?.surface() } }
        voice.hush = { [weak self] t in self?.desk.hush(saidAt: t) }
        voice.show = { [weak self] t in self?.show(reply: t) }
        voice.alert = { [weak self] t in self?.show(reply: t); self?.surface() }
        voice.changed = { [weak self] s in self?.voiceChanged(s) }
        voice.mayMakeSound = { [weak self] in await self?.mayMakeSound() ?? false }
        voice.speaksReplies = { [weak self] in self?.runtime.speechEnabled ?? false }
        voice.resume()
        if !args.noHotKey {
            HotKey.onPress = { [weak self] in self?.pressToTalk() }
            HotKey.onRelease = { [weak self] in self?.releaseToTalk() }
            hotKeyStatus = hotKey.register()
            if !args.testMode {
                let gone: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.loseRelease() } }
                for n in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] { NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main, using: gone) }
                DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main, using: gone)
            }
            ptt.onDropped = { [weak self] why, words in MainActor.assumeIsolated { self?.dropTalk(why == .tooLong ? .heldTooLong : .soundMissing, words) } }
        }
        if let line = TalkKey.menuLine(status: hotKeyStatus) { talkKeyItem.title = line; talkKeyItem.isHidden = false }
        if !args.testMode {
            runtime.startTimer(every: 15)
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.runtime.tick(); self?.refreshTasks() }
            }
            // Every part keeps the zone of the launch, so "at 3" would mean the old place's 3.
            NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, TimeZone.current.secondsFromGMT() != self.args.tz.secondsFromGMT() else { return }
                    self.show(reply: "This Mac is now on \(TimeZone.current.identifier) time and I still count in \(self.args.tz.identifier) time. Say \"restart yourself\" before you set a time.")
                    self.surface()
                }
            }
        }
        #if JARVIS_TEST_DOORS
        if let path = args.socket { startControl(path) }
        #endif
        // The model reads its unchanging beginning now, not while the first sentence waits. A test counts its requests.
        if !args.testMode { TurnWiring.brain(on: runtime)?.warmUp() }
        refreshTasks()
        if args.showPanel { popPanel() }
        // One line, and the panel with it: a reply set on a hidden panel is never seen.
        let access = args.testMode ? nil : AppleTranscriber.status()
        var start: [String] = []
        if !args.noHotKey && hotKeyStatus != 0 { start.append("The Control+Option+J hotkey is taken or blocked (code \(hotKeyStatus ?? -1)). Use the menu bar item or type.") }
        if let l = StartupNotice.line(usesModel: runtime.usesModel, offline: args.offline, hostWarning: runtime.hostWarning,
                                      needsPermissions: access?.speech == "notDetermined" || access?.microphone == "notDetermined") { start.append(l) }
        if !start.isEmpty { show(reply: start.joined(separator: " ")); surface() }
    }

    /// Momentum, Project Wellbeing and Vitalis.
    private lazy var companions = CompanionMenu(runtime: runtime, mayStart: Companions.allowed(bundleID: Bundle.main.bundleIdentifier, testMode: args.testMode, dataDir: args.dataDir,
                                                                                              defaultDataDir: Runtime.defaultDataDir, environment: ProcessInfo.processInfo.environment))

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        return true
    }

    /// What decides whether Jarvis may speak first.
    private func presence() -> Presence {
        let s = voice.approvalState(), idle = args.testMode ? 0 : CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let resting: Bool
        switch voice.state { case .off, .armed, .paused, .error: resting = true; default: resting = false }
        return Presence(screenLocked: s.screenLocked, inCall: s.inCall, busy: !resting || voice.speech.isBusy || turns > 0 || hud.card != nil || !desk.model.pendingApprovals.isEmpty || desk.model.killSwitchOn(), idle: idle, cardAt: lastCard)
    }

    // MARK: UI

    func buildStatusItem() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = status.button { b.image = Theme.menuBarImage("Jarvis"); b.toolTip = "Jarvis" }
        let menu = NSMenu()
        stateItem = menu.addItem(withTitle: SessionState.off.words, action: nil, keyEquivalent: "")
        talkKeyItem = menu.addItem(withTitle: "", action: nil, keyEquivalent: ""); talkKeyItem.isHidden = true
        resumeItem = menu.addItem(withTitle: "Resume listening now", action: #selector(menuResume), keyEquivalent: "")
        resumeItem.target = self; resumeItem.isHidden = !voice.canResume
        handsFreeItem = menu.addItem(withTitle: "Hands-free (wake word)", action: #selector(menuHandsFree), keyEquivalent: "")
        handsFreeItem.target = self; handsFreeItem.state = voice.settings.handsFree ? .on : .off
        let echo = menu.addItem(withTitle: "Hear \"stop\" over the loudspeaker (trial)", action: #selector(menuEcho(_:)), keyEquivalent: "")
        echo.target = self; echo.state = voice.settings.echoCancel ? .on : .off
        echo.toolTip = "Needs hands-free. Takes Jarvis' own voice out of the microphone while it speaks. Other sound may get quieter; switch it off if Jarvis hears you worse."
        menu.addItem(.separator())
        menu.addItem(withTitle: "Show my day", action: #selector(menuDay), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show Jarvis", action: #selector(menuShow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Advice setup (what the model may see)", action: #selector(menuSetup), keyEquivalent: "").target = self
        muteItem.state = runtime.speechEnabled ? .on : .off; muteItem.target = self; menu.addItem(muteItem)
        let voices = NSMenuItem(title: "Voice", action: nil, keyEquivalent: ""), list = voiceMenu
        for v in voice.voices {
            let i = NSMenuItem(title: "\(v.name) (\(v.language))", action: #selector(menuVoice(_:)), keyEquivalent: "")
            i.target = self; i.representedObject = v.id; i.state = v.id == voice.voiceID ? .on : .off
            list.addItem(i)
        }
        voices.submenu = list; menu.addItem(voices)
        menu.addItem(withTitle: "Download speech model", action: #selector(menuModel), keyEquivalent: "").target = self
        let login = NSMenuItem(title: "Open at login", action: #selector(menuLogin(_:)), keyEquivalent: ""); login.state = LoginItem.isOn ? .on : .off; login.target = self; menu.addItem(login)
        menu.addItem(withTitle: "Set up permissions (microphone, speech, notifications)", action: #selector(menuPermissions), keyEquivalent: "").target = self
        companions.add(to: menu)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
    }
    @objc func menuShow() { popPanel() }
    @objc func menuDay() { showDay() }
    @objc func menuSetup() { showSetup() }
    @objc func menuEcho(_ i: NSMenuItem) { voice.cancelEcho(!voice.settings.echoCancel); i.state = voice.settings.echoCancel ? .on : .off }
    @objc func menuResume() { voice.resumeNow() }
    @objc func menuHandsFree() { voice.set(!voice.settings.handsFree); handsFreeItem.state = voice.settings.handsFree ? .on : .off }
    @objc func menuModel() { popPanel(); voice.downloadModel() }
    @objc func menuVoice(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        item.menu?.items.forEach { $0.state = $0 === item ? .on : .off }
        voice.choose(voice: id)
    }
    @objc func menuLogin(_ item: NSMenuItem) {
        let on = item.state != .on
        var problem: String?
        do { try LoginItem.set(on) } catch { problem = "I could not change the login setting: \(error.localizedDescription)" }
        item.state = LoginItem.isOn ? .on : .off
        if on, LoginItem.needsConsent { problem = "macOS wants your permission first: allow Jarvis in System Settings, General, Login Items." }
        if let problem { show(reply: problem); surface() }
    }
    @objc func menuToggleSpeech(_ item: NSMenuItem) { speakReplies(item.state != .on) }
    @objc func menuPermissions() {
        Task {
            let sp = await AppleTranscriber.requestAuthorization()
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            let notif = await UNNotificationSink.requestAuthorization()
            await MainActor.run { self.show(reply: PermissionReport.line(speech: sp, microphone: mic, notifications: notif)); self.surface() }
        }
    }

    func popPanel() {
        surface(); if !unseen { panel.makeKey() }
        Task { @MainActor in refreshTasks() }       // after the caller: the talk key records first
    }
    /// The panel comes up by itself. It never takes the keyboard: the user may be typing in another app.
    func surface(byVoice: Bool = false) { settle(); panelOpenedByVoice = byVoice; panel.orderFrontRegardless() }
    /// The close button and Esc. A safety card stays until its own Close.
    private func closePanel() { guard hud.card == nil else { return }; panelOpenedByVoice = false; panel.orderOut(nil) }
    /// The panel came up or its content moves: Approve and Reject wait until it stands still.
    private func settle() {
        gate.moved(at: ProcessInfo.processInfo.systemUptime)
        if hud.settled { hud.settled = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + SettleGate.wait + 0.05) { [weak self] in
            guard let self, !self.hud.settled, self.gate.accepts(at: ProcessInfo.processInfo.systemUptime) else { return }
            self.hud.settled = true
        }
    }
    private func reminded(_ line: String) {
        if turns == 0 { hud.heard = "" }        // it is no answer to the last request
        show(reply: line); refreshTasks(); surface()
    }
    private func showApprovals() {
        let now = desk.model.pendingApprovals
        if now.map(\.id) != hud.approvals.map(\.id) { settle() }
        hud.approvals = now
    }
    func show(reply: String) { settle(); hud.reply = reply }
    /// Beside the reply, in the panel as it is: it does not come up for this.
    func show(note: String) { if hud.note != note { settle(); hud.note = note } }
    private var saidUnreadable = false
    func refreshTasks() {
        setupModel.refreshBadge()
        hud.badge = setupModel.badge; showApprovals()
        Task { @MainActor in await desk.dropExpired(); showApprovals() }
        Task {
            // The lists on screen stay as they are when the data cannot be read; they do not turn empty.
            // It is said once: this runs after every reply, and would write over what was just answered.
            guard await runtime.dataReadable() else { await MainActor.run { if !self.saidUnreadable { self.saidUnreadable = true; self.show(reply: Pipeline.unreadableLine) } }; return }
            await MainActor.run { self.saidUnreadable = false }
            let t = await runtime.taskSnapshot().filter { $0["status"] == "open" }
            let visible = await MainActor.run { self.dashWindow?.isVisible == true }
            let day = visible ? await runtime.daySummary() : nil
            let crmLines = visible ? await (self.suiteHandles?.crmLines() ?? []) : []
            let cards = visible ? SuiteWiring.cards(switches: SuiteSwitches.load(path: SuiteWiring.switchesPath()), timeZone: self.args.tz, crm: crmLines) : []
            await MainActor.run { if t.count != self.hud.tasks.count { self.settle() }; self.hud.tasks = t; self.voice.expect(titles: t.compactMap { $0["title"] }); if let day { self.dashModel.day = day; self.dashModel.suite = cards } }
        }
    }

    // MARK: my day window

    /// Opens the window and brings it to the front. Refreshed on every change, and every 30 s while it is open (never when closed).
    @discardableResult
    func showDay() -> String {
        if dashWindow == nil {
            let w = DashboardWindow(model: dashModel, timeZone: args.tz)
            w.onClose = { [weak self] in self?.dashTimer?.invalidate(); self?.dashTimer = nil }
            dashWindow = w; hide(w)
        }
        Task {
            let day = await runtime.daySummary()
            let crmLines = await (self.suiteHandles?.crmLines() ?? [])
            let cards = SuiteWiring.cards(switches: SuiteSwitches.load(path: SuiteWiring.switchesPath()), timeZone: self.args.tz, crm: crmLines)
            await MainActor.run {
                self.dashModel.day = day
                self.dashModel.suite = cards
                self.panel.orderOut(nil)          // the small panel steps aside; the window has its own input
                self.unseen ? self.dashWindow?.orderFrontRegardless() : self.dashWindow?.makeKeyAndOrderFront(nil)
                if !unseen { NSApp.activate(ignoringOtherApps: true) }
                self.dashTimer?.invalidate()
                let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.refreshTasks() }
                t.tolerance = 10; RunLoop.main.add(t, forMode: .common); self.dashTimer = t
            }
        }
        return "Your day is on screen, sir."
    }
    func hideDay() { dashWindow?.close() }

    /// Commands the app answers itself, with no model: opening and closing the window. Returns what Jarvis says, or nil if not a command.
    func localCommand(_ text: String) async -> String? {
        if ListeningOrder.isPause(text) { return await MainActor.run { voice.pause() } }
        if let line = await voiceCommand(text) { return line }
        guard let cmd = DashboardCommand.parse(text) else { return nil }
        switch cmd {
        case .show:
            await MainActor.run { _ = self.showDay() }
            let day = await runtime.daySummary()
            return "Your day is on screen, sir. " + day.briefing(timeZone: args.tz)
        case .hide:
            await MainActor.run { self.hideDay() }
            return "Tucked away, sir."
        }
    }

    /// A test run opens its windows without showing them: whoever sits at the Mac must not meet a made-up safety card, or type into it.
    private var unseen: Bool { args.testMode && !args.showPanel }
    private func hide(_ w: NSWindow) { if unseen { w.alphaValue = 0; w.ignoresMouseEvents = true } }

    // MARK: turns

    /// Typed, in either text box.
    func submit(_ text: String) { Task { await typed(text) } }

    /// Typed or sent over the control socket. The reply is read out too, unless it is a safety card: that one is read by the user.
    @discardableResult
    func typed(_ text: String) async -> TurnDesk.Result {
        began(text)
        let r = await desk.typed(text)
        if runtime.speechEnabled, r.card == nil { TurnTrace.$current.withValue(r.trace) { r.unsaid.forEach { voice.speech.enqueue($0) } } }
        ended(r, text, spoken: false)
        return r
    }

    func submit(spoken speech: RecognizedSpeech, _ trigger: VoiceTrigger, noisy: Bool = false) {
        began(speech.text)
        Task {
            if let r = await desk.spoken(speech, trigger: trigger, noisy: noisy) { ended(r, speech.text, spoken: true) } else {
                turns -= 1
                show(reply: TurnDesk.lost); if runtime.speechEnabled { voice.speech.enqueue(TurnDesk.lost) }
                voice.turnFinished(question: false)
            }
        }
    }

    /// The last lines that came unasked, as they are said and as they are shown.
    private var unasked = (aloud: "", whole: "")

    private func began(_ text: String) { turns += 1; asking = false; settle(); hud.heard = text; hud.note = "" }

    private func ended(_ r: TurnDesk.Result, _ text: String, spoken: Bool) {
        turns -= 1
        hud.cardAsks = r.card?.offersToStay ?? false
        if let card = r.card {
            lastCard = runtime.clock.now()
            // The words that led here are not kept on screen.
            hud.card = card; hud.heard = ""; hud.reply = ""; dashModel.lastHeard = ""
            surface()
        } else { show(reply: r.screen); dashModel.lastHeard = text }
        dashModel.reply = r.screen
        hud.recent = desk.log.turns.reversed()
        refreshTasks()
        // Approve and Reject are on the panel only, so a new one brings it up, also after a turn typed in the "my day" window.
        let waiting = Set(desk.model.pendingApprovals.map(\.id))
        if !panel.isVisible, !waiting.isSubset(of: offered) { surface() }
        offered = waiting
        // Only a part of the answer is said, so all of it must be in sight. The keyboard stays where the user is typing.
        if r.isOnScreen { surface() }
        noteTurn(r, text)
        asking = r.asksBack && spoken && !r.isSilenced
        // A typed question is answered by typing, so no microphone opens for it. After a spoken answer the talk may go on without the name,
        // but not after a card, health, or while something waits for approval.
        voice.turnFinished(question: asking, goesOn: spoken && r.card == nil && !r.isHushed && !r.isSilenced && desk.model.pendingApprovals.isEmpty && runtime.speechEnabled)
    }

    func answerCard(_ yes: Bool) { hud.cardAsks = false; show(reply: desk.answerOffer(yes: yes)) }
    func closeCard() { desk.model.dismissCrisis(); hud.card = nil; hud.cardAsks = false }
    func decide(_ id: String, _ approve: Bool) {
        settle()        // the next one moves up into its place
        asking = false; voice.questionAnswered()
        Task { let line = await desk.decide(id, approve: approve); show(reply: line); refreshTasks() }
    }

    func showSetup() {
        setupModel.reload()
        if setupWindow == nil { setupWindow = AdviceSetupWindow(model: setupModel); hide(setupWindow!) }
        unseen ? setupWindow?.orderFrontRegardless() : setupWindow?.makeKeyAndOrderFront(nil)
        if !unseen { NSApp.activate(ignoringOtherApps: true) }
    }

    // MARK: voice

    func pressToTalk() {
        if talkKey.releaseWasLost(at: voice.now()) { loseRelease(pressedAgain: true) }
        voice.speech.hold()     // a reminder that is due now must not get into the recording
        TurnWiring.brain(on: runtime)?.warmUp()
        popPanel()
        // On a copy: the press may switch hands-free on, which reports its state at once, and that report reads `talkKey`.
        var key = talkKey
        // First the key, then the silence: whoever takes the press must see that it came over a line. "Cancel that" is about the line then.
        let taken = key.press(overLine: voice.speech.isSounding) { voice.hotkeyDown() }
        voice.speech.stopNow()
        guard taken else { return }
        talkKey = key
        if talkKey.holder == .session { hud.heard = ""; return }
        ptt.onPartial = { [weak self] t in DispatchQueue.main.async { self?.settle(); self?.hud.heard = t } }
        do { pttStartedAt = voice.now(); try ptt.start(locale: voice.settings.locale, hints: voice.expected); hud.listening = true; hud.recording = true; hud.heard = ""; drawIcon(voice.state)
        } catch SpeechError.notAuthorized(let what) {
            talkKey.failed(); voice.speech.letGo()
            show(reply: "I need \(what) permission first. Use the menu bar item: Set up permissions.")
        } catch { talkKey.failed(); voice.speech.letGo(); show(reply: "I cannot listen right now: \(error)") }
    }

    /// The key is up and its request has gone out: lines that waited may be spoken. Not before, or they would run into the last words of it.
    private func speakAgain(_ s: SessionState) {
        switch s { case .attending, .dictating: return; default: if talkKey.holder == .nobody { voice.speech.letGo() } }
    }

    func voiceChanged(_ s: SessionState) {
        speakAgain(s)
        if case .paused = s { Task { await commands.forget() } }
        followQuestion(s)
        let words = voice.words
        stateItem.title = words
        resumeItem.isHidden = !voice.canResume
        handsFreeItem.state = voice.settings.handsFree ? .on : .off
        let on = voice.settings.handsFree
        hud.status = on ? words : nil
        let active: Bool
        switch s { case .attending, .dictating, .followUp: active = true; default: active = false }
        drawIcon(s)
        if s != .attending { sessionSettles = false }
        if talkKey.holder != .pushToTalk, on || talkKey.holder == .session { hud.listening = active && !sessionSettles }
        if active { TurnWiring.brain(on: runtime)?.warmUp() }      // the name was heard: the sentence follows (at most once in 45 s)
        if active, !panel.isVisible { surface(byVoice: true) }
        if panelOpenedByVoice, s == .armed || s == .off {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self, self.panelOpenedByVoice, self.hud.card == nil, self.hud.approvals.isEmpty, self.voice.state == .armed || self.voice.state == .off, !self.panel.isKeyWindow else { return }
                self.panelOpenedByVoice = false; self.panel.orderOut(nil)
            }
        }
    }

    private func drawIcon(_ s: SessionState) {
        let icon: String?   // nil: the app's own mark
        switch s {
        case _ where hud.recording: icon = "waveform"
        case .attending, .dictating, .followUp: icon = "waveform"
        case .armed, .thinking, .speaking: icon = voice.settings.handsFree ? "ear" : nil
        case .paused, .error: icon = "ear.trianglebadge.exclamationmark"
        case .off where voice.waitsForPermission: icon = "ear.trianglebadge.exclamationmark"
        case .muted: icon = "mic.slash"
        case .off: icon = nil
        }
        let words = "Jarvis: " + (hud.recording ? "Listening" : voice.words)
        status.button?.image = icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: words) } ?? Theme.menuBarImage(words)
        status.button?.toolTip = words
    }

    /// An open question ("Which one?") waits as long as the microphone does. Then it is dropped, and said so.
    private func followQuestion(_ s: SessionState) {
        let was = waiting; waiting = s == .followUp
        if waiting { talk?.questionEnded() } else if was, s == .armed {
            asking = false
            Task { if let line = talk?.unanswered() { show(reply: line); if await mayMakeSound() { voice.speech.enqueue(line) } } }
        }
    }

    /// Earcons and unasked lines: not when replies are silenced, not in quiet hours.
    func mayMakeSound() async -> Bool {
        guard runtime.speechEnabled, let p = try? await runtime.store.preferences() else { return false }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = args.tz
        return !p.inQuietHours(runtime.clock.now(), calendar: cal)
    }

    /// The key counts as held and is not: it was pressed again, or the Mac was locked or went to sleep. Without this the next press would do nothing.
    private func loseRelease(pressedAgain: Bool = false) {
        let words: String
        switch talkKey.holder {
        case .nobody: return
        case .session: words = voice.releaseLost()
        case .pushToTalk: words = ptt.loseRelease()
        }
        dropTalk(.releaseLost, words, pressedAgain: pressedAgain)
    }

    /// What was said was thrown away. Nothing of it is sent, unless it is an emergency: that brings up a safety card. What was heard is shown, so
    /// that a long request need not be thought out again; nothing sends it by itself.
    private func dropTalk(_ why: LostRequest, _ words: String, pressedAgain: Bool = false) {
        talkKey.failed()
        if !pressedAgain { voice.speech.letGo() }      // or a line would begin and be cut off by the new press
        hud.listening = false; hud.recording = false; hud.heard = ""; drawIcon(voice.state)
        if TurnDesk.isUrgent(words) { return submit(spoken: RecognizedSpeech(text: words, confidence: nil, startedAt: pttStartedAt), .pushToTalk) }
        show(reply: why.line(heard: words))
        surface()
    }

    func releaseToTalk() {
        switch talkKey.release() {
        case .nobody: return
        case .session:
            voice.hotkeyUp(); speakAgain(voice.state)
            hud.listening = false; sessionSettles = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.sessionSettles = false }
            return
        case .pushToTalk: break
        }
        hud.listening = false; hud.recording = false; drawIcon(voice.state)
        settling += 1
        // All of this recording: the key may be pressed again while its text settles. The start time tells an early "yes" from one said after the question.
        let key = talkKey, startedAt = pttStartedAt, recording = ptt.stop(), before = pttTurn
        voice.recordingTaken()      // the microphone is closed, so it is not in the recording
        pttTurn = Task {
            defer { settling -= 1 }
            let text = (await recording?.text() ?? "").trimmingCharacters(in: .whitespaces)
            await before?.value     // in the order they were said
            if talkKey.holder == .nobody { voice.speech.letGo() }
            guard let text = key.request(text, questionWaits: asking) else { return }
            guard !text.isEmpty else { await MainActor.run { self.show(reply: "I heard nothing, sir. A first for this office.") }; return }
            submit(spoken: RecognizedSpeech(text: text, confidence: recording?.confidence, startedAt: startedAt), .pushToTalk)
        }
    }

    // MARK: control channel (not in an installed Jarvis)

    #if JARVIS_TEST_DOORS
    /// What the panel shows, for scripts (test mode only).
    private func panelReport() -> [String: String] {
        ["card": hud.card.map { ([$0.title, $0.body] + $0.lines).joined(separator: " | ") } ?? "", "emergency": String(hud.card?.emergency == true), "asks": String(hud.cardAsks),
         "reply": hud.reply, "note": hud.note, "heard": hud.heard, "recent": hud.recent.map { $0.heard ?? "(private)" }.joined(separator: " | "), "badge": hud.badge, "approvals": hud.approvals.map(\.action.preview).joined(separator: " | "), "visible": String(panel.isVisible), "key": String(panel.isKeyWindow), "settled": String(hud.settled), "opacity": String(Double(panel.alphaValue))]
    }
    /// The app draws its own window into a file; the screen is not read.
    private func picture(of window: NSWindow?, to path: String) -> Bool {
        guard let v = window?.contentView else { return false }
        v.layoutSubtreeIfNeeded()
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
        v.cacheDisplay(in: v.bounds, to: rep)
        // The window's own background is not part of the view.
        let whole = NSImage(size: v.bounds.size, flipped: false) { r in
            v.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill(); r.fill() }
            return rep.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        }
        guard let data = whole.tiffRepresentation, let out = NSBitmapImageRep(data: data) else { return false }
        return (try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))) != nil
    }

    func startControl(_ path: String) {
        let rt = runtime!, testMode = args.testMode, offline = args.offline, hk = hotKeyStatus
        let srv = ControlServer(path: path) { [weak self] req in
            switch req.cmd {
            case "ping": return ControlResponse(ok: true, data: ["pong": "1", "test_mode": String(testMode), "model": String(rt.usesModel)])
            case "dashboard":
                let day = await rt.daySummary()
                let visible = await MainActor.run { self?.dashWindow?.isVisible == true }
                return ControlResponse(ok: true, data: ["visible": String(visible), "open": String(day.openCount), "overdue": String(day.overdue.count), "today": String(day.today.count),
                                                         "done_today": String(day.doneToday.count), "spoken": day.spokenLine])
            case "utter":
                guard let r = await self?.typed(req.args["text"] ?? "") else { return .fail("closing") }
                return ControlResponse(ok: true, data: ["lines": r.lines.joined(separator: " | "), "kinds": r.isDoorCommand ? "dashboard" : r.kinds.map(\.rawValue).joined(separator: ","),
                                                        "source": r.isDoorCommand ? "local" : r.source.rawValue])
            case "state":
                let tasks = await rt.taskSnapshot()
                let json = (try? JSONSerialization.data(withJSONObject: tasks, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
                return ControlResponse(ok: true, data: ["tasks": json, "open": String(tasks.filter { $0["status"] == "open" }.count)])
            // Times of the last turns: stage names and seconds, no text.
            case "voice.trace": return ControlResponse(ok: true, data: await MainActor.run { self?.desk.traces.report ?? [:] })
            case "voice.state": return ControlResponse(ok: true, data: await MainActor.run { self?.voice.stateReport(withLog: testMode) ?? [:] })
            case "probe": return ControlResponse(ok: true, data: await Probes.run(hotKeyStatus: hk, testMode: testMode, offline: offline))
            case "quit": DispatchQueue.main.async { NSApp.terminate(nil) }; return ControlResponse(ok: true)
            default: break
            }
            // Everything below only exists in test mode, with its own data directory and a fake clock.
            guard testMode, let fc = rt.fakeClock else { return .fail("command \(req.cmd) is only available with --test-mode") }
            switch req.cmd {
            case "clock.set":
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = rt.options.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
                guard let d = f.date(from: req.args["time"] ?? "") else { return .fail("bad time") }
                fc.set(d); await MainActor.run { self?.voice.clockChanged() }; return ControlResponse(ok: true)
            case "clock.advance": fc.advance(seconds: Double(req.args["seconds"] ?? "0") ?? 0); await MainActor.run { self?.voice.clockChanged() }; return ControlResponse(ok: true)
            case "tick":
                let n = await rt.tick()
                return ControlResponse(ok: true, data: ["nags": String(n.count), "levels": n.map { String($0.level) }.joined(separator: ","), "lines": n.map(\.line).joined(separator: " | ")])
            case "spoken":
                let l = await MainActor.run { self?.voice.speech.recent ?? [] }
                return ControlResponse(ok: true, data: ["lines": l.joined(separator: " | "), "count": String(l.count)])
            case "banners":
                let d = rt.recordingSink?.delivered ?? []
                return ControlResponse(ok: true, data: ["count": String(d.count), "titles": d.map(\.title).joined(separator: " | "), "levels": d.map { String($0.level) }.joined(separator: ",")])
            case "voice.handsfree": await MainActor.run { self?.voice.set(req.args["on"] == "1") }; return ControlResponse(ok: true)
            case "voice.permission": await MainActor.run { self?.voice.testPermission(req.args["on"] == "1") }; return ControlResponse(ok: true)
            case "voice.hotkey": await MainActor.run { req.args["down"] == "1" ? self?.pressToTalk() : self?.releaseToTalk() }; return ControlResponse(ok: true)
            case "voice.conditions":
                var c = SystemConditions()
                c.headphones = req.args["headphones"] == "1"; c.onBattery = req.args["battery"] == "1"
                c.screenLocked = req.args["locked"] == "1"; c.otherAppUsesMicrophone = req.args["call"] == "1"
                await MainActor.run { [c] in self?.voice.testConditions(c) }
                return ControlResponse(ok: true)
            case "voice.feed-file":
                guard let p = req.args["path"] else { return .fail("path required") }
                do { return ControlResponse(ok: true, data: try await MainActor.run { try self?.voice.feed(p) ?? [:] }) } catch { return .fail("\(error)") }
            case "voice.spoken":
                let (l, n) = await MainActor.run { (self?.voice.speech.recent ?? [], self?.voice.speech.total ?? 0) }
                return ControlResponse(ok: true, data: ["lines": l.joined(separator: " | "), "count": String(l.count), "total": String(n)])
            case "commands": return ControlResponse(ok: true, data: await self?.commandHost.report() ?? [:])
            case "panel": return ControlResponse(ok: true, data: await MainActor.run { self?.panelReport() ?? [:] })
            // The same code as the buttons. There is deliberately none for the consent sheet's Save.
            case "panel.card": await MainActor.run { req.args["close"] == "1" ? self?.closeCard() : self?.answerCard(req.args["yes"] == "1") }; return ControlResponse(ok: true)
            case "panel.decide": await MainActor.run { if let id = self?.hud.approvals.first?.id { self?.decide(id, req.args["approve"] == "1") } }; return ControlResponse(ok: true)
            case "panel.picture":
                guard let p = req.args["path"] else { return .fail("path required") }
                let ok = await MainActor.run { () -> Bool in
                    if req.args["what"] == "setup" { self?.showSetup() }
                    let what = req.args["what"]
                    return self?.picture(of: what == "setup" ? self?.setupWindow : what == "dashboard" ? self?.dashWindow : self?.panel, to: p) ?? false
                }
                return ok ? ControlResponse(ok: true) : .fail("no picture")
            case "transcribe-file":
                guard let p = req.args["path"] else { return .fail("path required") }
                do {
                    let text = try await AppleTranscriber().transcribe(.file(URL(fileURLWithPath: p)))
                    return ControlResponse(ok: true, data: ["transcript": text])
                } catch { return .fail("\(error)") }
            default: return .fail("unknown command \(req.cmd)")
            }
        }
        // scripts/data_lib.sh looks for this text: an app that has it is not installed.
        do { try srv.start(); server = srv; NSLog("JARVIS_TEST_DOORS_COMPILED_IN: control socket open") } catch { NSLog("control socket failed: \(error)") }
    }
    #endif

    func applicationWillTerminate(_ n: Notification) { if let runtime { TurnWiring.endSearches(on: runtime) }; voice?.shutDown(); server?.stop(); hotKey.unregister(); runtime?.stopTimer() }
}
