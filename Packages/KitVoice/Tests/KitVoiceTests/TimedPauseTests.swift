import Foundation
import Testing
@testable import KitVoice

private let utc = TimeZone(identifier: "UTC")!
private func at(_ h: Int, _ m: Int = 0) -> Date { Date(timeIntervalSince1970: 1_797_897_600 + Double(h * 3600 + m * 60)) }

@Suite struct ListeningPauseTests {
    @Test(arguments: [
        ("an hour", 3600.0), ("1 hour", 3600), ("one hour.", 3600), ("half an hour", 1800), ("an hour and a half", 5400),
        ("two and a half hours", 9000), ("1.5 hours", 5400), ("90 minutes", 5400), ("twenty five minutes", 1500), ("the next 10 minutes", 600),
        ("an hour and 20 minutes", 4800), ("a couple of hours", 7200), ("a quarter of an hour", 900), ("thirty seconds", 30), ("about an hour or so", 3600),
    ]) func durations(_ t: String, _ s: Double) {
        #expect(BuiltInCommand.match("Stop listening for \(t)") == .handsFreeOffFor(.duration(s)))
    }

    @Test(arguments: [
        ("five", 5, 0, true), ("5.", 5, 0, true), ("five o'clock", 5, 0, true), ("5:30", 5, 30, true), ("5.30", 5, 30, true), ("five thirty", 5, 30, true),
        ("half past five", 5, 30, true), ("quarter to six", 5, 45, true), ("ten past six", 6, 10, true), ("5 p.m.", 17, 0, false), ("5pm", 17, 0, false),
        ("five in the evening", 17, 0, false), ("7 in the morning", 7, 0, false), ("12 am", 0, 0, false), ("noon", 12, 0, false), ("midnight", 0, 0, false), ("17:45", 17, 45, false),
    ]) func clockTimes(_ t: String, _ h: Int, _ m: Int, _ ambiguous: Bool) {
        #expect(BuiltInCommand.match("stop listening until \(t)") == .handsFreeOffFor(.until(ClockTime(hour: h, minute: m, isAmbiguous: ambiguous))))
    }

    @Test(arguments: ["stop listening for a while", "stop listening until tomorrow", "stop listening for a week", "stop listening for zero minutes",
                      "go to sleep until 25:00", "stop listening until 5:75", "stop listening for"])
    func anUnclearSpanStopsForGood(_ t: String) { #expect(BuiltInCommand.match(t) == .handsFreeOff) }

    @Test(arguments: ["stop listening to my brother", "remind me to stop listening for an hour", "stop for an hour", "sleep until five"])
    func otherSentencesAreNotAPause(_ t: String) { #expect(BuiltInCommand.match(t) == nil) }

    @Test func recogniserVariantsAndPoliteness() {
        #expect(BuiltInCommand.match("Stopped listening for an hour, please.") == .handsFreeOffFor(.duration(3600)))
        #expect(BuiltInCommand.match("go to sleep till 5") == .handsFreeOffFor(.until(ClockTime(hour: 5, minute: 0, isAmbiguous: true))))
    }

    @Test func theNextSuchTimeIsMeant() {
        let five = ClockTime(hour: 5, minute: 0, isAmbiguous: true)
        #expect(five.next(after: at(14), in: utc) == at(17))
        #expect(five.next(after: at(3), in: utc) == at(5))
        #expect(five.next(after: at(17), in: utc) == at(29))
        #expect(ClockTime(hour: 17, minute: 0).next(after: at(3), in: utc) == at(17))
        #expect(ClockTime(hour: 12, minute: 0, isAmbiguous: true).next(after: at(14), in: utc) == at(24))
    }
}

@Suite struct TimedPauseSessionTests {
    private func paused(_ words: String, clock: Date? = nil) -> Script {
        var x = Script()
        if let clock { x.send(.localTime(clock, utc)) }
        x.final("Jarvis,@1-1.7 stop@1.7-2 listening@2-2.4 " + words, at: 4)
        x.run(to: 5)
        return x
    }

    @Test func anHourLaterItListensAgainByItself() {
        var x = paused("for@2.4-2.6 an@2.6-2.7 hour.@2.7-3")
        #expect(x.s.state == .paused(WakeSession.askedReason)); #expect(!x.s.wantsMicrophone); #expect(x.submits.isEmpty)
        #expect(x.announcements == ["Okay, I stopped listening for 1 hour. The hotkey still works."])
        #expect(x.count(.cue(.accepted)) == 1)
        x.final("Jarvis,@10-10.7 call@10.7-11 Asha@11-11.4", at: 12.5); x.run(to: 3600)
        #expect(x.submits.isEmpty); #expect(x.s.state == .paused(WakeSession.askedReason))
        x.run(to: 3605); #expect(x.s.state == .armed); #expect(x.s.wantsMicrophone); #expect(x.s.pausedUntil == nil)
    }

    @Test func untilFiveUsesTheClockOfTheHost() {
        var x = paused("until@2.4-2.6 five.@2.6-3", clock: at(16, 59))
        #expect(x.announcements == ["Okay, I stopped listening until 5 PM. The hotkey still works."])
        #expect(x.s.pausedUntilDate == at(17))
        x.run(to: 59); #expect(!x.s.wantsMicrophone)
        x.run(to: 61); #expect(x.s.state == .armed)
    }

    @Test func untilFiveWithoutAClockStopsForGood() {
        let x = paused("until@2.4-2.6 five.@2.6-3")
        #expect(x.s.state == .off); #expect(x.announcements == [FixedLine.handsFreeOff.rawValue])
    }

    /// The capture clock may stand still while the Mac sleeps; the wall clock does not.
    @Test func aNewLocalTimeCorrectsTheEnd() {
        var x = paused("for@2.4-2.6 an@2.6-2.7 hour.@2.7-3", clock: at(10))
        x.send(.localTime(at(12), utc))
        #expect(x.s.state == .armed)
    }

    @Test func aClockSetBackDoesNotStretchThePauseWithoutLimit() {
        var x = paused("for@2.4-2.6 an@2.6-2.7 hour.@2.7-3", clock: at(10))
        x.send(.localTime(at(-1000), utc))
        #expect(x.s.pausedUntil! <= 86_410); #expect(!x.s.wantsMicrophone)
    }

    @Test func theHotkeyWorksDuringThePauseAndDoesNotEndIt() {
        var x = paused("for@2.4-2.6 an@2.6-2.7 hour.@2.7-3")
        x.run(to: 20); x.send(.hotkeyDown); #expect(x.s.wantsMicrophone)
        x.run(to: 22); x.send(.hotkeyUp)
        x.final("call@20.5-20.9 Asha@20.9-21.4", at: 22.5); x.run(to: 25)
        #expect(x.submits == ["call Asha"])
        x.send(.turnFinished); #expect(x.s.state == .paused(WakeSession.askedReason))
    }

    @Test func turningHandsFreeOnOrOffEndsThePause() {
        var x = paused("for@2.4-2.6 an@2.6-2.7 hour.@2.7-3")
        x.send(.setHandsFree(true)); #expect(x.s.state == .armed)
        x = paused("for@2.4-2.6 an@2.6-2.7 hour.@2.7-3")
        x.send(.setHandsFree(false)); x.run(to: 4000); #expect(x.s.state == .off)
    }

    @Test func aLockedScreenOutlivesThePauseAndThePauseOutlivesTheLock() {
        var x = paused("for@2.4-2.6 an@2.6-2.7 hour.@2.7-3")
        x.send(.systemPause("screen locked")); #expect(x.s.state == .paused("screen locked"))
        x.send(.systemResume); #expect(x.s.state == .paused(WakeSession.askedReason))
        x.send(.systemPause("screen locked")); x.run(to: 3700); #expect(!x.s.wantsMicrophone)
        x.send(.systemResume); #expect(x.s.state == .armed)
    }

    @Test func aQuestionDuringThePauseOpensNoFollowUp() {
        var x = paused("for@2.4-2.6 an@2.6-2.7 hour.@2.7-3")
        x.say("Shall I go on?", from: 10, to: 12)
        #expect(x.s.state == .paused(WakeSession.askedReason)); #expect(!x.s.wantsMicrophone)
    }

    @Test func theHostRestoresAPauseAfterARestart() {
        var x = Script(); x.send(.pauseListening(for: 60)); #expect(!x.s.wantsMicrophone); #expect(x.announcements.isEmpty)
        x.run(to: 61); #expect(x.s.state == .armed)
        for bad in [Double.nan, .infinity, 0, -5] { x.send(.pauseListening(for: bad)); #expect(x.s.state == .armed) }
        var off = Script(handsFree: false); off.send(.pauseListening(for: 60)); #expect(off.s.state == .off); #expect(off.s.pausedUntil == nil)
    }

    @Test func pauseLinesAreClean() {
        for (s, t) in [(30.0, "30 seconds"), (60, "1 minute"), (5400, "1 hour and 30 minutes"), (7200, "2 hours")] {
            #expect(ListeningPause.duration(s).line(until: nil, in: utc) == "Okay, I stopped listening for \(t). The hotkey still works.")
        }
        let l = ListeningPause.until(ClockTime(hour: 5, minute: 5)).line(until: at(5, 5), in: utc)
        #expect(l == "Okay, I stopped listening until 5:05 AM. The hotkey still works."); #expect(!SpokenTextPolicy.containsWakeName(l))
    }
}

@Suite struct NoisyRoomTests {
    /// Two wake candidates that the final text did not confirm, inside a minute.
    private func noisy() -> Script {
        var x = Script()
        for t in [2.0, 8] { x.volatile("Jarvis", at: t); x.final("Travis@\(t - 0.5)-\(t)", at: t + 1) }
        return x
    }

    @Test func oneCandidateChangesNothing() {
        var x = Script()
        x.volatile("Jarvis", at: 2); x.final("Travis@1.5-2", at: 3)
        #expect(!x.s.answersNeedName)
        x.say("Delete it?", from: 10, to: 11); x.final("Yes.@12-12.4", at: 13.5); #expect(x.submits == ["Yes."])
    }

    @Test func slowCandidatesChangeNothing() {
        var x = Script()
        for t in [2.0, 70] { x.volatile("Jarvis", at: t); x.final("Travis@\(t - 0.5)-\(t)", at: t + 1) }
        #expect(!x.s.answersNeedName)
    }

    @Test func anAnswerNeedsTheName() {
        var x = noisy()
        #expect(x.s.answersNeedName); #expect(x.announcements.isEmpty)
        x.send(.approvalLive(true)); x.say("Delete it?", from: 20, to: 21)
        #expect(x.s.state == .followUp)
        x.final("Yes.@22-22.4", at: 23.5); x.run(to: 25)
        #expect(x.submits.isEmpty); #expect(x.s.state == .followUp, "a voice from the television does not use the window up")
        x.final("Jarvis,@25.5-26 yes.@26-26.4", at: 27.5); x.run(to: 28)
        #expect(x.submits == ["yes."]); #expect(x.triggers == [.wakeWord])
    }

    @Test func theNameInsideASentenceIsNotEnough() {
        var x = noisy()
        x.say("Delete it?", from: 20, to: 21)
        x.final("ask@22-22.3 Jarvis@22.3-22.8 yes@22.8-23", at: 24); x.run(to: 40)
        #expect(x.submits.isEmpty)
    }

    @Test func unfinishedTextIsNoWayAround() {
        var x = noisy()
        x.say("Delete it?", from: 20, to: 21)
        x.volatile("yes", at: 25, from: 21); x.run(to: 45)
        #expect(x.submits.isEmpty); #expect(x.s.state == .armed)
    }

    @Test func theHotkeyAndWakeCommandsStillWork() {
        var x = noisy()
        x.final("Jarvis,@20-20.7 call@20.7-21 Asha@21-21.4", at: 22.5); x.run(to: 24); x.send(.turnFinished)
        x.send(.hotkeyDown); x.run(to: 26); x.send(.hotkeyUp); x.final("yes@24.5-25", at: 26.5); x.run(to: 29)
        #expect(x.submits == ["call Asha", "yes"]); #expect(x.triggers == [.wakeWord, .hotkey])
    }

    @Test func itEndsAfterTenMinutesOrWhenTheOwnerTurnsHandsFreeOn() {
        var x = noisy()
        x.run(to: 605); #expect(x.s.answersNeedName)
        x.run(to: 610); #expect(!x.s.answersNeedName)
        x.say("Delete it?", from: 620, to: 621); x.final("Yes.@622-622.4", at: 623.5); #expect(x.submits == ["Yes."])
        x = noisy(); x.send(.setHandsFree(true)); #expect(!x.s.answersNeedName)
    }
}
