import Foundation
import KitVoice
import Testing
@testable import JarvisVoice

/// The transcript garbles Hinglish; the second recogniser often has it right. What it wrote may bring up a safety card and do nothing else.
@Suite struct EarSafetyTests {
    private func ear(_ r: Rig, _ text: String, at: Double, final: Bool = false) {
        // As the real one does: a word more each time, and every word carries the whole stretch since the last pause.
        let words = text.split(separator: " ").map(String.init)
        for n in 1...words.count {
            let end = at + Double(n) * 0.4, tokens = words.prefix(n).map { HeardToken($0, start: 0, end: end, confidence: nil) }
            r.voice.recognizer(.earWords(HeardResult(tokens: tokens, isFinal: final && n == words.count, start: 0, end: end, receivedAt: r.clock.value)))
        }
        r.voice.settle()
    }
    private func rig() -> Rig { let r = Rig(); r.voice.setHandsFree(true); r.wait(2); return r }

    @Test(arguments: [true, false]) func anUrgentSentenceOnlyTheEarUnderstoodGoesOut(_ final: Bool) {
        let r = rig()
        ear(r, "Jarvis my chest hurts badly", at: 2, final: final)
        r.hear("Jarvis, my just hearts badly", at: 2); r.wait(1.5)
        #expect(r.submitted.value.count == 1 && r.submitted.value[0].contains("chest hurts badly"), "\(r.submitted.value)")
        #expect(r.turns.value.first?.confidence == nil, "it can approve nothing")
    }
    @Test func itsWordsMayComeInPieces() {
        let r = rig()
        ear(r, "Jarvis", at: 2, final: true); ear(r, "my chess", at: 2.4); ear(r, "my chest hurts", at: 2.4)
        r.hear("Jarvis, my just hearts", at: 2); r.wait(1.5)
        #expect(r.submitted.value.count == 1 && r.submitted.value[0].contains("chest hurts"), "\(r.submitted.value)")
    }
    @Test func itsWordsMayComeJustAfterTheRequest() {
        let r = rig()
        r.hear("Jarvis, my just hearts", at: 2); r.wait(1.5)
        #expect(r.submitted.value == ["wakeWord: my just hearts"])
        ear(r, "Jarvis my chest hurts", at: 2); ear(r, "Jarvis my chest hurts", at: 2, final: true)
        #expect(r.submitted.value.count == 2 && r.submitted.value[1].contains("chest"), "once, not twice: \(r.submitted.value)")
    }
    @Test func anythingElseItWroteChangesNothing() {
        let r = rig()
        ear(r, "Jarvis delete the bank", at: 2)
        r.hear("Jarvis, call the bank", at: 2); r.wait(1.5)
        #expect(r.submitted.value == ["wakeWord: call the bank"])
    }
    @Test func whatWasSaidBeforeTheRequestDoesNotCount() {
        let r = rig()
        ear(r, "his chest hurts in this film", at: 2, final: true); r.wait(6)
        let t = r.clock.value
        ear(r, "Jarvis call the bank", at: t); r.hear("Jarvis, call the bank", at: t); r.wait(1.5)
        #expect(r.submitted.value == ["wakeWord: call the bank"])
    }
    @Test func withoutTheNameItOpensNothing() {
        let r = rig()
        ear(r, "my chest hurts", at: 2, final: true); r.hear("my just hearts", at: 2); r.wait(3)
        #expect(r.submitted.value == [])
    }
    @Test func itsOwnVoiceDoesNotCount() {
        let r = rig()
        r.speech.enqueue("Does your chest hurt?"); r.engine.begin(); r.voice.settle(); r.wait(1)
        ear(r, "does your chest hurt", at: r.clock.value - 0.8, final: true); r.wait(1)
        r.engine.end(); r.voice.turnFinished(question: true); r.wait(1.5)
        r.hear("no it is fine", at: r.clock.value); r.wait(1.5)
        #expect(!r.submitted.value.contains { $0.contains("chest") }, "\(r.submitted.value)")
    }
    /// After a reply the microphone takes only what is plainly for Jarvis. This is never dropped.
    @Test func inTheOpenMicrophoneItIsNotDropped() {
        let r = rig()
        r.hear("Jarvis, what is next", at: 2); r.wait(1.5)
        r.speech.enqueue("Two things."); r.engine.begin(); r.voice.settle(); r.wait(1); r.engine.end()
        r.voice.turnFinished(question: false, goesOn: true); r.wait(1.5)
        let t = r.clock.value
        ear(r, "my chest hurts badly", at: t); r.hear("Mai just hearts badly", at: t); r.wait(2)
        #expect(r.submitted.value.last?.contains("chest hurts badly") == true, "\(r.submitted.value)")
    }
}
