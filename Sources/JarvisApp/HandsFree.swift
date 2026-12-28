import AppKit
import AVFoundation
import JarvisCommands
import JarvisCore
import JarvisScheduler
import JarvisTurn
import JarvisVoice
import KitVoice

/// The hands-free side of the app: settings, permission, the voice controller, earcons. Main thread only.
/// In test mode a pretend microphone and a silent voice take the place of the real ones; everything between them is the same.
final class HandsFree {
    let speech: SpeechOut
    private(set) var settings: VoiceSettings
    private(set) var state: SessionState = .off
    private let dataDir: String
    private let testInput: FileInput?
    private let systemVoice: SystemVoice?
    private let testVoice: LoopbackVoice?
    private let player: PlayerVoice?
    private let neural: NeuralVoice?
    private let helper: KokoroHelper?
    /// The outputs of the voices that play by themselves.
    private var outputs: [EngineOutput] = []
    private var notices = VoiceNotices()
    private var controller: VoiceController!
    private var monitor: SystemMonitor?
    private let clock = CaptureClock()
    private let wall: @Sendable () -> (date: Date, zone: TimeZone)
    private var testState = SystemConditions()
    private var setLocale: ((Locale) -> Void)?, setExpected: (([String]) -> Void)?, setEcho: ((Bool) -> Void)?
    /// Told to the recogniser: commands and titles of open tasks.
    private(set) var expected = ExpectedWords.list(titles: [])
    func expect(titles: [String]) { expected = ExpectedWords.list(titles: titles); setExpected?(expected) }
    /// Runs, or waits for the microphone permission. The wish itself is `settings.handsFree`.
    private var wish = ListeningWish()
    /// Looks for the permission while it is missing.
    private var permissionTimer: Timer?
    /// The permission of a test run, which has no microphone.
    private var testMicrophone = true
    /// The language to switch to when its model has arrived.
    private var waitingLanguage: String?
    /// How fast it speaks, until the app quits.
    var pace = SpeechPace.normal { didSet { let r: Float = pace == .slow ? 0.4 : pace == .fast ? 0.55 : SystemVoice.normalRate; systemVoice?.use(rate: r); player?.use(rate: r); neural?.use(rate: r); testVoice?.use(rate: r) } }
    var headphones: Bool { testInput == nil ? SystemMonitor.read().headphones : testState.headphones }

    /// The clock that stamps every spoken word.
    var now: @Sendable () -> TimeInterval { { [clock] in clock.now } }
    /// Asked again for every spoken approval. nil = unknown.
    func approvalState() -> (screenLocked: Bool?, inCall: Bool?) {
        testInput == nil ? SystemMonitor.approvalState() : (testState.screenLocked, testState.otherAppUsesMicrophone)
    }

    /// Set by the app.
    var submit: ((SpokenTurn) -> Void)?
    var hush: ((TimeInterval) -> Void)?
    var lost: ((LostRequest, String) -> Void)?
    /// A small line under the reply, which stays as it is.
    var note: ((_ line: String, _ comesUp: Bool) -> Void)?
    var show: ((String) -> Void)?
    /// Listening ended or changed without being asked: the line must be seen, also when the panel is closed.
    var alert: ((String) -> Void)?
    var changed: ((SessionState) -> Void)?
    var mayMakeSound: (() async -> Bool)?
    var speaksReplies: (() -> Bool)?

    /// `wall`: the time and zone "until five" is counted in.
    init(dataDir: String, testMode: Bool, microphone: Bool = true, wall: @escaping @Sendable () -> (date: Date, zone: TimeZone) = { (Date(), .current) }) {
        testMicrophone = microphone; self.wall = wall
        self.dataDir = dataDir
        settings = VoiceSettings.load(dataDir: dataDir)
        let voice = Self.systemPick(settings.voice)
        if testMode {
            let input = FileInput(clock: clock)
            let v = LoopbackVoice(input: input, voice: voice)
            testInput = input; systemVoice = nil; testVoice = v; player = nil; neural = nil; helper = nil
            speech = SpeechOut(engine: v)
        } else {
            let v = SystemVoice(voice: voice)
            testInput = nil; systemVoice = v; testVoice = nil
            let out = EngineOutput(), out2 = EngineOutput()
            outputs = [out, out2]
            player = settings.player ? PlayerVoice(voice: voice, output: out, fallback: v) : nil
            let plain: VoiceEngine = player ?? v
            helper = KokoroHelper.Place.find().map { KokoroHelper(place: $0) }
            let speaker = Self.neuralPick(settings.voice)
            neural = helper.map { NeuralVoice(speaker: speaker, renderer: $0, output: out2, fallback: plain) }
            speech = SpeechOut(engine: neural ?? plain)
            if let player { player.warmUp() } else { v.warmUp() }
        }
        let main: @Sendable (@escaping () -> Void) -> Void = { f in nonisolated(unsafe) let f = f; DispatchQueue.main.async { f() } }
        controller = VoiceController(speech: speech, host: VoiceHost(isUrgent: { TurnDesk.isUrgent($0) },
            submit: { [weak self] turn in main { self?.submit?(turn) } },
            cue: { [weak self] c in main { self?.play(c) } },
            announce: { [weak self] line in main { self?.announce(line) } },
            state: { [weak self] s in main { self?.moved(to: s) } },
            unavailable: { [weak self] e in main { self?.unavailable(e) } },
            say: { [weak self] line in main { self?.show?(line); if self?.speaksReplies?() ?? false { self?.speech.enqueue(line) } } },     // an answer, also at night
            pausedUntil: { [weak self] end in main { self?.keepPause(end) } },
            hush: { [weak self] t in main { self?.hush?(t) } }, lost: { [weak self] why, words in main { self?.lost?(why, words) } },
            note: { [weak self] n in main { self?.note?(n.line, false) } },
            spokenStop: { [weak self] on in main { if let self { self.tell(self.notices.spokenStop(on)) } } }), wall: wall, now: { [clock] in clock.now })
        if #available(macOS 26, *) {
            let mic = testInput == nil ? MicrophoneInput(clock: clock, cancelsEcho: settings.echoCancel) : nil
            let r = StreamRecognizer(source: testInput ?? mic!, clock: clock, locale: Locale(identifier: settings.locale), secondEar: settings.secondEar) {
                [weak controller] in controller?.recognizer($0)
            }
            controller.attach(r)
            setLocale = { r.use(locale: $0) }; setExpected = { r.expect($0) }; setEcho = { [weak controller] on in mic?.use(echoCancelling: on); controller?.renewMicrophone() }
        }
        controller.needsHeyFirst(settings.heyFirst)
        if !testMode {
            // Before the pieces are given up, so that the line does not count as heard: a question in it can then not be answered by voice.
            for o in outputs { o.onLost = { [weak self] in self?.speech.stopNow(); self?.tell(VoiceNotices.outputLost) } }
            neural?.onSpeaker = { [weak self] usual, midway in if let self { self.tell(self.notices.spoke(usual: usual, midway: midway)) } }
            monitor = SystemMonitor { [weak self] c in main { if let self { self.controller.conditions(c, wakeOnBattery: self.settings.wakeOnBattery) } } }
            NotificationCenter.default.addObserver(forName: AVSpeechSynthesizer.availableVoicesDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                VoiceChoice.refresh {
                    MainActor.assumeIsolated {
                        guard let self, NeuralSpeaker(id: self.settings.voice) != nil || self.settings.voice == nil, let id = Self.systemPick(nil) else { return }
                        self.systemVoice?.use(voice: id); self.player?.use(voice: id)
                    }
                }
            }
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.outputs.forEach { $0.check() }; self?.controller.systemDidWake() }
            for n in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
                NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.clockChanged() }
            }
        }
    }

    private func moved(to s: SessionState) {
        state = s
        changed?(s)
        var why: String?; if case .paused(let w) = s { why = w }
        let (told, over) = notices.paused(why)
        if over { note?("", false) }
        tell(told)
    }
    /// A line under the reply, which stays; said as well when that is allowed.
    private func tell(_ t: VoiceNotices.Told?) {
        guard let t else { return }
        note?(t.line, t.comesUp)
        if t.aloud { Task { if await mayMakeSound?() ?? false { speech.enqueue(t.line) } } }
    }

    static var supported: Bool { if #available(macOS 26, *) { return true } else { return false } }

    func resume() {
        guard settings.handsFree, Self.supported else { return }
        wish.carryOn()
        follow()
    }

    private func microphoneAllowed() -> Bool { testInput != nil ? testMicrophone : AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    /// Brings listening in line with the wish and the permission.
    private func follow() {
        switch wish.check(wanted: settings.handsFree, allowed: microphoneAllowed()) {
        case .nothing: break
        case .stop: controller.setHandsFree(false); monitor?.stop()
        case .start:
            let paused = settings.pausedUntil.map { $0 > wall().date } ?? false
            if !paused { settings.pausedUntil = nil; save() }
            monitor?.start(); controller.setHandsFree(true, pausedUntil: settings.pausedUntil)
            if wish.greet(paused: paused) { tell("Hands-free is on.") }
        case .tellBlocked:
            controller.setHandsFree(false); monitor?.stop()
            tell(seen: true, "Hands-free is paused, because macOS does not let me use the microphone. Use the menu bar item: Set up permissions. I go on by myself when it is allowed.")
        }
        if wish.state == .blocked, permissionTimer == nil {
            let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.follow() }
            t.tolerance = 1; RunLoop.main.add(t, forMode: .common); permissionTimer = t
        } else if wish.state != .blocked { permissionTimer?.invalidate(); permissionTimer = nil }
        changed?(state)
    }
    /// Unasked: shown, and said unless it is a quiet time. In quiet hours a short sound at most.
    private func tell(seen: Bool = false, _ line: String) {
        (seen ? alert : show)?(line)
        Task {
            if await mayMakeSound?() ?? false { speech.enqueue(line) } else if testInput == nil, speaksReplies?() ?? false { _ = await MainActor.run { NSSound(named: "Tink")?.play() } }
        }
    }

    /// Hands-free is wanted and only the permission is missing.
    var waitsForPermission: Bool { wish.state == .blocked }
    /// For the menu and the panel.
    var words: String {
        if waitsForPermission { return "Paused: microphone permission is missing" }
        if case .paused = state, let end = settings.pausedUntil { return "Not listening until \(end.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: wall().zone)))" }
        if state == .followUp, noisy { return "Waiting for your answer, with my name first" }
        return state.words
    }
    /// Many false wakes lately: answers need the name in front.
    var noisy: Bool { controller.snapshot.noisy }

    func clockChanged() { controller.clockChanged() }
    private func keepPause(_ end: Date?) {
        // While the permission is missing nothing listens, but the pause goes on.
        guard settings.pausedUntil != end, !(end == nil && waitsForPermission) else { return }
        settings.pausedUntil = end; save(); changed?(state)
    }

    /// A timed "stop listening" is running, and the menu can end it.
    var canResume: Bool { wish.canResume(pausedUntil: settings.pausedUntil, now: wall().date) }
    /// The user's click on "Resume listening now".
    func resumeNow() {
        guard canResume else { return }
        settings.pausedUntil = nil; save()
        controller.setHandsFree(true)
        changed?(state)
    }

    /// The user's click (or the test script).
    func set(_ on: Bool) {
        guard on else {
            settings.handsFree = false; settings.stoppedByVoice = false; save()
            follow()
            return
        }
        guard Self.supported else { return unavailable(.unsupported) }
        if testInput == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { ok in DispatchQueue.main.async { [weak self] in self?.want(); if ok { self?.follow() } } }
            return
        }
        want()
    }
    /// "Pause Jarvis", typed or said with the talk key while hands-free is off. Off until the talk key or the menu. Returns the answer.
    func pause() -> String {
        // Switched off in the menu: then the key takes one request at a time, and that stays so.
        guard settings.handsFree else { return "I am not listening for my name. The talk key still works." }
        settings.handsFree = false; settings.stoppedByVoice = true; settings.pausedUntil = nil; save()
        follow()
        return FixedLine.handsFreeOff.rawValue
    }
    private func want() { settings.handsFree = true; settings.stoppedByVoice = false; settings.pausedUntil = nil; save(); follow() }

    @discardableResult private func save() -> Bool {
        do { try settings.save(dataDir: dataDir); return true } catch { show?("I could not save the voice settings, so this choice lasts until I quit."); return false }
    }

    /// One changed setting, kept on disk first. False = nothing changed.
    private func change(_ f: (inout VoiceSettings) -> Void) -> Bool {
        let was = settings
        f(&settings)
        guard save() else { settings = was; return false }
        return true
    }

    /// "Speak replies", from the menu or by command. The app does the silencing; this keeps the choice.
    func keep(muted: Bool) { settings.muted = muted; save() }

    // MARK: by voice command

    /// The monitor reads the setting every two seconds, so it counts almost at once.
    func listenOnBattery(_ on: Bool) -> Bool {
        guard change({ $0.wakeOnBattery = on }) else { return false }
        if testInput != nil { testConditions(testState) }
        return true
    }
    func needHeyFirst(_ on: Bool) -> Bool {
        guard change({ $0.heyFirst = on }) else { return false }
        controller.needsHeyFirst(on)
        return true
    }
    /// "Hear stop over the loudspeaker", from the menu.
    func cancelEcho(_ on: Bool) { if change({ $0.echoCancel = on }) { setEcho?(on) } }
    func use(voice id: String) -> Bool {
        guard change({ $0.voice = id }) else { return false }
        applyVoice()
        return true
    }
    func use(language id: String) -> Bool {
        waitingLanguage = nil
        guard change({ $0.locale = id }) else { return false }
        setLocale?(Locale(identifier: id))
        return true
    }
    static func modelInstalled(_ language: String) async -> Bool {
        if #available(macOS 26, *) { return await StreamRecognizer.modelInstalled(Locale(identifier: language)) } else { return false }
    }

    // MARK: hotkey

    /// True when the press was taken by the hands-free session. False = the app uses plain push-to-talk, as before.
    func hotkeyDown() -> Bool {
        if settings.stoppedByVoice { set(true) }
        guard settings.handsFree, !waitsForPermission, state != .error else { return false }
        controller.hotkeyDown()
        return true
    }
    func hotkeyUp() { controller.hotkeyUp() }
    func releaseLost() -> String { controller.releaseLost() }
    func recordingTaken() { play(.accepted) }

    func turnFinished(question: Bool, goesOn: Bool = false) { controller.turnFinished(question: question, goesOn: goesOn) }
    func questionAnswered() { controller.questionAnswered() }
    func willOffer() { controller.willOffer() }

    // MARK: voice

    var voices: [VoiceCandidate] { VoiceChoice.ranked(known) }
    var voiceID: String? { VoiceChoice.pick(known, saved: settings.voice)?.id }
    private var known: [VoiceCandidate] { (neural == nil ? [] : NeuralSpeaker.allCases.map(\.candidate)) + VoiceChoice.installed() }
    /// The system voice: the chosen one, or the best when a neural one is chosen. It speaks when the neural one cannot.
    private static func systemPick(_ saved: String?) -> String? { VoiceChoice.pick(VoiceChoice.installed(), saved: saved)?.id }
    private static func neuralPick(_ saved: String?) -> NeuralSpeaker? { NeuralSpeaker(id: VoiceChoice.pick(NeuralSpeaker.allCases.map(\.candidate) + VoiceChoice.installed(), saved: saved)?.id) }
    private func applyVoice() {
        let id = Self.systemPick(settings.voice)
        systemVoice?.use(voice: id); player?.use(voice: id); testVoice?.use(voice: id); neural?.use(Self.neuralPick(settings.voice))
    }
    /// At quit.
    func shutDown() { helper?.shutDown() }
    func choose(voice id: String) {
        settings.voice = id; save()
        applyVoice()
        speech.enqueue("This is how I will sound from now on.")
    }

    func downloadModel(language: String? = nil, thenUse: Bool = false) {
        guard #available(macOS 26, *) else { return }
        let id = language ?? settings.locale
        waitingLanguage = thenUse ? id : nil
        show?("Downloading the speech model from Apple.")
        Task {
            var line = "The speech model is ready. You can turn hands-free on."
            do { try await StreamRecognizer.downloadModel(Locale(identifier: id)) } catch { line = "The speech model could not be downloaded: \(error.localizedDescription)"; await MainActor.run { self.waitingLanguage = nil } }
            await MainActor.run { [line] in
                if self.waitingLanguage == id { _ = self.use(language: id) }
                self.show?(line)
            }
        }
    }

    private func play(_ c: Cue) {
        guard testInput == nil else { return }
        Task {
            guard await mayMakeSound?() ?? false else { return }
            let name: String
            switch c { case .listening: name = "Tink"; case .accepted: name = "Pop"; case .dismissed: name = "Bottle" }
            _ = await MainActor.run { NSSound(named: name)?.play() }
        }
    }

    private func announce(_ line: FixedLine) {
        if line == .handsFreeOff {
            settings.handsFree = false; settings.stoppedByVoice = true; save()
            follow()
        }
        (line == .handsFreeOff ? show : alert)?(line.rawValue)
        switch line {
        case .handsFreeOff: if speaksReplies?() ?? false { speech.enqueue(line.rawValue) }      // an answer to the user, also at night
        case .noisyRoom: break                                                                  // more talking does not help
        case .prefixRequired, .recogniserFailed: Task { if await mayMakeSound?() ?? false { speech.enqueue(line.rawValue) } }
        }
    }

    private func unavailable(_ e: VoiceError) {
        // The wish stays when the permission is gone. When macOS says it is there and it still fails, trying again would not help.
        if e == .noPermission, !microphoneAllowed() { return follow() }
        settings.handsFree = false; save()
        follow()
        // Unasked, and listening is over: it must not only stand in a window that is closed.
        switch e {
        case .noPermission: tell(seen: true, "Hands-free needs the microphone. Use the menu bar item: Set up permissions, then turn it on again.")
        case .modelMissing: tell(seen: true, "The speech model is not on this Mac. Use the menu bar item: Download speech model.")
        case .unsupported: tell(seen: true, "Hands-free needs macOS 26 or later. The hotkey still works.")
        case .failed(let why): tell(seen: true, "Hands-free is off: \(why).")
        }
    }

    // MARK: control channel

    func stateReport(withLog: Bool) -> [String: String] {
        let s = controller.snapshot
        func f(_ t: TimeInterval) -> String { String(format: "%.3f", t) }
        var out = ["state": s.state.key, "words": s.state.words, "hands_free": String(settings.handsFree), "microphone": s.microphone ? "open" : "closed",
                   "restarts": String(s.restarts), "now": f(s.now)]
        out["waits_for_permission"] = String(waitsForPermission); out["noisy"] = String(s.noisy); out["shown"] = words
        out["paused_until"] = s.pausedUntil.map { ISO8601DateFormatter().string(from: $0) } ?? ""
        if withLog { out["log"] = s.log.map { "\(f($0.at)) \($0.what)" }.joined(separator: "|") }
        return out
    }

    func feed(_ path: String) throws -> [String: String] {
        guard let testInput else { throw VoiceError.failed("test mode only") }
        let t = try testInput.feed(URL(fileURLWithPath: path))
        return ["start": String(format: "%.3f", t.start), "end": String(format: "%.3f", t.end)]
    }

    /// Takes the pretended permission away, as macOS does it, or gives it back.
    func testPermission(_ on: Bool) {
        testMicrophone = on
        if !on { controller.recognizer(.failed(.noPermission)) }
    }

    func testConditions(_ c: SystemConditions) { testState = c; testVoice?.use(headphones: c.headphones); controller.conditions(c, wakeOnBattery: settings.wakeOnBattery) }
}
