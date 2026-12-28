import Testing
@testable import KitVoice

/// "Stop", said while Jarvis talks, on the loudspeaker and without the name. It ends the talking and does nothing else.
@Suite struct SpokenStopTests {
    static let list = "Deleted 10 tasks: call the plumber, buy oat milk and send the invoice"

    /// Jarvis speaks from 2 s on.
    private func talking(_ line: String = list) -> Script {
        var s = Script(); s.run(to: 2); s.send(.speechPlanned(at: 2, text: line)); s.send(.speechBegan(at: 2, text: line))
        #expect(s.s.state == .speaking); return s
    }
    private func stops(_ s: Script) -> Int { s.count(.stopSpeaking) }

    @Test(arguments: ["stop", "Stop.", "stop talking", "Jarvis stop", "Jarvis, stop.", "be quiet", "enough", "that's enough", "shut up", "stop please"])
    func endsTheLine(_ said: String) {
        var s = talking()
        s.volatile("deleted 10 tasks call the plumber \(said)", at: 4.5, from: 2.1)
        #expect(stops(s) == 1); #expect(s.submits == [])
        s.send(.speechEnded(at: 4.6)); s.run(to: 20)
        #expect(s.s.state == .armed); #expect(s.submits == [])
    }

    @Test func aFinishedResultCountsToo() {
        var s = talking()
        s.final("call@2.5-2.8 the@2.8-2.9 stop@4.0-4.4", at: 5)
        #expect(stops(s) == 1); #expect(s.submits == [])
    }

    @Test func onceForOneLine() {
        var s = talking()
        s.volatile("call the stop", at: 4, from: 2.1); s.volatile("call the stop stop", at: 4.3, from: 2.1); s.final("stop@3.6-3.9 stop@4-4.3", at: 4.5)
        #expect(stops(s) == 1)
    }

    /// Its own sentence holds the word, or one that sounds like it: nobody can tell whose it was.
    @Test(arguments: ["You have 3 open: stop the gym membership; call Asha", "Next is the shop at five", "Your stock report is due", "Stopped the timer"])
    func itsOwnWordIsNoStop(_ line: String) {
        var s = talking(line)
        s.volatile("you have three open stop", at: 4, from: 2.1); s.final("three@2.5-2.8 stop@3-3.4", at: 5)
        #expect(stops(s) == 0)
    }
    /// Jarvis never says its own name, so with the name in front it is the user.
    @Test func theNameTellsThemApart() {
        var s = talking("You have 3 open: stop the gym membership; call Asha")
        s.volatile("stop the gym jarvis stop", at: 5, from: 2.1)
        #expect(stops(s) == 1)
    }
    @Test func aLongerPhraseTellsThemApart() {
        var s = talking("You have 3 open: stop the gym membership; call Asha")
        s.volatile("stop the gym membership stop talking", at: 5, from: 2.1)
        #expect(stops(s) == 1)
    }
    @Test func aLineLongPastNoLongerCounts() {
        var s = talking("Stop the gym membership"); s.run(to: 5)
        s.final("stop@2.1-2.5 the@2.5-2.6 gym@2.6-3", at: 5)
        s.send(.speechPlanned(at: 5, text: "Call Asha about the invoice")); s.send(.speechBegan(at: 5, text: "Call Asha about the invoice"))
        s.volatile("about stop", at: 9.5, from: 8.2)
        #expect(stops(s) == 1)
    }

    @Test(arguments: ["please don't stop", "never stop", "it was not enough"]) func theOppositeIsNoStop(_ said: String) {
        var s = talking(); s.volatile("call the plumber \(said)", at: 4, from: 2.1)
        #expect(stops(s) == 0)
    }

    /// Words from before the line do not end it: "remind me to stop smoking" is answered.
    @Test func whatWasSaidBeforeTheLineDoesNotCount() {
        var s = Script(); s.run(to: 1); s.volatile("we should stop", at: 1.5, from: 0.5)
        s.send(.speechPlanned(at: 2, text: "Call the plumber")); s.send(.speechBegan(at: 2, text: "Call the plumber"))
        s.volatile("we should stop call", at: 2.6, from: 0.5); #expect(stops(s) == 0)
        s.final("we@0.5-0.7 should@0.7-1 stop@1-1.4 call@2.1-2.4", at: 3); #expect(stops(s) == 0)
    }

    // MARK: it is never more than a stop

    /// Nothing but "stop speaking" comes of it, whatever is open.
    @Test(arguments: [true, false]) func itApprovesAndRunsNothing(_ approval: Bool) {
        var s = Script(); s.run(to: 2)
        s.send(.questionWaits(true)); if approval { s.send(.approvalLive(true)) }
        s.send(.speechPlanned(at: 2, text: "Shall I delete all 10 of them?")); s.send(.speechBegan(at: 2, text: "Shall I delete all 10 of them?"))
        s.volatile("shall i delete stop", at: 3.5, from: 2.1); s.send(.speechEnded(at: 3.6))
        #expect(stops(s) == 1)
        // The question was cut off: no window opens in which any voice could answer it.
        s.run(to: 4.5); #expect(s.s.state == .armed)
        s.final("yes@5-5.3", at: 6); s.final("yes@6.5-6.8 delete@6.8-7.1 it@7.1-7.3", at: 8); s.run(to: 12)
        #expect(s.submits == [])
    }
    @Test func aQuestionThatIsReportedLateClosesTheWindow() {
        var s = talking(); s.send(.approvalLive(true)); s.volatile("call stop", at: 3, from: 2.1); s.send(.speechEnded(at: 3.1))
        s.run(to: 3.5); #expect(s.s.state == .followUp)
        s.send(.questionWaits(true)); #expect(s.s.state == .armed)
        s.send(.approvalLive(true)); #expect(s.s.state == .armed)
    }
    @Test func otherWordsOverALineAreStillIgnored() {
        var s = talking()
        for (i, w) in ["yes", "yes delete it", "confirm", "cancel", "delete everything", "Jarvis delete everything"].enumerated() { s.volatile(w, at: 3 + Double(i) * 0.3, from: 2.1) }
        s.final("Jarvis@3-3.4 delete@3.5-3.8 everything@3.8-4.2", at: 5.5)
        #expect(stops(s) == 0); #expect(s.submits == [])
    }

    // MARK: the next request

    /// The answer left the talk open, so the next request needs no name.
    @Test func aNewRequestCanFollow() {
        var s = talking(); s.send(.approvalLive(true)); s.volatile("call the stop", at: 4, from: 2.1); s.send(.speechEnded(at: 4.1)); s.run(to: 5)
        #expect(s.s.state == .followUp)
        s.final("call@2.3-2.5 the@2.5-2.6 stop@3.4-3.8 remind@5.2-5.5 me@5.5-5.6 to@5.6-5.7 call@5.7-6 Asha@6-6.4", at: 7); s.run(to: 9)
        #expect(s.submits == ["remind me to call Asha"]); #expect(s.triggers == [.followUp])
    }
    @Test func withTheNameItAlwaysCan() {
        var s = talking(); s.volatile("call the stop", at: 4, from: 2.1); s.send(.speechEnded(at: 4.1)); s.run(to: 5)
        s.final("Jarvis@5.5-5.9 add@6-6.2 milk@6.2-6.6", at: 7.5); s.run(to: 9)
        #expect(s.submits == ["add milk"])
    }
    /// The beginning fell into the end of the line: what is left may say something else.
    @Test func halfARequestIsNotTaken() {
        var s = talking(); s.send(.approvalLive(true)); s.volatile("call the stop", at: 4, from: 2.1); s.send(.speechEnded(at: 4.1))
        s.final("stop@3.4-3.8 don't@4.3-4.6 delete@4.75-5.0 the@5.0-5.1 plumber@5.1-5.5", at: 6); s.run(to: 8)
        #expect(s.submits == [])
        s.final("add@9-9.2 milk@9.2-9.6", at: 10.4); s.run(to: 12); #expect(s.submits == ["add milk"])
    }
    @Test func aYesAfterAStopIsNoAnswer() {
        var s = talking(); s.send(.approvalLive(true)); s.volatile("call stop", at: 3, from: 2.1); s.send(.speechEnded(at: 3.1))
        s.final("yes@6.5-6.8 delete@6.8-7 it@7-7.2", at: 8); s.run(to: 9.5)
        #expect(s.submits == [])
    }

    // MARK: where it cannot work

    /// Without hands-free the microphone is closed while Jarvis talks.
    @Test func handsFreeOffHearsNothing() {
        var s = Script(handsFree: false); s.say("Call the plumber", from: 1, to: 1.5)
        #expect(!s.s.wantsMicrophone)
    }
    /// The talk key ends the line in the same step.
    @Test(arguments: [true, false]) func theTalkKeyStopsAtOnce(_ handsFree: Bool) {
        var s = Script(handsFree: handsFree); s.run(to: 1); s.send(.speechPlanned(at: 1, text: "Call the plumber")); s.send(.speechBegan(at: 1, text: "Call the plumber"))
        #expect(s.s.handle(.hotkeyDown).first == .stopSpeaking)
    }
    /// The recogniser that listens over the voice can stop, and nothing else.
    @Test func whatIsOverheardCanOnlyStop() {
        var s = talking(); s.run(to: 3.4)
        s.send(.overheard(.volatile("Jarvis delete everything yes", start: 0, end: 3.4, receivedAt: 3.4))); #expect(s.effects.filter { $0 == .stopSpeaking }.isEmpty)
        s.send(.overheard(.volatile("Jarvis delete everything yes stop", start: 0, end: 3.6, receivedAt: 3.6)))
        #expect(stops(s) == 1); s.send(.speechEnded(at: 3.7)); s.run(to: 9); #expect(s.submits == [])
    }
}
