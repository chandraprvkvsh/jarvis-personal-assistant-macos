import Foundation
import KitVoice
import Speech
import Testing
@testable import JarvisVoice

/// "Stop" over the voice, on the whole way from the recogniser to the voice engine.
@Suite struct SpokenStopTests {
    /// "Jarvis, delete ..." was said and Jarvis is telling what it did.
    private func telling(_ line: String = "Deleted 10 tasks: call the plumber and nine more", question: Bool = false) -> Rig {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2)
        r.hear("Jarvis, delete the previous tasks", at: 2); r.wait(1.5)
        #expect(r.submitted.value.count == 1)
        r.speech.enqueue(line); r.speech.enqueue("And one more line."); r.voice.turnFinished(question: question, goesOn: !question); r.voice.settle()
        r.engine.begin(); r.voice.settle(); r.wait(1); #expect(r.state == .speaking); return r
    }
    private func text(_ r: Rig, _ s: String) -> HeardResult { .volatile(s, start: r.clock.value - 1, end: r.clock.value, receivedAt: r.clock.value) }

    @Test(arguments: ["stop", "stop talking", "Jarvis stop", "be quiet", "enough"], [true, false])
    func endsTheVoiceAndTheLinesBehindIt(_ said: String, _ second: Bool) {
        let r = telling(), t = text(r, "call the plumber \(said)")
        r.voice.recognizer(second ? .overheard(t) : .heard(t)); r.voice.settle()
        #expect(r.engine.stops.value == 1); #expect(!r.speech.isBusy); #expect(r.engine.spoken.value.count == 1)
        #expect(r.submitted.value.count == 1, "a stop is no request")
    }
    @Test func theNextRequestNeedsNoName() {
        let r = telling(); r.voice.recognizer(.overheard(text(r, "the plumber stop"))); r.voice.settle(); r.wait(1)
        #expect(r.state == .followUp)
        r.hear("remind me to call Asha at six", at: r.clock.value); r.wait(1.5)
        #expect(r.submitted.value.last == "followUp: remind me to call Asha at six")
    }
    /// The question was cut off: nothing said in the room afterwards approves it.
    @Test func aStoppedQuestionIsNotAnsweredByTheRoom() {
        let r = telling("Shall I delete all 10 of them?", question: true); r.voice.recognizer(.overheard(text(r, "shall I delete stop"))); r.voice.settle(); r.wait(1)
        #expect(r.engine.stops.value == 1); #expect(r.state == .armed)
        r.hear("yes", at: r.clock.value); r.wait(1.5); r.hear("yes delete it", at: r.clock.value); r.wait(1.5)
        #expect(r.submitted.value.count == 1)
    }
    @Test func otherWordsOverTheVoiceDoNothing() {
        let r = telling(); for s in ["yes", "delete everything", "Jarvis delete everything", "confirm"] { r.voice.recognizer(.overheard(text(r, s))); r.voice.recognizer(.heard(text(r, s))) }
        r.voice.settle(); #expect(r.engine.stops.value == 0); #expect(r.submitted.value.count == 1)
    }
    /// The talk key ends the voice in the same step, with hands-free or without.
    @Test(arguments: [true, false]) func theTalkKeyStopsAtOnce(_ handsFree: Bool) {
        let r = Rig(); r.voice.setHandsFree(handsFree); r.wait(1); r.speech.enqueue("A long line."); r.engine.begin(); r.voice.settle()
        #expect(r.recognizer.calls.value.contains("open") == handsFree, "without hands-free the microphone is closed, so nobody hears a stop")
        r.voice.hotkeyDown(); r.voice.settle(); #expect(r.engine.stops.value == 1)
    }

    // MARK: echo cancelling

    private func begins(_ c: EchoCancelling, _ t: TimeInterval) -> Bool { var c = c; return c.begin(at: t) }

    @Test func cancellingIsOffUntilTheOwnerWantsIt() throws {
        #expect(!VoiceSettings().echoCancel); #expect(!begins(EchoCancelling(), 0))
        var s = VoiceSettings(); s.echoCancel = true
        #expect(try JSONDecoder().decode(VoiceSettings.self, from: JSONEncoder().encode(s)).echoCancel)
        #expect(try !JSONDecoder().decode(VoiceSettings.self, from: Data("{}".utf8)).echoCancel)
    }
    /// Hands-free must not break because the cancelling does.
    @Test func cancellingThatDoesNotWorkIsGivenUp() {
        var refused = EchoCancelling(); refused.wanted = true; _ = refused.begin(at: 0); refused.refused(); #expect(!begins(refused, 1))
        var silent = EchoCancelling(); silent.wanted = true; _ = silent.begin(at: 0); silent.ended(at: 5); #expect(!begins(silent, 6))
        var loop = EchoCancelling(); loop.wanted = true
        for t in [0.0, 1] { #expect(begins(loop, t)); _ = loop.begin(at: t); loop.buffer(); loop.deviceChanged(at: t + 0.5); loop.ended(at: t + 0.6) }
        #expect(!begins(loop, 3)); loop.wanted = false; loop.wanted = true; #expect(begins(loop, 4), "switched off and on: tried again")
        var fine = EchoCancelling(); fine.wanted = true
        for t in [0.0, 100, 200] { _ = fine.begin(at: t); fine.buffer(); fine.deviceChanged(at: t + 50); fine.ended(at: t + 51) }
        #expect(begins(fine, 300))
    }
    /// The recogniser is told when Jarvis can be heard, from the first line to the end of the last one.
    @Test func theMicrophoneKnowsWhenJarvisSpeaks() {
        final class Ear: Recognizing, @unchecked Sendable { let told = Box<[Bool]>([]); func open() {}; func close() {}; func restart() {}; func check() {}; func expectEcho(_ on: Bool) { told.update { $0.append(on) } } }
        let r = Rig(), e = Ear(); r.voice.attach(e); r.speech.enqueue("One."); r.voice.settle(); #expect(e.told.value == [true])
        r.engine.begin(); r.engine.end(); r.voice.settle(); #expect(e.told.value == [true, false])
    }
}

/// `EchoGate`, on made-up levels.
@Suite struct EchoGateTests {
    private func tone(_ level: Double, _ seconds: Double) -> [Int16] { (0..<Int(seconds * 16_000)).map { Int16(level * 32_768 * 1.414 * sin(Double($0) * 0.4)) } }
    private func run(_ g: inout EchoGate, _ s: [Int16]) -> [Int16] { stride(from: 0, to: s.count, by: 1_600).flatMap { i in Array(s[i..<min(s.count, i + 1_600)]).withUnsafeBufferPointer { g.pass($0) } } }

    @Test func theVoiceAloneIsSilenceAndALouderWordPasses() {
        var g = EchoGate(); g.begin()
        #expect(run(&g, tone(0.02, 2)).allSatisfy { $0 == 0 }); #expect(g.passed == 0)
        let out = run(&g, tone(0.1, 0.4) + tone(0.02, 1))
        #expect(abs(Double(out.filter { $0 != 0 }.count) / 16_000 - 0.8) < 0.1, "the word with 0.2 s on both sides")
    }
    @Test func aWordAsLoudAsTheVoiceDoesNotPass() { var g = EchoGate(); g.begin(); _ = run(&g, tone(0.05, 2)); _ = run(&g, tone(0.06, 0.5)); #expect(g.passed == 0) }
    @Test func theLevelIsKnownFromTheLineBefore() {
        var g = EchoGate(); g.begin(); _ = run(&g, tone(0.02, 2)); g.begin()
        #expect(run(&g, tone(0.1, 0.4)).contains { $0 != 0 })
    }
}

/// The real on-device recogniser on generated speech, no microphone and no sound: the user says "stop" over Jarvis' voice.
@Suite(.serialized) struct StopEarTests {
    private func clip(_ d: URL, _ voice: String, _ text: String, level: Float) throws -> [Float] {
        let u = d.appendingPathComponent("\(UUID().uuidString).aiff"), p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say"); p.arguments = ["-v", voice, "-o", u.path, text]
        try p.run(); p.waitUntilExit()
        let s = try FileInput.load(u), loud = s.filter { abs($0) > 0.005 }, rms = (loud.reduce(0) { $0 + $1 * $1 } / Float(max(1, loud.count))).squareRoot()
        return s.map { $0 * level / rms }
    }
    private static let line = "That is ten reminders, sir. Call the plumber about the kitchen, buy oat milk and bread, send the invoice to the accountant, book the flight to Delhi, renew the car insurance, water the plants on the balcony, and pay the electricity bill before Friday evening."

    /// Seconds from the beginning of the word to the end of the voice, nil when it was not heard. `echo`: how much louder the user is than what is left of Jarvis' voice, in dB.
    @available(macOS 26, *) private func stopped(_ said: String?, by who: String = "Karen", echo db: Double, _ d: URL) async throws -> (after: TimeInterval?, submitted: [String]) {
        let clock = CaptureClock(), input = FileInput(clock: clock), engine = FakeEngine(), speech = SpeechOut(engine: engine), submitted = Box<[String]>([])
        let voice = VoiceController(speech: speech, host: VoiceHost(submit: { t in submitted.update { $0.append(t.text) } }, cue: { _ in }, announce: { _ in }, state: { _ in }, unavailable: { _ in }), now: { clock.now })
        let r = StreamRecognizer(source: input, clock: clock) { [weak voice] in voice?.recognizer($0) }
        voice.attach(r); voice.setHandsFree(true); defer { voice.setHandsFree(false); voice.settle() }
        let own = try clip(d, "Samantha", Self.line, level: 0.12 * Float(pow(10, -db / 20))), word = try said.map { try clip(d, who, $0, level: 0.12) }
        try await Task.sleep(for: .seconds(1.2))
        speech.enqueue(Self.line); engine.begin(); input.play(own)
        try await Task.sleep(for: .seconds(4))
        let at = clock.now; if let word { input.play(word) }
        for _ in 0..<(word == nil ? 100 : 40) where engine.stops.value == 0 { try await Task.sleep(for: .milliseconds(100)) }
        return (engine.stops.value > 0 ? clock.now - at : nil, submitted.value)
    }

    @Test(.enabled { await RecognizerTests.ready() }) func stopIsHeardOverWhatIsLeftOfTheVoice() async throws {
        guard #available(macOS 26, *), await DictationTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == "en-US" }) else { return }
        let d = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: d) }
        for said in ["Stop.", "Stop talking."] {
            let r = try await stopped(said, echo: 20, d)
            #expect(try #require(r.after, "\(said) was not heard") < 3); #expect(r.submitted.isEmpty)
        }
    }
    /// Ten more seconds of its own sentence, at any level, end nothing and ask for nothing.
    @Test(.enabled { await RecognizerTests.ready() }) func itsOwnVoiceStopsNothing() async throws {
        guard #available(macOS 26, *) else { return }
        let d = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: d) }
        for db in [0.0, 20] { let r = try await stopped(nil, echo: db, d); #expect(r.after == nil); #expect(r.submitted.isEmpty) }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STOP_TABLE"] != nil)) func table() async throws {
        guard #available(macOS 26, *) else { return }
        let d = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: d) }
        for db in [0.0, 6, 12, 20, 30] { for said in ["Stop.", "Stop talking.", "Jarvis, stop.", "Be quiet.", "Enough."] { for who in ["Rishi", "Daniel", "Karen"] {
            let r = try await stopped(said, by: who, echo: db, d)
            print("TABLE|\(Int(db))|\(said)|\(who)|\(r.after.map { String(format: "%.1f", $0) } ?? "-")|\(r.submitted.count)")
        } } }
    }
}
