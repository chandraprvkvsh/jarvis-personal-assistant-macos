import AVFoundation
import Foundation
import Testing
@testable import JarvisVoice

/// What would otherwise only be noticed as silence is told, and told once.
@Suite struct VoiceNoticesTests {
    @Test func batteryIsSaidOnceAndThenOnlyShown() {
        var n = VoiceNotices()
        let first = n.paused("on battery")
        #expect(first.told?.comesUp == true && first.told?.aloud == true && first.told?.line.contains("battery") == true)
        let same = n.paused("on battery"); #expect(same.told == nil && !same.over)
        let back = n.paused(nil); #expect(back.told == nil && back.over)
        let again = n.paused("on battery"); #expect(again.told?.comesUp == false && again.told?.aloud == false)
    }
    @Test func aCallIsNotDisturbed() {
        var n = VoiceNotices()
        let t = n.paused("another app is using the microphone").told
        #expect(t?.comesUp == false && t?.aloud == false && t?.line.contains("talk key") == true)
        let locked = n.paused("the screen is locked"); #expect(locked.told == nil && locked.over)
        let open = n.paused(nil); #expect(open.told == nil && !open.over)
    }
    /// The reasons are the ones the monitor gives.
    @Test func theReasonsAreKnown() {
        var c = SystemConditions(), n = VoiceNotices()
        c.onBattery = true; #expect(n.paused(c.pauseReason(wakeOnBattery: false)).told != nil)
        c.otherAppUsesMicrophone = true; #expect(n.paused(c.pauseReason(wakeOnBattery: false)).told != nil)
    }
    @Test func aChangedVoiceIsToldOncePerEpisode() {
        var n = VoiceNotices()
        #expect(n.spoke(usual: false) == nil, "the usual voice may still be loading"); #expect(n.spoke(usual: false) != nil); #expect(n.spoke(usual: false) == nil)
        #expect(n.spoke(usual: true) == nil); #expect(n.spoke(usual: false, midway: true) != nil, "in the middle of an answer it is heard at once")
    }
    @Test func aMissingSpokenStopIsToldUntilItWorks() {
        var n = VoiceNotices()
        #expect(n.spokenStop(true) == nil); #expect(n.spokenStop(false)?.line.contains("Control+Option+J") == true); #expect(n.spokenStop(false) == nil)
        #expect(n.spokenStop(true) == nil); #expect(n.spokenStop(false) != nil)
    }
    @available(macOS 26, *)
    @Test func theLanguageOfTheSpokenStop() {
        let india = Locale(identifier: "en-IN")
        #expect(StopEar.language(for: india, installed: ["en-IN", "en-US"]) == "en-IN"); #expect(StopEar.language(for: india, installed: ["de-DE", "en-US"]) == "en-US"); #expect(StopEar.language(for: india, installed: ["de-DE"]) == nil)
    }
    @Test func theControllerPassesItOn() {
        let told = Box<[Bool]>([]), speech = SpeechOut(engine: FakeEngine())
        let c = VoiceController(speech: speech, host: VoiceHost(submit: { _ in }, cue: { _ in }, announce: { _ in }, state: { _ in }, unavailable: { _ in }, spokenStop: { on in told.update { $0.append(on) } }), automaticTicks: false, now: { 0 })
        c.recognizer(.spokenStop(false)); c.recognizer(.spokenStop(true)); c.settle()
        #expect(told.value == [false, true])
    }
}

/// Every way a line can be spoken ends at a female voice. Nothing is played: the utterances are only made.
@Suite struct FemaleVoiceTests {
    private func gender(_ id: String?) -> AVSpeechSynthesisVoiceGender? { SystemVoice.utterance("Hello.", voice: id).voice?.gender }

    @Test func theSystemVoiceIsFemaleWhateverIsAskedFor() throws {
        #expect(gender(nil) == .female, "no voice chosen"); #expect(gender("com.example.gone") == .female, "a voice that was removed"); #expect(gender("kokoro.af_heart") == .female, "the name of a neural voice")
        let men = AVSpeechSynthesisVoice.speechVoices().filter { $0.gender == .male }
        try #require(!men.isEmpty)
        for m in men { #expect(gender(m.identifier) == .female, "\(m.name)") }
        for w in VoiceChoice.ranked(VoiceChoice.installed()) { #expect(SystemVoice.utterance("Hello.", voice: w.id).voice?.identifier == w.id, "a female choice stays") }
    }
    @Test func theNeuralVoicesAreFemale() { #expect(NeuralSpeaker.allCases.allSatisfy { $0.candidate.female && $0.rawValue.hasPrefix("af_") }) }
    @Test func aSavedManIsNotPicked() {
        let man = VoiceCandidate(id: "m", name: "Daniel", language: "en-GB", female: false, quality: 3), woman = VoiceCandidate(id: "w", name: "Samantha", language: "en-US", female: true, quality: 1)
        #expect(VoiceChoice.pick([man, woman], saved: "m") == woman); #expect(VoiceChoice.pick([man], saved: "m") == nil)
        #expect(VoiceChoice.pick([man, woman] + NeuralSpeaker.allCases.map(\.candidate), saved: "m")?.id == NeuralSpeaker.heart.id)
    }
}
