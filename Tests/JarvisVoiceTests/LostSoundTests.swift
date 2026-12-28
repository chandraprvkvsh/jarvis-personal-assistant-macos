import AVFoundation
import Foundation
import KitVoice
import Testing
@testable import JarvisVoice

/// Sound went missing while something was said. "Do not delete it" may have become "delete it", so nothing of it is done, and the user is told.
@Suite struct LostSoundTests {
    private func armed() -> Rig { let r = Rig(); r.voice.setHandsFree(true); r.wait(5); return r }
    private func send(_ r: Rig, _ e: RecognizerEvent) { r.voice.recognizer(e); r.voice.settle() }

    @Test func aRequestWithAHoleInItIsNotSent() {
        let r = armed(), t = r.clock.value
        send(r, .soundLost(from: t + 0.8, to: t + 1.3))
        r.hear("Jarvis delete the plumber task", at: t); r.wait(3)
        #expect(r.submitted.value.isEmpty); #expect(r.lost.value.map(\.why) == [.soundMissing]); #expect(r.state == .armed)
        r.wait(5); r.hear("Jarvis what is due today", at: r.clock.value); r.wait(3)
        #expect(r.submitted.value == ["wakeWord: what is due today"], "the next one is whole")
    }
    /// The hole can have swallowed the first word ("don't") or the last one.
    @Test(arguments: [-0.6, 2.2]) func aHoleAtEitherEndCountsToo(_ at: Double) {
        let r = armed(), t = r.clock.value + 1
        send(r, .soundLost(from: t + at, to: t + at + 0.4))
        r.hear("Jarvis delete the plumber task", at: t); r.wait(3)
        #expect(r.submitted.value.isEmpty && r.lost.value.count == 1)
    }
    @Test func aHoleLongBeforeItOrBeforeThePressDoesNotMatter() {
        let r = armed(); send(r, .soundLost(from: r.clock.value, to: r.clock.value + 0.5)); r.wait(4)
        r.hear("Jarvis what is due today", at: r.clock.value); r.wait(3); #expect(r.submitted.value.count == 1)
        let k = armed(); send(k, .soundLost(from: k.clock.value, to: k.clock.value + 0.5)); k.wait(1)
        k.voice.hotkeyDown(); k.voice.settle(); k.hear("what is due today", at: k.clock.value + 0.2); k.voice.hotkeyUp(); k.wait(3)
        #expect(k.submitted.value == ["hotkey: what is due today"])
    }
    /// The analyzer had to begin anew, the device changed, or recognition failed or hung: what was said before is gone, and the rest must not stand for the whole.
    @Test(arguments: 0..<4) func whenRecognitionBreaksInTheMiddleTheRestIsNotSent(_ how: Int) async throws {
        for key in [true, false] {
            let r = armed()
            if key { r.voice.hotkeyDown(); r.voice.settle(); r.wait(0.3); r.hear("do not", at: r.clock.value) } else { r.hear("Jarvis do not", at: r.clock.value) }
            #expect(r.state == .attending)
            send(r, [.cut, .stalled, .failed(.failed("x")), .failed(.failed(MicrophoneInput.changed))][how])
            #expect(r.lost.value.map(\.why) == [.soundMissing] && r.state == .armed, "\(key)")
            #expect(r.lost.value.first?.words == (key ? "do not" : ""), "words are shown again only when they were surely meant for it")
            try await Task.sleep(for: .milliseconds(60)); r.voice.settle()
            r.hear("delete the plumber task", at: r.clock.value + 0.2)
            if key { r.voice.hotkeyUp() }; r.wait(3)
            #expect(r.submitted.value.isEmpty && r.lost.value.count == 1); #expect(r.voice.snapshot.microphone)
        }
    }
    @Test func aBreakWhileNobodySpeaksIsNotMentioned() {
        let r = armed(); send(r, .cut); send(r, .stalled); #expect(r.lost.value.isEmpty && r.state == .armed)
    }
    /// It brings up a safety card, which changes nothing. Its words have no certainty.
    @Test func anEmergencyIsPassedOnAsFarAsItWasHeard() {
        let r = armed(); r.voice.hotkeyDown(); r.voice.settle(); r.hear("I have chest pain and", at: r.clock.value + 0.2); send(r, .cut)
        #expect(r.submitted.value == ["hotkey: I have chest pain and"]); #expect(r.turns.value.first?.confidence == nil); #expect(r.lost.value.isEmpty)
        let h = armed(), t = h.clock.value; send(h, .soundLost(from: t + 0.5, to: t + 1)); h.hear("Jarvis I have chest pain", at: t); h.wait(3)
        #expect(h.submitted.value.count == 1 && h.lost.value.isEmpty)
    }
    @Test func aLongNoteIsGivenBackAsText() {
        let r = armed(); r.hear("Jarvis listen", at: r.clock.value); r.wait(1.5); #expect(r.state == .dictating)
        r.hear("the kitchen needs new tiles", at: r.clock.value); send(r, .cut)
        #expect(r.submitted.value.isEmpty); #expect(r.lost.value.first?.words.hasSuffix("the kitchen needs new tiles") == true)
    }
}

/// Hands on what `FileInput` gives, but loses the buffers of a stretch of time, as an overloaded Mac does.
private final class LeakyInput: AudioInput, @unchecked Sendable {
    let inner: FileInput, hole = Box<ClosedRange<TimeInterval>?>(nil)
    init(_ i: FileInput) { inner = i }
    func start(handler: @escaping @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void, failed: @escaping @Sendable (String) -> Void) throws {
        try inner.start(handler: { [hole] b, t in if hole.value?.contains(t) != true { handler(b, t) } }, failed: failed)
    }
    func stop() { inner.stop() }
}

@Suite(.serialized) struct LostSoundRecognizerTests {
    /// The real recogniser on generated speech. A short hole does not throw the sentence before it away, and the times after it are right.
    @Test(.enabled { await RecognizerTests.ready() }) func aShortHoleKeepsTheSentenceAndALongOneIsReported() async throws {
        guard #available(macOS 26, *) else { return }
        let d = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: d) }
        let clip = try Say.clip("Samantha", "Jarvis, buy some oranges and bananas for the party.", in: d)
        for (length, kept) in [(0.6, true), (3.0, false)] {
            let clock = CaptureClock(), input = LeakyInput(FileInput(clock: clock)), finals = Box<[HeardToken]>([]), holes = Box(0), cuts = Box(0), problems = Box(0)
            let r = StreamRecognizer(source: input, clock: clock) { e in
                switch e {
                case .heard(let h) where h.isFinal: finals.update { $0 += h.tokens }
                case .soundLost: holes.update { $0 += 1 }
                case .cut: cuts.update { $0 += 1 }
                case .failed, .stalled: problems.update { $0 += 1 }
                default: break
                }
            }
            r.open(); defer { r.close() }
            try await Task.sleep(for: .seconds(1.5))
            let (_, end) = try input.inner.feed(clip)
            input.hole.value = (end - 0.8)...(end - 0.8 + length)
            try await Task.sleep(for: .seconds(end - clock.now + length + 1))
            let (start, _) = try input.inner.feed(clip)
            for _ in 0..<150 where !finals.value.contains(where: { $0.start > start - 0.5 }) { try await Task.sleep(for: .milliseconds(100)) }
            let before = finals.value.filter { $0.start < end }.map { $0.text.lowercased() }.joined(separator: " ")
            #expect(before.contains("oranges") == kept, "\(before)")
            #expect(holes.value == (kept ? 1 : 0) && cuts.value == (kept ? 0 : 1) && problems.value == 0)
            let again = try #require(finals.value.first { $0.start > start - 0.5 })
            #expect(abs(again.start - start) < 0.5, "word times after the hole")
        }
    }
}
