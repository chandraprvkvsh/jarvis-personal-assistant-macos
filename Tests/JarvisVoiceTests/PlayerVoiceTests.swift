import AVFoundation
import Testing
import TestTemp
@testable import JarvisVoice

/// Plays when the test says so. Silent.
private final class HeldOutput: PlayerOutput, @unchecked Sendable {
    struct NoDevice: Error {}
    let waiting = Box<[@Sendable () -> Void]>([]), silences = Box(0), opens = Box(0)
    let broken: Bool
    init(broken: Bool = false) { self.broken = broken }
    func open(_ f: AVAudioFormat) throws { if broken { throw NoDevice() }; opens.update { $0 += 1 } }
    func play(_ b: AVAudioPCMBuffer, played: @escaping @Sendable () -> Void) { waiting.update { $0.append(played) } }
    func silence() { silences.update { $0 += 1 }; playAll() }
    func playAll() { let w = waiting.value; waiting.value = []; w.forEach { $0() } }
}
private func piece(_ n: Int = 2205) -> AVAudioPCMBuffer {
    let f = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 22_050, channels: 1, interleaved: false)!
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(n))!; b.frameLength = AVAudioFrameCount(n)
    for i in 0..<n { b.int16ChannelData![0][i] = Int16(8000 * sin(Double(i) / 10)) }
    return b
}
private func settle(_ s: Double = 0.1) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

@Suite(.serialized) struct PlayerVoiceTests {
    /// Hands out `n` pieces, `gap` seconds apart.
    private func renderer(_ n: Int, gap: Double = 0.02) -> PlayerVoice.Renderer {
        { _, _, _, give in nonisolated(unsafe) let give = give; for i in 0..<n { DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * gap) { give(piece()) } } }
    }

    /// Pieces arrive only when the test hands them over, so a busy Mac cannot change their order against the checks.
    private func byHand(_ give: Box<(@Sendable () -> Void)?>) -> PlayerVoice.Renderer {
        { _, _, _, g in nonisolated(unsafe) let g = g; give.value = { DispatchQueue.main.async { g(piece()) } } }
    }

    @Test func soundBeginsWithTheFirstPieceAndEndsWithTheLast() async {
        let out = HeldOutput(), log = Box<[String]>([]), give = Box<(@Sendable () -> Void)?>(nil), v = PlayerVoice(voice: nil, output: out, pause: 2, render: byHand(give))
        v.speak("One.", began: { log.update { $0.append("began") } }, ended: { log.update { $0.append("ended") } })
        await until { give.value != nil }; give.value?(); await until { !log.value.isEmpty }
        #expect(log.value == ["began"] && out.waiting.value.count == 1, "it does not wait for the whole line")
        for _ in 0..<4 { give.value?() }; await until { out.waiting.value.count == 5 }
        await settle(2.5); #expect(log.value == ["began"], "rendered, not played yet"); out.playAll()
        await until { log.value.count == 2 }; #expect(log.value == ["began", "ended"])
    }
    @Test func aPauseInTheRenderingIsNotTheEnd() async {
        let out = HeldOutput(), ended = Box(0), give = Box<(@Sendable () -> Void)?>(nil), v = PlayerVoice(voice: nil, output: out, pause: 3, render: byHand(give))
        v.speak("One.", began: {}, ended: { ended.update { $0 += 1 } })
        await until { give.value != nil }; give.value?(); await until { out.waiting.value.count == 1 }
        out.playAll(); await settle(0.2); #expect(ended.value == 0, "all played, but the pause is not over")
        give.value?(); await until { out.waiting.value.count == 1 }; out.playAll()
        await until { ended.value == 1 }; #expect(ended.value == 1)
    }
    @Test func stopIsImmediateAndLatePiecesAreDropped() async {
        var best = TimeInterval.infinity
        for _ in 0..<5 where best >= 0.3 {     // load only adds time: the quickest try is the cost of stopping
            let out = HeldOutput(), at = Box<Date?>(nil), ends = Box(0), v = PlayerVoice(voice: nil, output: out, pause: 0.1, render: renderer(20))
            v.speak("One.", began: {}, ended: { at.value = Date(); ends.update { $0 += 1 } }); await until { !out.waiting.value.isEmpty }
            let t = Date(); v.stop(); await until { at.value != nil }
            best = min(best, at.value?.timeIntervalSince(t) ?? .infinity)
            await settle(0.6)     // the late pieces
            #expect(ends.value == 1 && out.silences.value == 1 && out.waiting.value.isEmpty)
            v.stop(); await settle(); #expect(ends.value == 1)
        }
        #expect(best < 0.3, "stop took \(best) s")
    }
    @Test func withoutAnOutputTheSystemVoiceSpeaks() async {
        let e = FakeEngine(), ended = Box(0), v = PlayerVoice(voice: nil, output: HeldOutput(broken: true), fallback: e, pause: 0.05, render: renderer(3))
        v.speak("One.", began: {}, ended: { ended.update { $0 += 1 } }); await settle(0.3)
        #expect(e.spoken.value == ["One."] && ended.value == 0); e.end(); await settle(); #expect(ended.value == 1)
    }
    @Test func linesFollowEachOtherThroughTheQueue() async {
        let out = HeldOutput(), s = SpeechOut(engine: PlayerVoice(voice: nil, output: out, pause: 0.05, render: renderer(2)))
        let done = Box<[Bool]>([]); s.enqueue("One.") { d in done.update { $0.append(d) } }; s.enqueue("Two.") { d in done.update { $0.append(d) } }
        for _ in 0..<12 { await settle(0.05); out.playAll() }
        #expect(done.value == [true, true] && s.recent == ["One.", "Two."] && !s.isBusy)
    }
    @Test func aStopTellsTheReplyThatIsStillWritten() async {
        let told = Box(0), s = SpeechOut(engine: FakeEngine()); s.onStop { told.update { $0 += 1 } }; s.enqueue("One."); s.stopNow(); #expect(told.value == 1)
    }
    /// The rest of the line cannot be heard, but it must not hold up the reminders behind it.
    @Test @MainActor func aLineEndsWhenTheDeviceWentAway() throws {
        let out = EngineOutput(offline: true), played = Box(0)
        try out.open(piece().format); out.loseDevice()
        out.silence()
        out.play(piece()) { played.update { $0 += 1 } }; #expect(played.value == 0, "not heard yet: a new engine plays it")
        out.silence(); #expect(played.value == 1, "a line that is stopped must end")
        try out.open(piece().format); out.silence()     // a new engine works
    }
    /// Headphones unplugged in the middle of an answer: the rest was "played" at once, without a sound.
    @Test func afterAChangeOfTheOutputTheRestIsHeard() async throws {
        let out = EngineOutput(offline: true), played = Box<[Int]>([])
        try await MainActor.run {
            try out.open(piece().format); for i in 0..<3 { out.play(piece(22_050)) { played.update { $0.append(i) } } }
        }
        func pull(_ n: Int) async throws -> Int { var loud = 0; for _ in 0..<n { loud += try await MainActor.run { try out.pull(4096) }.filter { abs($0) > 0.01 }.count }; await settle(); return loud }
        _ = try await pull(7); #expect(played.value == [0], "the second one has begun")
        await MainActor.run { out.loseDevice() }; await settle(0.2); #expect(played.value == [0])
        let loud = try await pull(16); #expect(loud > 38_000, "both remaining seconds, from the beginning: \(loud)"); #expect(played.value == [0, 1, 2])
    }
    @Test func withoutAnyOutputTheLineEndsAndItIsSaid() async throws {
        let out = EngineOutput(offline: true, pause: 0.01), played = Box(0), lost = Box(0), order = Box<[String]>([])
        try await MainActor.run {
            out.onLost = { lost.update { $0 += 1 }; order.update { $0.append("lost") } }
            try out.open(piece().format); for _ in 0..<2 { out.play(piece()) { played.update { $0 += 1 }; order.update { $0.append("over") } } }
            out.refuses = true; out.loseDevice()
        }
        await until { played.value == 2 }; await settle()
        #expect(played.value == 2 && lost.value == 1 && order.value.first == "lost", "told first, so that the line does not count as heard")
    }
    @Test func stoppedWhileItWaitsForAnOutputNothingComesLater() async throws {
        let out = EngineOutput(offline: true, pause: 0.05), played = Box(0), lost = Box(0)
        try await MainActor.run {
            out.onLost = { lost.update { $0 += 1 } }
            try out.open(piece().format); out.play(piece()) { played.update { $0 += 1 } }; out.refuses = true; out.loseDevice(); out.silence()
        }
        #expect(played.value == 1); await settle(1); #expect(played.value == 1 && lost.value == 0)
    }
    /// A question nobody heard must not be answered by voice.
    @Test func aLineThatNeverSoundedDoesNotCountAsSpoken() async {
        let e = FakeEngine(), s = SpeechOut(engine: e), whole = Box<[Bool]>([])
        s.enqueue("Delete it?") { d in whole.update { $0.append(d) } }; e.end(); #expect(whole.value == [false])
        s.enqueue("Delete it?") { d in whole.update { $0.append(d) } }; e.begin(); e.end(); #expect(whole.value == [false, true])
    }
    /// The real synthesizer and the real engine, rendered by hand: samples instead of sound.
    @Test func theEnginePlaysWhatWasRendered() async throws {
        let out = EngineOutput(offline: true), ended = Box(0), began = Box<Date?>(nil), v = PlayerVoice(voice: nil, output: out)
        v.warmUp(); await settle(1.5)
        let t = Date(); v.speak("Start with one small project.", began: { began.value = Date() }, ended: { ended.update { $0 += 1 } })
        for _ in 0..<100 where began.value == nil { await settle(0.02) }
        print("PLAYER first sound after \(Int((began.value?.timeIntervalSince(t) ?? 9) * 1000)) ms, warm"); await settle(1)
        var loud = 0; for _ in 0..<60 { loud += try await MainActor.run { try out.pull(4096) }.filter { abs($0) > 0.01 }.count }
        await settle(0.5); #expect(loud > 5_000, "\(loud) samples"); #expect(ended.value == 1)
    }
}
