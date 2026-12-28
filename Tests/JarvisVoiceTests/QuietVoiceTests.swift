import AVFoundation
import KitVoice
import Testing
@testable import JarvisVoice

/// A voice from some distance, hardly louder than the room.
@Suite struct QuietVoiceTests {
    private struct Dice { var s: UInt64 = 7; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(1 << 30) - 1 } }
    /// Noise, with a voice-like tone mixture between two times.
    private func sound(_ seconds: Double, noise: Double, voice: Double = 0, from: Double = 0, to: Double = 0, pitch: Double = 110) -> [Int16] {
        var d = Dice(); return (0..<Int(seconds * 16_000)).map { i in
            let t = Double(i) / 16_000; var x = noise * d.next()
            if t >= from, t < to { for h in 1...12 { x += voice / 4 * sin(2 * .pi * pitch * Double(h) * t + Double(h)) } }
            return Int16(max(-1, min(1, x)) * 32_767) }
    }
    private func onsets(_ s: [Int16]) -> (fine: [Double], loud: [Double]) {
        var o = SpeechOnset(), v = VoiceActivity(), a: [Double] = [], b: [Double] = []
        for i in stride(from: 0, to: s.count - 1_599, by: 1_600) { s[i..<(i + 1_600)].withUnsafeBufferPointer { p in let end = Double(i + 1_600) / 16_000
            o.feed(p, rate: 16_000, endingAt: end); _ = v.feed(p, rate: 16_000, endingAt: end) }
            if let x = o.onsetAt, x != a.last { a.append(x) }; if let x = v.onsetAt, x != b.last { b.append(x) } }
        return (a, b)
    }

    /// The voice is 4 dB over the noise: too quiet for the rule by loudness, and a low one like a high one.
    @Test(arguments: [95.0, 120, 210]) func aQuietVoiceHasABeginning(_ pitch: Double) throws {
        let found = onsets(sound(10, noise: 0.02, voice: 0.013, from: 6, to: 8, pitch: pitch))
        #expect(found.loud.isEmpty, "\(found.loud)"); let at = try #require(found.fine.first); #expect(found.fine.count == 1 && abs(at - 6) < 0.25, "\(found.fine)")
    }
    @Test func steadyNoiseIsNoSpeech() {
        for n in [0.0, 0.001, 0.02, 0.1] { #expect(onsets(sound(60, noise: n)).fine.isEmpty, "\(n)") }
    }
    @Test func thePlaceOfTheNameComesFromTheFineEarUnlessItHearsThingsForLong() {
        #expect(SpeechOnset.best(fine: 5, loud: nil, at: 6) == 5); #expect(SpeechOnset.best(fine: nil, loud: 5, at: 6) == 5)
        // Speech that began earlier than the loud part: the name stood in the middle of it.
        #expect(SpeechOnset.best(fine: 5, loud: 6, at: 7) == 5); #expect(SpeechOnset.best(fine: 1, loud: 6, at: 7) == 6)
    }

    private func buffer(_ s: [Int16]) -> AVAudioPCMBuffer { let b = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!, frameCapacity: AVAudioFrameCount(s.count))!; b.frameLength = AVAudioFrameCount(s.count); for (i, x) in s.enumerated() { b.int16ChannelData![0][i] = x }; return b }
    private func peak(_ b: AVAudioPCMBuffer) -> Int { (0..<Int(b.frameLength)).map { abs(Int(b.int16ChannelData![0][$0])) }.max() ?? 0 }
    @Test func quietIsRaisedLoudIsNotAndNothingIsCut() {
        var g = QuietVoiceGain(); let quiet = buffer([Int16](repeating: 1_000, count: 1_600)), loud = buffer([Int16](repeating: 30_000, count: 1_600))
        #expect(peak(g.louder(quiet)) == 4_000); #expect(peak(quiet) == 1_000, "the original stays for whoever measures it")
        #expect(peak(g.louder(loud)) == 30_000, "from the first sample on"); #expect(peak(g.louder(quiet)) < 1_100, "a pause between two words")
        for _ in 0..<200 { _ = g.louder(quiet) }; #expect(peak(g.louder(quiet)) == 4_000)
    }
    /// The microphone fades in for 0.2 s. That quiet was taken for the quiet of the room, and the room then for speech.
    @available(macOS 26, *) @Test func theFadeInOfTheMicrophoneIsNoQuietRoom() async throws {
        final class Mic: AudioInput, @unchecked Sendable { var send: (@Sendable (AVAudioPCMBuffer, TimeInterval) -> Void)?; let up = DispatchSemaphore(value: 0)
            func start(handler: @escaping @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void, failed: @escaping @Sendable (String) -> Void) throws { send = handler; up.signal() }; func stop() {} }
        let mic = Mic(), spoke = Box(0), r = StreamRecognizer(source: mic, clock: CaptureClock()) { if case .voice = $0 { spoke.update { $0 += 1 } } }
        r.open(); defer { r.close() }
        for _ in 0..<200 where mic.send == nil { try await Task.sleep(for: .milliseconds(10)) }
        let send = try #require(mic.send)
        for i in 0..<50 { let s = Array(sound(6, noise: i < 2 ? 0.004 : 0.02)[(i * 1_600)..<((i + 1) * 1_600)]); send(buffer(s), 100 + Double(i) * 0.1) }
        #expect(spoke.value == 0)
    }
}
