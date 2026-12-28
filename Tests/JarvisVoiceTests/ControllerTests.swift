import Foundation
import KitVoice
import Testing
import TestTemp
@testable import JarvisVoice

@Suite struct ControllerTests {
    @Test func theMicrophoneIsClosedUntilHandsFreeIsOn() {
        let r = Rig()
        r.voice.settle()
        #expect(r.recognizer.calls.value == [])
        r.voice.setHandsFree(true); r.voice.settle()
        #expect(r.recognizer.calls.value == ["open"])
        #expect(r.state == .armed)
        r.voice.setHandsFree(false); r.voice.settle()
        #expect(r.recognizer.calls.value == ["open", "close"])
        #expect(r.state == .off)
    }

    @Test func wakeSubmitsTheCommandAndTheTurnEnds() {
        let r = Rig()
        r.voice.setHandsFree(true); r.wait(2)
        r.hear("Jarvis, remind me to call the bank", at: 2)
        r.wait(1.5)
        #expect(r.submitted.value == ["wakeWord: remind me to call the bank"])
        #expect(r.state == .thinking)
        r.voice.turnFinished(question: false); r.voice.settle()
        #expect(r.state == .armed)
    }

    @Test func withHeyFirstTheNameAloneIsNotEnough() {
        let r = Rig()
        r.voice.setHandsFree(true); r.voice.needsHeyFirst(true); r.wait(2)
        r.hear("Jarvis, remind me to call the bank", at: 2); r.wait(1.5)
        #expect(r.submitted.value == []); #expect(r.state == .armed)
        r.wait(3); r.hear("Hey Jarvis, remind me to call the bank", at: r.clock.value); r.wait(1.5)
        #expect(r.submitted.value == ["wakeWord: remind me to call the bank"])
        r.voice.turnFinished(question: false); r.wait(3)
        r.hear("Jarvis, stop listening", at: r.clock.value); r.wait(1.5)
        #expect(r.lines.value == [.handsFreeOff], "stopping needs no hey")
    }
    @Test(arguments: [true, false]) func withHeyFirstTheSecondEarsHeyCounts(_ hey: Bool) {
        let r = Rig()
        r.voice.setHandsFree(true); r.voice.needsHeyFirst(true); r.wait(2)
        func ear(_ command: [String]) -> RecognizerEvent { .earHeard(WakeEarHit(at: 2.8, onsetAt: 2, audioEnd: 2.5, hasPrefix: hey, command: command)) }
        r.clock.value = 2.8; r.voice.recognizer(ear([])); r.voice.settle()
        r.voice.recognizer(ear(["call", "the", "bank"]))
        r.hear("Jeremy, fall the bank", at: 2); r.wait(1.5)
        #expect(r.submitted.value == (hey ? ["wakeWord: call the bank"] : []))
    }
    /// The first recogniser wrote "Jeremy" for the name. Words from the second one have no certainty, so they can approve nothing.
    @Test func theSecondEarWakesItAndItsWordsApproveNothing() {
        let r = Rig()
        r.voice.setHandsFree(true); r.wait(2)
        func ear(_ command: [String]) -> RecognizerEvent { .earHeard(WakeEarHit(at: 2.8, onsetAt: 2, audioEnd: 2.5, hasPrefix: false, command: command)) }
        r.clock.value = 2.8; r.voice.recognizer(ear([])); r.voice.settle()
        #expect(r.state == .attending)
        r.voice.recognizer(ear(["call", "the", "bank"]))
        r.hear("Jeremy, fall the bank", at: 2); r.wait(1.5)
        #expect(r.submitted.value == ["wakeWord: call the bank"])
        #expect(r.turns.value.first?.confidence == nil)
        #expect(r.voice.snapshot.log.contains { $0.what == "woken by the second ear" })
    }

    @Test func aSpokenReplyKeepsTheTurnUntilItIsOver() {
        let r = Rig()
        r.voice.setHandsFree(true); r.wait(2)
        r.hear("Jarvis, what is next", at: 2); r.wait(1.5)
        r.speech.enqueue("Two things."); r.speech.enqueue("Which one first?")
        r.voice.turnFinished(question: false); r.voice.settle()
        #expect(r.state == .thinking)          // a line is waiting: the turn is not over
        r.engine.begin(); r.voice.settle()
        #expect(r.state == .speaking)
        r.engine.end(); r.engine.begin(); r.voice.settle()
        #expect(r.state == .speaking)          // no gap between two lines
        r.engine.end(); r.voice.settle()
        #expect(r.state == .followUp)          // the last line asked something
    }

    @Test func aLineThatNeverStartsDoesNotBlockTheTurn() {
        let r = Rig()
        r.voice.setHandsFree(true); r.wait(2)
        r.hear("Jarvis, what is next", at: 2); r.wait(1.5)
        r.speech.enqueue("Two things.")
        r.voice.turnFinished(question: false); r.engine.end(); r.voice.settle()
        #expect(r.state == .armed)
    }

    @Test func itsOwnVoiceDoesNotWakeIt() {
        let r = Rig()
        r.voice.setHandsFree(true); r.wait(2)
        r.speech.enqueue("Filed."); r.engine.begin(); r.voice.settle()
        r.wait(1)
        r.hear("Jarvis, delete everything", at: r.clock.value)
        r.engine.end(); r.wait(3)
        #expect(r.submitted.value == [])
        #expect(r.state == .armed)
    }

    @Test func stopListeningSwitchesHandsFreeOffAndSaysSo() {
        let r = Rig()
        r.voice.setHandsFree(true); r.wait(2)
        r.hear("Jarvis, stop listening", at: 2); r.wait(1.5)
        #expect(r.lines.value == [.handsFreeOff])
        #expect(r.voice.snapshot.handsFree == false)
        #expect(r.voice.snapshot.microphone == false)
        #expect(r.submitted.value == [])
    }

    @Test func aMissingPermissionSwitchesHandsFreeOffOnce() {
        let r = Rig()
        r.voice.setHandsFree(true)
        r.voice.recognizer(.failed(.noPermission)); r.voice.settle()
        #expect(r.unavailable.value == [.noPermission])
        #expect(r.state == .off)
        #expect(r.voice.snapshot.microphone == false)
    }

    @Test func repeatedFailuresRestartThenGiveUp() async throws {
        let r = Rig()
        r.voice.setHandsFree(true); r.voice.settle()
        for _ in 0..<4 { r.voice.recognizer(.failed(.failed("x"))); try await Task.sleep(for: .milliseconds(80)) }
        #expect(r.recognizer.calls.value == ["open", "restart", "restart", "restart", "close"])
        #expect(r.lines.value == [.recogniserFailed])
        #expect(r.state == .error)
    }

    @Test(arguments: ["the audio device changed", "no microphone"]) func deviceChangesDoNotEndListening(_ why: String) async throws {
        let r = Rig()
        r.voice.setHandsFree(true); r.voice.settle()
        for _ in 0..<5 { r.voice.recognizer(.failed(.failed(why))); try await Task.sleep(for: .milliseconds(80)) }
        #expect(r.state == .armed); #expect(r.lines.value == [])
        #expect(r.recognizer.calls.value == ["open"] + Array(repeating: "restart", count: 5))
    }

    @Test func conditionsPauseAndResume() {
        let r = Rig()
        r.voice.setHandsFree(true); r.voice.settle()
        var c = SystemConditions(); c.screenLocked = true
        r.voice.conditions(c, wakeOnBattery: false); r.voice.settle()
        #expect(r.state == .paused("the screen is locked"))
        #expect(r.recognizer.calls.value == ["open", "close"])
        c.screenLocked = false; c.onBattery = true
        r.voice.conditions(c, wakeOnBattery: false); r.voice.settle()
        #expect(r.state == .paused("on battery"))
        r.voice.conditions(c, wakeOnBattery: true); r.voice.settle()
        #expect(r.state == .armed)
    }

    @Test func theHotkeyOpensTheMicrophoneWhilePaused() {
        let r = Rig()
        r.voice.setHandsFree(true)
        var c = SystemConditions(); c.onBattery = true
        r.voice.conditions(c, wakeOnBattery: false); r.wait(1)
        r.voice.hotkeyDown(); r.voice.settle()
        #expect(r.voice.snapshot.microphone)
        r.wait(0.2)
        r.hear("what is next", at: r.clock.value)
        r.voice.hotkeyUp(); r.wait(2)
        #expect(r.submitted.value == ["hotkey: what is next"])
        #expect(r.voice.snapshot.microphone == false)
    }

    @Test func theLogNeverHoldsWhatWasHeard() {
        let r = Rig()
        r.voice.setHandsFree(true); r.wait(2)
        r.hear("canaryword is private", at: 2); r.wait(1)
        r.hear("Jarvis, canaryword again", at: r.clock.value + 1); r.wait(2)
        #expect(r.submitted.value.count == 1)
        #expect(!r.voice.snapshot.log.contains { $0.what.lowercased().contains("canaryword") })
    }
}

@Suite struct PartsTests {
    @Test func speechTakesTheNameOut() {
        let e = FakeEngine(), s = SpeechOut(engine: e)
        s.enqueue("Hey Jarvis, that is my line.")
        #expect(e.spoken.value.count == 1)
        #expect(!SpokenTextPolicy.containsWakeName(e.spoken.value[0]))
    }

    @Test func linesAreSpokenInOrderAsOneInterval() {
        let e = FakeEngine(), s = SpeechOut(engine: e)
        let events = Box<[SpeechOut.Event]>([])
        s.onEvent { v in events.update { $0.append(v) } }
        s.enqueue("One."); s.enqueue("Two."); s.enqueue("  ")
        #expect(e.spoken.value == ["One."])
        e.begin(); e.end(); e.begin()
        #expect(s.isBusy)
        e.end()
        #expect(events.value == [.planned("One."), .began("One."), .planned("Two."), .began("Two."), .ended])
        #expect(!s.isBusy)
    }

    @Test func stopDropsWhatIsWaiting() {
        let e = FakeEngine(), s = SpeechOut(engine: e)
        s.enqueue("One."); s.enqueue("Two."); e.begin()
        s.stopNow()
        #expect(e.spoken.value == ["One."])
        #expect(!s.isBusy)
        s.enqueue("Three.")
        #expect(e.spoken.value == ["One.", "Three."])
    }

    @Test func aSilentSynthesizerCannotBlockSpeechForever() async throws {
        let e = FakeEngine(), s = SpeechOut(engine: e, limit: { _ in 0.05 })
        s.enqueue("One.")
        await until { !s.isBusy }
        #expect(!s.isBusy)
    }

    @Test func theTestVoiceIsHeardByThePretendMicrophone() async throws {
        let input = FileInput(clock: CaptureClock()), loud = Box(0), events = Box<[SpeechOut.Event]>([])
        try input.start(handler: { b, _ in
            let peak = (0..<Int(b.frameLength)).map { abs(b.floatChannelData![0][$0]) }.max() ?? 0
            if peak > 0.02 { loud.update { $0 += 1 } }
        }, failed: { _ in })
        let s = SpeechOut(engine: LoopbackVoice(input: input, voice: nil))
        s.onEvent { e in events.update { $0.append(e) } }
        s.enqueue("One two three four five.")
        for _ in 0..<600 where s.isBusy { try await Task.sleep(for: .milliseconds(100)) }
        #expect(events.value == [.planned("One two three four five."), .began("One two three four five."), .ended])
        #expect(loud.value >= 8)
        input.stop()
    }

    @Test func watchdog() {
        var w = Watchdog(openedAt: 0)
        #expect(!w.stalled(at: 4))
        #expect(w.stalled(at: 6))                       // no audio at all
        w.audio(fed: 10, at: 10); w.progress(9)
        #expect(!w.stalled(at: 10))
        w.audio(fed: 30, at: 30)
        #expect(w.stalled(at: 30))                      // 21 s behind
        w.progress(29)
        #expect(!w.stalled(at: 30))                     // a loud room without words is not a stall
    }

    @Test func pauseReasonsHaveAnOrder() {
        var c = SystemConditions()
        #expect(c.pauseReason(wakeOnBattery: false) == nil)
        c.onBattery = true; c.otherAppUsesMicrophone = true; c.screenLocked = true
        #expect(c.pauseReason(wakeOnBattery: false) == "the screen is locked")
        c.screenLocked = false
        #expect(c.pauseReason(wakeOnBattery: true) == "another app is using the microphone")
        c.otherAppUsesMicrophone = false
        #expect(c.pauseReason(wakeOnBattery: false) == "on battery")
        #expect(c.pauseReason(wakeOnBattery: true) == nil)
    }

    @Test func voiceChoice() {
        func v(_ n: String, _ l: String, _ f: Bool, _ q: Int) -> VoiceCandidate { VoiceCandidate(id: "\(n).\(l)", name: n, language: l, female: f, quality: q) }
        let all = [v("Daniel", "en-GB", false, 3), v("Karen", "en-AU", true, 1), v("Samantha", "en-US", true, 1), v("Lekha", "hi-IN", true, 1), v("Zoe", "en-US", true, 3)]
        #expect(VoiceChoice.ranked(all).map(\.name) == ["Zoe", "Samantha", "Karen"])
        #expect(VoiceChoice.pick(all, saved: "Daniel.en-GB")?.name == "Zoe", "a man's voice that was saved once is not used")
        #expect(VoiceChoice.pick(all, saved: "gone")?.name == "Zoe")
        #expect(VoiceChoice.pick([], saved: nil) == nil)
    }

    @Test func theWantedVoicesWinAsSoonAsTheyAreInstalled() {
        func v(_ n: String, _ q: Int) -> VoiceCandidate { VoiceCandidate(id: "\(n)\(q)", name: n, language: "en-US", female: true, quality: q) }
        #expect(VoiceChoice.ranked([v("Samantha", 3), v("Zoe", 2), v("Ava", 2)]).map(\.id) == ["Ava2", "Zoe2", "Samantha3"])
        #expect(VoiceChoice.pick([v("Samantha", 1)], saved: nil)?.name == "Samantha"); #expect(VoiceChoice.pick([v("Samantha", 1), v("Ava", 3)], saved: nil)?.name == "Ava")
        #expect(VoiceChoice.pick([v("Samantha", 1), v("Ava", 3)], saved: "Samantha1")?.name == "Samantha")
    }
    @Test func theLanguageFollowsTheMacUntilOneIsChosen() throws {
        #expect(["en_IN", "en-IN", "en_GB@currency=INR", "de_DE", "en_FR", "hi_IN"].map(SpokenLanguage.fitting) == ["en-IN", "en-IN", "en-GB", "en-US", "en-US", "en-US"])
        let d = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: d) }
        let file = URL(fileURLWithPath: VoiceSettings.path(dataDir: d.path))
        try Data(#"{"locale":"en-US","handsFree":true}"#.utf8).write(to: file); #expect(VoiceSettings.load(dataDir: d.path).locale == SpokenLanguage.ofThisMac)      // written by an older version, never chosen
        try Data(#"{"locale":"en-AU"}"#.utf8).write(to: file); #expect(VoiceSettings.load(dataDir: d.path).locale == "en-AU")
        var s = VoiceSettings(); s.locale = "en-US"; try s.save(dataDir: d.path); #expect(VoiceSettings.load(dataDir: d.path).locale == "en-US")
    }
    @Test func theRecogniserExpectsCommandsAndTitles() {
        let w = ExpectedWords.list(titles: ["Call Meera", " ", String(repeating: "x", count: 200)] + (0..<200).map { "task \($0)" })
        #expect(w.contains("remind me to") && w.contains("Call Meera") && w.count <= 100 && w.allSatisfy { !$0.isEmpty && $0.count <= 60 })
    }

    @Test func settingsAreOwnerOnlyAndFailSafe() throws {
        let d = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: d) }
        #expect(VoiceSettings.load(dataDir: d.path) == VoiceSettings())
        var s = VoiceSettings(); s.handsFree = true; s.voice = "x"
        try s.save(dataDir: d.path); try s.save(dataDir: d.path)
        #expect(VoiceSettings.load(dataDir: d.path) == s)
        let path = VoiceSettings.path(dataDir: d.path)
        #expect(try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int == 0o600)
        #expect(try FileManager.default.contentsOfDirectory(atPath: d.path) == ["voice.json"])
        try Data("{broken".utf8).write(to: URL(fileURLWithPath: path))
        #expect(VoiceSettings.load(dataDir: d.path).handsFree == false)
        try Data("{\"handsFree\":true}".utf8).write(to: URL(fileURLWithPath: path))
        #expect(VoiceSettings.load(dataDir: d.path).handsFree)
        #expect(VoiceSettings.load(dataDir: d.path).secondEar)
    }

    @Test func thePretendMicrophoneRunsInRealTimeAndMixes() async throws {
        let clock = CaptureClock(), input = FileInput(clock: clock)
        #expect(input.play([1]) == nil)
        let heard = Box<[(TimeInterval, [Float])]>([])
        try input.start(handler: { b, t in heard.update { $0.append((t, Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))))) } }, failed: { _ in })
        let done = Box(false)
        let at = try #require(input.play([Float](repeating: 0.25, count: 9_600), done: { done.value = true }))
        input.play([Float](repeating: 0.5, count: 2_400))
        try await Task.sleep(for: .milliseconds(650))
        input.stop()
        let first = try #require(heard.value.first { $0.1[0] != 0 })
        #expect(abs(first.0 - at) < 0.001)
        #expect(first.1[0] == 0.75 && first.1[3_000] == 0.25)
        #expect(done.value)
        #expect((4...7).contains(heard.value.count))
        #expect(!input.isOpen)
    }
}

/// "Pause" means the microphone, and asks nothing.
@Suite struct PauseTests {
    @Test(arguments: ["Jarvis, pause", "Jarvis. Pause.", "Hey Jarvis, please pause", "Jarvis, paused", "Jarvis, pause listening", "Pause Jarvis.", "Please pause, Jarvis", "Stop listening, Jarvis"])
    func pauseStopsListening(_ said: String) {
        let r = Rig()
        r.voice.setHandsFree(true); r.wait(2); r.hear(said, at: 2); r.wait(1.5)
        #expect(r.lines.value == [.handsFreeOff], "\(said)"); #expect(r.submitted.value == [])
        #expect(r.voice.snapshot.handsFree == false && r.voice.snapshot.microphone == false && r.state == .off)
    }
    @Test(arguments: ["Jarvis, pause my reminders", "Jarvis, pause the music", "Jarvis, pause for an hour", "Jarvis, remind me to pause Jarvis"])
    func otherPausesGoOn(_ said: String) {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2); r.hear(said, at: 2); r.wait(1.5)
        #expect(r.lines.value == [] && r.submitted.value.count == 1, "\(said)"); #expect(r.voice.snapshot.handsFree)
    }
    @Test(arguments: ["pause", "we should pause Jarvis for now", "pause the film"]) func talkInTheRoomStopsNothing(_ said: String) {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2); r.hear(said, at: 2); r.wait(1.5)
        #expect(r.lines.value == [] && r.voice.snapshot.handsFree)
    }
    @Test func withTheTalkKeyAndWhileAnAnswerIsAwaited() {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2)
        r.voice.hotkeyDown(); r.wait(0.3); r.hear("pause", at: r.clock.value); r.voice.hotkeyUp(); r.wait(2)
        #expect(r.lines.value == [.handsFreeOff] && r.submitted.value == [] && r.state == .off)
        let q = Rig(); q.voice.setHandsFree(true); q.wait(2); q.hear("Jarvis, what is next", at: 2); q.wait(1.5)
        q.speech.enqueue("Which one?"); q.engine.begin(); q.voice.settle(); q.voice.turnFinished(question: true); q.engine.end(); q.wait(1)
        #expect(q.state == .followUp); q.hear("pause Jarvis", at: q.clock.value); q.wait(1.5)
        #expect(q.lines.value == [.handsFreeOff] && q.state == .off)
    }
    /// Off by voice, on again with the key: the key opens the microphone for one request at least.
    @Test func afterItTheKeyStillTakesARequest() {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2); r.hear("Jarvis, pause", at: 2); r.wait(1.5); #expect(r.state == .off)
        r.voice.hotkeyDown(); r.wait(0.3); r.hear("what is next", at: r.clock.value); r.voice.hotkeyUp(); r.wait(2)
        #expect(r.submitted.value == ["hotkey: what is next"])
    }
}
