import Foundation
import KitVoice
import Testing
@testable import JarvisVoice

/// The talk key held past the limit with hands-free on: a release can be lost, so nothing of it is sent, as with hands-free off.
@Suite struct HeldTooLongTests {
    private let cap = WakeConfig().dictationCap
    private func holding() -> Rig {
        let rig = Rig()
        rig.voice.setHandsFree(true); rig.voice.settle(); rig.wait(1)
        rig.voice.hotkeyDown(); rig.voice.settle()
        #expect(rig.state == .attending)
        return rig
    }

    @Test func pastTheLimitNothingIsSentAndTheOwnerIsTold() {
        let rig = holding()
        rig.hear("delete the plumber task", at: rig.clock.value + 1)
        rig.wait(cap + 1)
        #expect(rig.submitted.value.isEmpty && rig.tooLong == 1)
        #expect(rig.state == .armed && rig.voice.snapshot.microphone, "it goes on listening for the name")
        #expect(!rig.states.value.contains(.muted))
        rig.voice.hotkeyUp(); rig.voice.settle(); rig.wait(5)
        #expect(rig.submitted.value.isEmpty && rig.tooLong == 1, "the late release sends nothing")
    }

    @Test(arguments: ["and the invoice", "Jarvis delete the invoice"]) func wordsThatArriveAtTheLimitDoNotSendIt(_ last: String) {
        let rig = holding()
        let began = rig.clock.value
        rig.hear("delete the plumber task", at: began + 1)
        rig.hear(last, at: began + cap - 1)
        rig.wait(4)
        #expect(rig.submitted.value.isEmpty && rig.tooLong == 1)
    }

    /// The end of the thrown-away words may still be on its way, with the name in it.
    @Test func lateWordsOfItWakeNobody() {
        let rig = holding()
        let said = rig.clock.value + cap - 1
        rig.wait(cap + 0.5)
        #expect(rig.tooLong == 1)
        rig.hear("Jarvis delete the plumber task", at: said); rig.wait(4)
        #expect(rig.submitted.value.isEmpty && rig.state == .armed)
        rig.hear("Jarvis what is due today", at: rig.clock.value + 1); rig.wait(4)
        #expect(rig.submitted.value == ["wakeWord: what is due today"])
    }

    @Test func theNextPressWorks() {
        let rig = holding()
        rig.wait(cap + 1); rig.voice.hotkeyDown(); rig.voice.settle()
        rig.hear("what is due today", at: rig.clock.value + 0.2)
        rig.voice.hotkeyUp(); rig.voice.settle(); rig.wait(3)
        #expect(rig.submitted.value == ["hotkey: what is due today"] && rig.tooLong == 1)
    }

    @Test func justBelowTheLimitItIsSent() {
        let rig = holding()
        rig.wait(cap - 5)
        rig.hear("what is due today", at: rig.clock.value + 0.2)
        rig.voice.hotkeyUp(); rig.voice.settle(); rig.wait(10)
        #expect(rig.submitted.value == ["hotkey: what is due today"] && rig.tooLong == 0)
    }

    /// Words of an emergency bring up a safety card, which changes nothing. They are never thrown away.
    @Test func anEmergencyIsStillPassedOn() {
        let rig = holding()
        rig.hear("I have chest pain", at: rig.clock.value + 1)
        rig.wait(cap + 3)
        #expect(rig.submitted.value == ["hotkey: I have chest pain"] && rig.tooLong == 0)
    }
}
