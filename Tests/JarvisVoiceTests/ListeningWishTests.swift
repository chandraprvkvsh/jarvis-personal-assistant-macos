import Foundation
import KitVoice
import Testing
@testable import JarvisVoice

@Suite struct ListeningWishTests {
    @Test func aLostPermissionPausesAndIsToldOnce() {
        var w = ListeningWish()
        #expect(w.check(wanted: true, allowed: false) == .tellBlocked)
        for _ in 0..<3 { #expect(w.check(wanted: true, allowed: false) == .nothing) }
        #expect(w.check(wanted: true, allowed: true) == .start); #expect(w.check(wanted: true, allowed: true) == .nothing)
        #expect(w.check(wanted: true, allowed: false) == .tellBlocked, "lost again: told again")
        #expect(w.check(wanted: false, allowed: false) == .stop); #expect(w.check(wanted: false, allowed: true) == .nothing, "the permission alone starts nothing")
        #expect(w.state == .off)
    }

    @Test func thatItIsStillOnIsSaidOnce() {
        var wish = ListeningWish()
        wish.carryOn()
        #expect(wish.check(wanted: true, allowed: true) == .start)
        let said1 = wish.greet(paused: false)
        #expect(said1)
        #expect(wish.check(wanted: false, allowed: true) == .stop)
        #expect(wish.check(wanted: true, allowed: true) == .start)
        let said2 = wish.greet(paused: false)
        #expect(!said2)
    }

    @Test func afterALostPermissionItIsSaidOnceAgain() {
        var wish = ListeningWish()
        #expect(wish.check(wanted: true, allowed: false) == .tellBlocked)
        #expect(wish.check(wanted: true, allowed: true) == .start)
        let said3 = wish.greet(paused: false)
        #expect(said3)
        #expect(wish.check(wanted: false, allowed: true) == .stop)
        #expect(wish.check(wanted: true, allowed: true) == .start)
        let said4 = wish.greet(paused: false)
        #expect(!said4)
    }

    /// A start into a timed pause says nothing, and nothing is left over for a later start. Nor after the user switched it off.
    @Test func nothingStaysOwed() {
        var wish = ListeningWish()
        wish.carryOn()
        #expect(wish.check(wanted: true, allowed: true) == .start)
        let said5 = wish.greet(paused: true)
        #expect(!said5)
        let said6 = wish.greet(paused: false)
        #expect(!said6)
        var blocked = ListeningWish()
        #expect(blocked.check(wanted: true, allowed: false) == .tellBlocked)
        #expect(blocked.check(wanted: false, allowed: false) == .stop)
        #expect(blocked.check(wanted: true, allowed: true) == .start)
        let said7 = blocked.greet(paused: false)
        #expect(!said7)
    }

    @Test func theEndOfAPauseIsKeptInTheFile() throws {
        let dir = try temporaryFolder().path; defer { try? FileManager.default.removeItem(atPath: dir) }
        var s = VoiceSettings(); s.handsFree = true; s.pausedUntil = Date(timeIntervalSinceReferenceDate: 800_000_000)
        try s.save(dataDir: dir); #expect(VoiceSettings.load(dataDir: dir) == s)
        // A file from before this field.
        try #"{"handsFree":true}"#.write(toFile: VoiceSettings.path(dataDir: dir), atomically: true, encoding: .utf8)
        #expect(VoiceSettings.load(dataDir: dir).pausedUntil == nil); #expect(VoiceSettings.load(dataDir: dir).handsFree)
    }

    @Test func silencedRepliesStaySilentAfterARestart() throws {
        let dir = try temporaryFolder().path; defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(!VoiceSettings.load(dataDir: dir).muted)
        var s = VoiceSettings(); s.muted = true
        try s.save(dataDir: dir); #expect(VoiceSettings.load(dataDir: dir).muted)
        // A file from before this field.
        try #"{"handsFree":true}"#.write(toFile: VoiceSettings.path(dataDir: dir), atomically: true, encoding: .utf8)
        #expect(!VoiceSettings.load(dataDir: dir).muted); #expect(VoiceSettings.load(dataDir: dir).handsFree)
    }
}

/// "Stop listening for an hour", with a wall clock the test moves together with the capture clock.
@Suite struct TimedPauseTests {
    static let start = Date(timeIntervalSince1970: 1_798_000_000)
    static let india = TimeZone(identifier: "Asia/Kolkata")!

    @Test func forAnHourIsSaidKeptAndEndsByItself() {
        let r = Rig(wall: Self.start, zone: Self.india)
        r.voice.setHandsFree(true); r.wait(1)
        r.hear("Jarvis, stop listening for an hour.", at: 2); r.wait(2)
        #expect(r.said.value == ["Okay, I stopped listening for 1 hour. The hotkey still works."])
        #expect(r.state == .paused(WakeSession.askedReason)); #expect(r.recognizer.calls.value.last == "close"); #expect(r.voice.snapshot.handsFree)
        let end = r.ends.value.last.flatMap { $0 }
        #expect(end.map { abs($0.timeIntervalSince(Self.start) - 3600) < 10 } == true)
        r.clock.update { $0 += 3600 }; r.wait(1)
        #expect(r.state == .armed); #expect(r.ends.value.last == .some(nil), "and the file is cleared")
    }

    @Test func untilFiveKnowsTheTimeOfDay() {
        let r = Rig(wall: Self.start, zone: Self.india)
        r.voice.setHandsFree(true); r.wait(1)
        r.hear("Jarvis, stop listening until five.", at: 2); r.wait(2)
        #expect(r.said.value == ["Okay, I stopped listening until 5 PM. The hotkey still works."]); #expect(r.lines.value.isEmpty, "not switched off for good")
    }

    @Test func aRestartGoesOnWithThePauseAndAnOldOneIsOver() {
        let r = Rig(wall: Self.start, zone: Self.india)
        r.voice.setHandsFree(true, pausedUntil: Self.start.addingTimeInterval(600)); r.wait(1)
        #expect(r.state == .paused(WakeSession.askedReason)); #expect(r.said.value.isEmpty, "silent"); #expect(r.recognizer.calls.value.isEmpty, "the microphone never opened")
        r.clock.update { $0 += 600 }; r.wait(1); #expect(r.state == .armed)
        let old = Rig(wall: Self.start, zone: Self.india)
        old.voice.setHandsFree(true, pausedUntil: Self.start.addingTimeInterval(-1)); old.wait(1); #expect(old.state == .armed)
    }

    /// The capture clock stands still while the Mac sleeps.
    @Test func sleepingDoesNotMakeThePauseLonger() {
        let r = Rig(wall: Self.start, zone: Self.india)
        r.voice.setHandsFree(true, pausedUntil: Self.start.addingTimeInterval(3600)); r.wait(1)
        r.slept.value = 3600; r.voice.systemDidWake(); r.wait(1)
        #expect(r.state == .armed)
    }

    @Test func theTalkKeyTakesOneRequestDuringAPauseAndThePauseGoesOn() {
        let rig = Rig()
        rig.voice.setHandsFree(true, pausedUntil: Date(timeIntervalSince1970: 1_798_003_600)); rig.voice.settle()
        #expect(rig.state == .paused(WakeSession.askedReason) && !rig.voice.snapshot.microphone)
        rig.voice.hotkeyDown(); rig.voice.settle()
        #expect(rig.voice.snapshot.microphone)
        rig.hear("what is due today", at: 1); rig.wait(1)
        rig.voice.hotkeyUp(); rig.wait(2)
        #expect(rig.submitted.value == ["hotkey: what is due today"])
        rig.voice.turnFinished(question: false); rig.voice.settle()
        #expect(rig.state == .paused(WakeSession.askedReason) && !rig.voice.snapshot.microphone)
    }

    @Test func noiseMakesTheNameNecessary() {
        let r = Rig(wall: Self.start, zone: Self.india)
        r.voice.setHandsFree(true); r.wait(1); #expect(!r.voice.snapshot.noisy)
        r.hear("Jarvis, what is due?", at: 2); r.wait(2); #expect(r.turns.value.last?.noisy == false)
        r.voice.turnFinished(question: false); r.wait(1)
        for t in [10.0, 20.0] {
            r.clock.value = t
            r.voice.recognizer(.heard(.volatile("Jarvis", start: t, end: t + 0.4, receivedAt: t + 0.5))); r.voice.settle()
            r.hear("Travis went home early.", at: t); r.wait(2)
        }
        #expect(r.voice.snapshot.noisy)
        r.hear("Jarvis, what is due?", at: 30); r.wait(2); #expect(r.turns.value.last?.noisy == true)
    }
}
