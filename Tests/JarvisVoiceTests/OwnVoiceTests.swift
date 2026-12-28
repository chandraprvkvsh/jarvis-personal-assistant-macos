import Foundation
import KitVoice
import Testing
@testable import JarvisVoice

@Suite struct OwnVoiceTests {
    /// "Which one?" was asked and the microphone waits for the answer.
    private func waiting() -> Rig {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2)
        r.hear("Jarvis, done with that", at: 2); r.wait(1.5)
        r.speech.enqueue("Which one, the plumber or the bank?"); r.voice.turnFinished(question: true); r.voice.settle()
        r.engine.begin(); r.voice.settle(); r.wait(1); r.engine.end(); r.voice.settle(); r.wait(1)
        #expect(r.state == .followUp); return r
    }

    @Test(arguments: [true, false]) func aSpokenReminderIsNoAnswer(_ whole: Bool) {
        let r = waiting(), t = r.clock.value
        // The engine starts to sound and reports it only after the first word was heard.
        r.speech.enqueue("Ring the plumber")
        r.hear("Ring", at: t + 0.1); r.wait(0.3)
        r.engine.begin(); r.voice.settle()
        if whole { r.hear("the plumber", at: t + 0.5) }     // an echo canceller may leave only the beginning
        r.wait(0.5); r.engine.end(); r.voice.settle(); r.wait(1.5)
        #expect(r.submitted.value.count == 1); #expect(r.state == .followUp)
        r.hear("the bank", at: r.clock.value); r.wait(1.5)
        #expect(r.submitted.value.last == "followUp: the bank")
    }

    @Test func aReplyThatComesBackRewordedIsNoRequest() {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2)
        r.hear("Hey Jarvis, what time is it?", at: 2); r.wait(1.5)
        r.speech.enqueue("It is 10:35 pm."); r.voice.turnFinished(question: false, goesOn: true); r.voice.settle()
        r.engine.begin(); r.voice.settle(); r.wait(1.5); r.engine.end(); r.voice.settle(); r.wait(0.7)
        r.hear("Sunday. Today, 10:35 PM.", at: r.clock.value, confidence: 0.56); r.wait(1.5)
        #expect(r.submitted.value.count == 1, "\(r.submitted.value)"); #expect(r.state == .followUp)
        r.hear("remind me to call Asha", at: r.clock.value); r.wait(1.5)
        #expect(r.submitted.value.last == "followUp: remind me to call Asha")
    }

    @Test func aReminderCalledYesApprovesNothing() {
        let r = waiting(), t = r.clock.value
        r.speech.enqueue("Yes"); r.hear("Yes", at: t - 0.2); r.engine.begin(); r.wait(0.5); r.engine.end(); r.wait(1.5)
        #expect(r.submitted.value.count == 1)
    }

    /// While the talk key is held nothing new is said, so nothing of Jarvis is in the recording. Afterwards it is.
    @Test func nothingIsSaidWhileTheKeyIsHeld() {
        let r = Rig(); r.speech.hold(); r.speech.enqueue("Ring the plumber")
        #expect(r.engine.spoken.value == []); #expect(r.speech.isBusy)
        r.speech.letGo(); #expect(r.engine.spoken.value == ["Ring the plumber"])
        r.engine.begin(); r.engine.end(); #expect(!r.speech.isBusy)
    }
    @Test func aLineThatEndsWhileTheKeyIsHeldLetsNoOtherOneBegin() {
        let r = Rig(); r.speech.enqueue("One."); r.speech.enqueue("Two."); r.engine.begin()
        r.speech.hold(); r.engine.end(); #expect(r.engine.spoken.value == ["One."])
        r.speech.letGo(); #expect(r.engine.spoken.value == ["One.", "Two."])
    }
    @Test func aHeldLineThatIsStoppedLeavesNoTurnOpen() {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2); r.hear("Jarvis, what is next", at: 2); r.wait(1.5)
        r.speech.hold(); r.speech.enqueue("The invoice."); r.voice.turnFinished(question: false); r.voice.settle(); #expect(r.state == .thinking)
        r.speech.stopNow(); r.voice.settle(); #expect(r.state == .armed); r.speech.letGo(); #expect(r.engine.spoken.value == [])
    }
    /// A release that never comes must not silence Jarvis for good.
    @Test func theHoldEndsByItself() async throws {
        let r = Rig(); r.speech.hold(atMost: 0.05); r.speech.enqueue("One.")
        // The timer runs beside every other test, so wait for it rather than for a fixed time.
        for _ in 0..<200 where r.engine.spoken.value.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        #expect(r.engine.spoken.value == ["One."])
    }
}
