import Foundation
import Testing
@testable import KitVoice

/// Jarvis' own words must never answer a question or start anything, whatever the recogniser makes of them.
@Suite struct OwnVoiceTests {
    /// A question was asked, the follow-up window is open from 12.6 on.
    private func waiting() -> Script {
        var x = Script(); x.send(.approvalLive(true)); x.say("Which one, the plumber or the bank?", from: 10, to: 12); x.run(to: 14)
        #expect(x.s.state == .followUp); return x
    }

    @Test func theFirstWordOfAReminderIsNoAnswer() {
        for (word, end) in [("Ring", 15.3), ("Bring", 15.3), ("Yes", 15.3), ("Ring", 14.9)] {
            var x = waiting()
            x.run(to: 15); x.send(.speechBegan(at: 15, text: "Ring the plumber"))
            x.final("\(word)@14.5-\(end) the@15.3-15.4 plumber@15.4-16", at: 16.3)
            x.run(to: 16.4); x.send(.speechEnded(at: 16.4)); x.run(to: 19)
            #expect(x.submits.isEmpty, "\(word)"); #expect(x.count(.stopSpeaking) == 0)
            #expect(x.s.state == .followUp, "the owner can still answer")
            x.final("the@19.5-19.7 bank@19.7-20.1", at: 21); x.run(to: 22)
            #expect(x.submits == ["the bank"])
        }
    }

    /// The engine reports the beginning late. The result arrives before that report.
    @Test func aLateReportOfTheBeginningLetsNothingThrough() {
        var x = waiting()
        x.run(to: 15); x.send(.speechPlanned(at: 15, text: "Ring the plumber"))
        x.final("Ring@14.8-15.6", at: 16)
        x.run(to: 16.1); x.send(.speechBegan(at: 16.1, text: "Ring the plumber"))
        x.final("the@15.6-15.7 plumber@15.7-16.2", at: 16.8); x.run(to: 17); x.send(.speechEnded(at: 17)); x.run(to: 30)
        #expect(x.submits.isEmpty)
    }

    @Test func aPlannedLineThatNeverSoundsLeavesTheWindowOpen() {
        var x = waiting()
        x.run(to: 14.5); x.send(.speechPlanned(at: 14.5, text: "Ring the plumber")); x.run(to: 15); x.send(.speechEnded(at: 15)); x.run(to: 16)
        #expect(x.s.state == .followUp)
        x.final("yes@16.5-16.9", at: 18); x.run(to: 20); #expect(x.submits == ["yes"])
    }

    /// The name was called, nothing was asked yet, and a reminder begins.
    @Test func afterTheNameAloneItsOwnWordsAreNoRequest() {
        for word in ["Delete", "Stop", "Bring"] {
            var x = Script()
            x.final("Jarvis.@1-1.7", at: 2.5)
            x.run(to: 4); x.send(.speechPlanned(at: 4, text: "\(word) the plumber")); x.send(.speechBegan(at: 4.1, text: "\(word) the plumber"))
            x.final("\(word)@3.6-4.4 the@4.4-4.5 plumber@4.5-5", at: 5.4); x.run(to: 5.5); x.send(.speechEnded(at: 5.5)); x.run(to: 20)
            #expect(x.submits.isEmpty, "\(word)"); #expect(x.count(.stopSpeaking) == 0)
        }
    }

    /// "Delete ..." of the user and "Ring" of Jarvis must not become one order.
    @Test func aRequestThatRunsIntoItsOwnVoiceIsDropped() {
        var x = Script()
        x.final("Jarvis,@1.3-2 delete@2-2.4", at: 2.5)
        x.run(to: 2.6); x.send(.speechBegan(at: 2.6, text: "Ring the plumber"))
        x.final("Ring@2.3-2.9 the@2.9-3", at: 3.1); x.run(to: 4); x.send(.speechEnded(at: 4)); x.run(to: 10)
        #expect(x.submits.isEmpty); #expect(x.count(.cue(.dismissed)) == 1)
    }

    @Test func stopWithTheNameStillWorksWhenALineBegins() {
        var x = Script(); x.send(.approvalLive(true))
        x.final("Jarvis,@1-1.7 stop.@1.7-2.8", at: 2.4)
        x.run(to: 2.6); x.send(.speechBegan(at: 2.6, text: "Ring the plumber")); x.run(to: 5)
        #expect(x.submits == ["stop."]); #expect(x.count(.stopSpeaking) == 1)
    }

    /// Finished only after the line began: it may be a misheard word of its own, so it answers nothing. The line is silenced all the same.
    @Test func aStopThatCannotBeProvenOnlySilences() {
        var x = Script(); x.send(.approvalLive(true))
        x.final("Jarvis.@1-1.7", at: 2.4); x.run(to: 2.6); x.send(.speechBegan(at: 2.6, text: "Shop for milk"))
        x.final("Stop@2.3-2.9", at: 3.2); x.run(to: 5)
        #expect(x.submits.isEmpty); #expect(x.count(.stopSpeaking) == 1)
    }

    /// What was finished before the line began is the user's, also when its last word is stretched into the line.
    @Test func aFinishedRequestIsKeptWhenALineBegins() {
        var x = Script()
        x.final("Jarvis,@1-1.7 call@1.7-2 Asha@2-3.2", at: 2.5); x.send(.speechPlanned(at: 2.6, text: "Call Asha")); x.run(to: 6)
        #expect(x.submits == ["call Asha"])
    }

    /// A line that is about to sound is stopped by the talk key too, and the key's words count.
    @Test func theTalkKeyWorksOverAPlannedLine() {
        var x = waiting()
        x.send(.speechPlanned(at: 14, text: "Ring the plumber")); x.run(to: 14.2); x.send(.hotkeyDown)
        #expect(x.count(.stopSpeaking) == 1)
        x.send(.speechEnded(at: 14.3)); x.run(to: 16); x.send(.hotkeyUp); x.final("yes@15-15.4", at: 16.5); x.run(to: 18)
        #expect(x.submits == ["yes"]); #expect(x.triggers == [.hotkey])
    }

    /// Its own word that sounds like the name wakes nothing.
    @Test func itsFirstWordIsNoWake() {
        var x = Script()
        x.run(to: 5); x.send(.speechBegan(at: 5, text: "Service the car")); x.run(to: 6); x.send(.speechEnded(at: 6))
        x.final("Jarvis@4.5-5.4 the@5.4-5.5 car@5.5-6", at: 6.5); x.run(to: 8)
        #expect(!x.states.contains(.attending))
        x.final("delete@8-8.3 everything@8.3-8.8", at: 9.5); x.run(to: 12); #expect(x.submits.isEmpty)
    }

    @Test func theLastWordsOfAReminderAreNoAnswer() {
        var x = waiting()
        x.say("Ring the plumber", from: 15, to: 16)
        x.final("plumber@17-17.4", at: 18); x.run(to: 20)
        #expect(x.submits.isEmpty); #expect(x.s.state == .followUp)
        var y = waiting(); y.final("the@14-14.2 plumber@14.2-14.6", at: 15.5); y.run(to: 17); #expect(y.submits == ["the plumber"])
    }

    /// What reaches the microphone from a loudspeaker later than it reports, after `line` ended at 13.
    private func late(_ line: String, _ heard: [String], from start: Double = 13.7) -> [String] {
        var x = Script(); x.send(.approvalLive(true)); x.say(line, from: 10, to: 13)
        x.final(heard.enumerated().map { i, w in "\(w)@\(start + Double(i) * 0.3)-\(start + Double(i + 1) * 0.3)" }.joined(separator: " "), at: start + Double(heard.count) * 0.3 + 0.8)
        x.run(to: x.now + 4); return x.submits
    }
    static let titles = ["Guess the invoice total", "Press the invoice button", "Chess club fee", "Delete that file", "Say yes to Raj", "Tell Raj yes, delete the old file", "Yes Bank card", "Get it done", "Send it"]

    @Test func theOwnersYesInWordsOfTheReadBackCounts() {
        // More than one word with a yes in it counts from 2.5 s after the line; a plain yes and a no count at once.
        for (s, from) in [("Yes, delete it.", 15.6), ("yes delete it please", 15.6), ("yes please", 15.6), ("no don't delete it", 14.5), ("don't remove that", 14.5), ("delete my milk reminder", 14.5), ("take me to the hospital right now", 13.7), ("yes", 13.7), ("Yes.", 14.5), ("done", 14.5)] {
            #expect(late("Shall I delete \"Send the test invoice\"?", s.split(separator: " ").map(String.init), from: from) == [s])
        }
    }
    /// Two misheard words get past any count of common words: "I delete 'Edit" heard as "yes delete it". So the time decides.
    @Test func aLateEchoWithTwoMisheardWordsAnswersNothing() {
        for s in ["yes delete it", "Yes, delete it.", "yes please", "okay delete it", "delete it yes", "sure do that", "go ahead", "do it", "that's right", "haan kar do", "it is done", "confirm the invoice",
                  "delete it", "delete that", "please delete it", "remove it", "get rid of it", "take it out", "it can go", "go on delete it", "right delete", "that's it", "that's the one", "that is right", "bang on", "spot on",
                  "remove the task", "trash the entry", "go on", "tell me", "handled it", "delete that no 5", "yes,delete it"] {
            for from in [13.7, 14.5, 15.4] {
                #expect(late("Shall I delete \"Edit the invoice\"?", s.split(separator: " ").map(String.init), from: from).isEmpty, "\(s) at \(from)")
            }
        }
    }
    /// Words of a crisis hold "okay" and "do it" too. They get out at once, with the window open and with the key.
    @Test func anUrgentSentenceIsNeverHeldBack() {
        for urgent in [true, false] { for key in [true, false] { for from in [13.7, 14.4] {
            var x = Script(); x.s.isUrgent = { _ in urgent }; x.send(.approvalLive(true)); x.say("Shall I delete \"Edit the invoice\"?", from: 10, to: 13)
            if key { x.run(to: 13.5); x.send(.hotkeyDown); x.run(to: 16); x.send(.hotkeyUp) }
            let w = "okay I took all the pills".split(separator: " ").enumerated().map { i, w in "\(w)@\(from + Double(i) * 0.3)-\(from + 0.3 + Double(i) * 0.3)" }.joined(separator: " ")
            x.final(w, at: 16.5); x.run(to: 20); #expect(x.submits.isEmpty == !urgent, "\(urgent) \(key) \(from)")
        } } }
    }
    /// With the talk key the same words count as soon as the key cut the line off, but not when the line had ended by itself.
    @Test func theTalkKeyDoesNotLetALateYesThrough() {
        for (cut, from, counts) in [(false, 14.0, false), (false, 15.2, false), (false, 15.7, true), (true, 13.3, false), (true, 13.8, true)] {
            var x = Script(); x.send(.approvalLive(true)); x.run(to: 10); x.send(.speechBegan(at: 10, text: "Shall I delete \"Edit the invoice\"?"))
            if cut { x.run(to: 13); x.send(.hotkeyDown); x.send(.speechEnded(at: 13)) } else { x.run(to: 13); x.send(.speechEnded(at: 13)); x.run(to: 13.2); x.send(.hotkeyDown) }
            x.run(to: 16.5); x.send(.hotkeyUp); x.final("yes@\(from)-\(from + 0.3) delete@\(from + 0.3)-\(from + 0.6) it@\(from + 0.6)-\(from + 0.8)", at: 17); x.run(to: 20)
            #expect(x.submits == (counts ? ["yes delete it"] : []), "\(cut) \(from)")
        }
    }
    /// The first words of the echo fell into the line itself. What is left of them is no plain yes.
    @Test func theLastWordOfAnEchoIsNoPlainYes() {
        for heard in ["delete@13-13.3 it@13.3-13.7 yes@13.7-14", "Shall@12-12.3 I@12.3-12.6 delete@12.8-13.5 yes@13.6-14"] {
            var x = Script(); x.send(.approvalLive(true)); x.say("Shall I delete \"Edit the invoice\"?", from: 10, to: 13)
            x.final(heard, at: 14.8); x.run(to: 18); #expect(x.submits.isEmpty, "\(heard)"); #expect(x.s.state == .followUp, "the owner can still answer")
            x.final("yes@18.5-18.9", at: 19.6); x.run(to: 21); #expect(x.submits == ["yes"])
        }
        var x = Script(); x.send(.approvalLive(true)); x.say("Shall I delete \"Edit the invoice\"?", from: 10, to: 13)
        x.final("the@12.4-12.6 invoice@12.6-13 yes@14-14.4", at: 15.2); x.run(to: 18); #expect(x.submits == ["yes"], "after a pause it is the owner's")
    }
    /// One misheard word is enough to turn a name into a yes: "Guess the invoice" into "yes the invoice".
    @Test(arguments: titles) func aReadBackWithOneWordHeardAsYesAnswersNothing(_ title: String) {
        let line = "Shall I delete \"\(title)\"?", w = line.split(separator: " ").map(String.init)
        for from in w.indices { for to in w.indices where to - from >= 2 { for wrong in from...to {
            var heard = Array(w[from...to]); #expect(late(line, heard).isEmpty, "\(heard)")
            heard[wrong - from] = "yes"; #expect(late(line, heard).isEmpty, "\(heard)")
        } } }
    }
    /// A name with "yes" or "done" in it, read out while a question waits.
    @Test func aYesOutOfANameIsNoAnswer() {
        for (line, word) in [("Say yes to Raj", "yes"), ("Shall I delete \"Say yes to Raj\"?", "yes"), ("Tell Asha it is done or not", "done"), ("Say it is finished", "finished")] {
            #expect(late(line, [word]).isEmpty, "\(line)"); #expect(late(line, [word], from: 15.8) == [word], "later it is the owner's")
        }
        #expect(late("Turn it off. Yes or no?", ["yes"]) == ["yes"], "that word was asked for")
        for l in ["Already sent it? Say done.", "Is \"Call the bank\" done?"] { #expect(late(l, ["done"]) == ["done"], "so was that one") }
    }

    /// A loudspeaker that plays later (AirPlay, Bluetooth).
    @Test func aSlowLoudspeakerMovesTheEnd() {
        for delay in [0.0, 2.0] {
            var x = Script(); x.send(.setOutputDelay(delay)); x.say("Delete it. Yes or no?", from: 10, to: 12)
            x.final("no@13.2-13.6", at: 14); x.run(to: 16)
            #expect(x.submits.isEmpty == (delay > 0))
        }
    }

    /// Whole echo, or only its beginning (what an echo canceller leaves), with every plausible error of the times: nothing gets out.
    @Test func noTimingLetsItsOwnVoiceThrough() {
        var g = SystemRandomNumberGenerator()
        let lines = ["Ring the plumber", "Yes", "Stop the car insurance", "Delete the old files", "Cancel the gym", "Approve the invoice", "Never mind the gap", "Listen, call Asha"]
        for _ in 0..<2000 {
            var x = waiting()
            let line = lines.randomElement(using: &g)!, words = line.split(separator: " ")
            let planned = 14.5, sound = planned + Double.random(in: 0.05...1.5, using: &g), reported = sound + Double.random(in: 0...1, using: &g)
            let end = sound + Double(words.count) * 0.4, heardEnd = max(end, reported) + 0.05
            let early = Double.random(in: 0...2, using: &g), only = Bool.random(using: &g) ? 1 : words.count
            let text = words.prefix(only).enumerated().map { i, w in "\(w)@\(sound + Double(i) * 0.4 - (i == 0 ? early : 0))-\(sound + Double(i + 1) * 0.4)" }.joined(separator: " ")
            var events: [(Double, (inout Script) -> Void)] = [
                (planned, { $0.send(.speechPlanned(at: planned, text: line)) }), (reported, { $0.send(.speechBegan(at: reported, text: line)) }),
                (heardEnd, { $0.send(.speechEnded(at: heardEnd)) }),
            ]
            let arrives = sound + Double(only) * 0.4 + Double.random(in: 0.05...2, using: &g)
            events.append((arrives, { $0.final(text, at: arrives) }))
            for (t, f) in events.sorted(by: { $0.0 < $1.0 }) { x.run(to: t); f(&x) }
            x.run(to: 30)
            #expect(x.submits.isEmpty, "\(line): \(text)"); #expect(x.count(.stopSpeaking) == 0); #expect(x.announcements.isEmpty)
        }
    }
}
