import Testing
@testable import JarvisVoice

@Suite struct TalkKeyTests {
    /// The review's case: press with hands-free off, switch it on while holding, release. The release must still close push-to-talk's microphone.
    @Test func switchingHandsFreeOnWhileHoldingDoesNotLoseTheRelease() {
        var key = TalkKey(), handsFree = false
        #expect(key.press { handsFree }); #expect(key.holder == .pushToTalk)
        handsFree = true
        #expect(key.press { handsFree } == false, "a second press opens nothing"); #expect(key.holder == .pushToTalk)
        #expect(key.release() == .pushToTalk); #expect(key.holder == .nobody)
        #expect(key.press { handsFree }); handsFree = false; #expect(key.release() == .session)
    }
    /// Without hands-free: pressed while Jarvis speaks, "cancel that" is about the line. It must not take back the last change.
    @Test func overALineStopWordsOnlySilence() {
        for said in ["Cancel that.", "stop", "Stop it", "Hey Jarvis, cancel that", "Jarvis stop", "please cancel that", "never mind", "Cancel that, Jarvis.", "No, cancel that", "okay stop"] {
            var key = TalkKey(); _ = key.press(overLine: true) { false }; _ = key.release(); #expect(key.onlySilences(said), "\(said)")
            _ = key.press(overLine: false) { false }; _ = key.release(); #expect(!key.onlySilences(said), "quiet: \(said)")
        }
        var key = TalkKey(); _ = key.press(overLine: true) { false }
        for said in ["cancel my meeting", "undo that", "stop listening", "what is next", "Jarvis", ""] { #expect(!key.onlySilences(said), "\(said)") }
    }
    @Test func cancelOverAQuestionIsItsAnswer() {
        var key = TalkKey(); _ = key.press(overLine: true) { false }; _ = key.release()
        for said in ["Cancel that.", "cancel", "never mind", "No, cancel that"] { #expect(key.request(said, questionWaits: true) == "cancel", "\(said)"); #expect(key.request(said, questionWaits: false) == nil, "\(said)") }
        for said in ["stop", "okay stop"] { #expect(key.request(said, questionWaits: true) == nil, "\(said)") }
        for said in ["cancel my meeting", "yes", ""] { #expect(key.request(said, questionWaits: true) == said) }
        _ = key.press(overLine: false) { false }; #expect(key.request("Cancel that.", questionWaits: true) == "Cancel that.", "in a quiet room it goes on as it was said")
    }
    /// A lost release (sleep, a locked screen, another app that swallows it) made the next press do nothing.
    @Test func aPressAfterALostReleaseIsANewOne() {
        var key = TalkKey()
        let first = key.releaseWasLost(at: 10); _ = key.press { false }
        let second = key.releaseWasLost(at: 15); #expect(!first && second)
        key.failed(); let taken = key.press { true }; #expect(taken && key.holder == .session)
        _ = key.release(); let third = key.releaseWasLost(at: 60); #expect(!third, "nothing is held")
    }
    /// Were the key to repeat, holding it must not cut the recording into pieces.
    @Test func aRepeatingKeyIsStillTheSamePress() {
        var key = TalkKey(), cut = 0; _ = key.releaseWasLost(at: 10); _ = key.press { false }
        for i in 0..<200 where key.releaseWasLost(at: 11.8 + Double(i) * 0.09) { cut += 1 }
        #expect(cut == 0 && key.holder == .pushToTalk)
    }
    @Test func afterALostReleaseTheSessionTakesTheNextPressAndNothingOfTheOldOne() {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(1)
        r.voice.hotkeyDown(); r.wait(0.3); r.hear("delete the plumber task", at: r.clock.value); r.wait(5)
        #expect(r.voice.releaseLost() == "delete the plumber task"); r.voice.hotkeyDown(); r.voice.settle(); #expect(r.state == .attending)
        r.wait(0.3); r.hear("what is due today", at: r.clock.value); r.voice.hotkeyUp(); r.wait(3)
        #expect(r.submitted.value == ["hotkey: what is due today"] && r.lost.value.isEmpty)
        #expect(r.voice.releaseLost() == "", "nothing was held")
    }
    @Test func theWordsAreShownWithTheReason() {
        #expect(LostRequest.soundMissing.line(heard: " call the bank ").hasSuffix("\"call the bank\"")); #expect(!LostRequest.heldTooLong.line().contains("heard:"))
    }
    @Test func aFailedStartHoldsNothing() { var key = TalkKey(); _ = key.press { false }; key.failed(); #expect(key.release() == .nobody) }
}
