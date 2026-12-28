import Foundation
import KitVoice
import Testing
@testable import JarvisVoice

/// "Cancel" with the talk key over a question is its answer. "Stop" is about the line alone.
@Suite struct CancelAnswersTests {
    /// A question is being read out in answer to a spoken turn, and the talk key is pressed over it.
    private func over(question: Bool, goesOn: Bool = false, _ said: String, then: (Rig) -> Void = { _ in }) -> [String] {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2)
        r.hear("Jarvis, delete call Raj", at: 2); r.wait(1.5)
        r.speech.enqueue(question ? "Shall I delete \"Call Raj\"?" : "Call Raj is at five."); r.voice.turnFinished(question: question, goesOn: goesOn); r.voice.settle()
        r.engine.begin(); r.voice.settle(); r.wait(1); then(r)
        press(r, said); return Array(r.submitted.value.dropFirst())
    }
    private func press(_ r: Rig, _ said: String) {
        r.voice.hotkeyDown(); r.speech.stopNow(); r.voice.settle(); r.wait(0.5)
        r.hear(said, at: r.clock.value); r.voice.hotkeyUp(); r.voice.settle(); r.wait(3)
    }
    @Test(arguments: ["cancel", "cancel that", "never mind", "no cancel that"]) func cancelOverAQuestionAnswersIt(_ said: String) {
        #expect(over(question: true, said) == ["hotkey: cancel"], "\(said)")
    }
    @Test func stopOnlySilencesTheQuestion() { #expect(over(question: true, "stop") == []) }
    @Test(arguments: [true, false]) func withoutAQuestionNothingIsSubmitted(_ goesOn: Bool) { #expect(over(question: false, goesOn: goesOn, "cancel that") == []) }
    @Test func anAnswerEndsTheSignal() {
        #expect(over(question: true, "cancel", then: { r in
            r.engine.end(); r.voice.settle(); r.wait(1); r.hear("no", at: r.clock.value); r.wait(1.5)
            r.voice.turnFinished(question: false); r.speech.enqueue("Water the plants."); r.voice.settle(); r.engine.begin(); r.voice.settle(); r.wait(1)
        }) == ["followUp: no"])
    }
    /// Nobody answered and the microphone closed: the app has dropped the question, so a later line has none.
    @Test func aQuestionNobodyAnsweredIsOver() {
        let got = over(question: true, "cancel", then: { r in
            r.engine.end(); r.voice.settle(); r.wait(30); #expect(r.state == .armed)
            r.speech.enqueue("Water the plants."); r.voice.settle(); r.engine.begin(); r.voice.settle(); r.wait(1)
        })
        #expect(got == [])
    }
}
