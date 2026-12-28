import Foundation
import KitVoice
import Testing
@testable import JarvisVoice

/// "Stop" while the answer is still being worked out.
@Suite struct HushTests {
    @Test(arguments: ["stop", "Stop.", "Jarvis, stop", "Stop talking", "be quiet", "Enough.", "Hey Jarvis, stop it please", "shut up", "stopped"])
    func wordsThatOnlyAskForQuiet(_ said: String) { #expect(ListeningOrder.isHush(said)) }

    @Test(arguments: ["cancel", "cancel that", "never mind", "yes", "no", "don't stop", "stop the music", "stop listening", "stop the search", "not enough", "Jarvis", ""])
    func wordsThatDoNot(_ said: String) { #expect(!ListeningOrder.isHush(said)) }

    private func thinking() -> (Rig, Box<[TimeInterval]>) {
        let hushed = Box<[TimeInterval]>([])
        let rig = Rig(hush: { t in hushed.update { $0.append(t) } })
        rig.voice.setHandsFree(true); rig.voice.settle()
        rig.hear("Jarvis what should I do today", at: 1); rig.wait(2)
        #expect(rig.submitted.value.count == 1 && rig.state == .thinking)
        return (rig, hushed)
    }

    @Test(arguments: ["stop", "Jarvis stop"]) func saidWhileItThinksItHushesTheAnswerAndNothingElse(_ said: String) {
        let (rig, hushed) = thinking()
        let at = rig.clock.value + 0.5
        rig.hear(said, at: at)
        #expect(hushed.value.count == 1 && (hushed.value.first ?? 0) > rig.turns.value[0].startedAt)
        #expect(rig.submitted.value.count == 1, "it is no request and answers nothing")
    }

    @Test func otherWordsHushNothing() {
        let (rig, hushed) = thinking()
        rig.hear("cancel that", at: rig.clock.value + 0.5); rig.hear("please don't stop", at: rig.clock.value + 0.5)
        #expect(hushed.value.isEmpty)
    }

    @Test func afterTheTurnIsOverThereIsNothingToHush() {
        let (rig, hushed) = thinking()
        rig.voice.turnFinished(question: false); rig.voice.settle()
        rig.hear("stop", at: rig.clock.value + 0.5)
        #expect(hushed.value.isEmpty)
    }

    /// "Let me look at that." is being said, and the answer is still to come.
    @Test func saidOverTheFirstWordsOfAnAnswerItHushesTheRest() {
        let (rig, hushed) = thinking()
        rig.speech.enqueue("Let me look at that."); rig.voice.settle(); rig.engine.begin(); rig.voice.settle()
        rig.wait(1)
        rig.hear("Jarvis stop", at: rig.clock.value + 0.1)
        #expect(rig.engine.stops.value == 1 && hushed.value.count == 1)
    }

    /// The talk key over that line ends the line; only the word "stop" hushes the answer.
    @Test func theTalkKeyAloneHushesNothing() {
        let (rig, hushed) = thinking()
        rig.speech.enqueue("Let me look at that."); rig.voice.settle(); rig.engine.begin(); rig.voice.settle()
        rig.voice.hotkeyDown(); rig.voice.settle()
        #expect(hushed.value.isEmpty)
    }

    /// Its own word in the microphone is nobody's order.
    @Test func itsOwnLineHushesNothing() {
        let (rig, hushed) = thinking()
        rig.speech.enqueue("Enough."); rig.voice.settle(); rig.engine.begin(); rig.voice.settle()
        rig.wait(0.5)
        rig.hear("Enough.", at: rig.clock.value + 0.1)
        #expect(rig.engine.stops.value == 0 && hushed.value.isEmpty)
    }

    @Test func aPauseCanBeEndedFromTheMenu() {
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        var wish = ListeningWish()
        #expect(!wish.canResume(pausedUntil: now + 60, now: now), "off")
        _ = wish.check(wanted: true, allowed: true)
        #expect(wish.canResume(pausedUntil: now + 60, now: now))
        #expect(!wish.canResume(pausedUntil: nil, now: now))
        #expect(!wish.canResume(pausedUntil: now - 1, now: now))
        _ = wish.check(wanted: true, allowed: false)
        #expect(!wish.canResume(pausedUntil: now + 60, now: now), "the permission is missing")
        let rig = Rig()
        rig.voice.setHandsFree(true, pausedUntil: now + 3600); rig.voice.settle()
        rig.voice.setHandsFree(true); rig.voice.settle()
        #expect(rig.state == .armed && rig.voice.snapshot.microphone && rig.voice.snapshot.pausedUntil == nil && rig.ends.value.last == .some(nil))
    }

    @Test func theMenuNamesTheTalkKey() {
        #expect(TalkKey.menuLine(status: 0) == "Talk key: hold Control+Option+J")
        #expect(TalkKey.menuLine(status: -9878)?.contains("Control+Option+J is taken") == true)
        #expect(TalkKey.menuLine(status: nil) == nil)
    }
}
