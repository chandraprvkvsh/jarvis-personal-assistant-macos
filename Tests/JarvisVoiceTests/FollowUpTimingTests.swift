import Foundation
import KitVoice
import Testing
@testable import JarvisVoice

@Suite struct FollowUpWordsTests {
    @Test(arguments: ["Yes, go ahead.", "yes go ahead", "Yes, do it.", "sure, go ahead", "okay, go ahead"]) func aLongerYesAnswersAnOffer(_ s: String) {
        #expect(ConversationWindow.judge(s, confidence: 0.9, after: .offer) == .take)
        #expect(ConversationWindow.judge(s, confidence: 0.1, after: .offer) == .ignore, "not certain")
        #expect(ConversationWindow.judge(s, confidence: 0.9, after: .question) == .take)
    }
    @Test(arguments: ["yes, go ahead and tell him", "yes, I told her", "go ahead of them"]) func talkInTheRoomDoesNot(_ s: String) {
        #expect(ConversationWindow.judge(s, confidence: 0.9, after: .offer) == .ignore)
    }
}

/// How soon after an answer may the user go on? Real recogniser, generated voices, no sound. FOLLOWUP_SWEEP=1 swift test --filter FollowUpSweep
@Suite(.serialized) struct FollowUpSweep {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["FOLLOWUP_SWEEP"] != nil)) func sweep() async throws {
        guard #available(macOS 26, *), await RecognizerTests.ready() else { return }
        let d = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: d) }
        for (voice, text) in [("Rishi", "Tell me more."), ("Aman", "Tell me more."), ("Tara", "Yes, go ahead."), ("Aman", "Why do you say that?")] {
            let clip = try FileInput.load(try Say.clip(voice, text, in: d))
            for delay in [0.0, 0.3, 0.7, 1.0, 2.0, 5.0] {
                let clock = CaptureClock(), input = FileInput(clock: clock), engine = FakeEngine(), speech = SpeechOut(engine: engine), got = Box<[String]>([])
                let v = VoiceController(speech: speech, host: VoiceHost(submit: { t in got.update { $0.append(t.text) } }, cue: { _ in }, announce: { _ in }, state: { _ in }, unavailable: { _ in }), now: { clock.now })
                let r = StreamRecognizer(source: input, clock: clock, locale: Locale(identifier: "en-IN")) { [weak v] in v?.recognizer($0) }
                v.attach(r); v.setHandsFree(true)
                while !input.isOpen { try await Task.sleep(for: .milliseconds(5)) }
                try await Task.sleep(for: .seconds(2))
                input.play(try FileInput.load(try Say.clip("Aman", "Jarvis, how do I get better at chess?", in: d)))
                for _ in 0..<100 where got.value.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
                speech.enqueue("Play slowly and look at every capture first."); v.settle(); engine.begin(); try await Task.sleep(for: .seconds(2))
                v.turnFinished(question: false, goesOn: true); engine.end(); v.settle()
                for _ in 0..<30 where v.snapshot.state != .followUp { try await Task.sleep(for: .milliseconds(20)) }
                let opened = v.snapshot.state; try await Task.sleep(for: .seconds(delay)); input.play(clip)
                for _ in 0..<80 where got.value.count < 2 { try await Task.sleep(for: .milliseconds(100)) }
                print("SWEEP|\(voice)|\(text)|\(delay)|\(opened)|\(got.value.dropFirst())|\(v.snapshot.log.suffix(5).map(\.what))")
                v.setHandsFree(false); v.settle()
            }
        }
    }
}
