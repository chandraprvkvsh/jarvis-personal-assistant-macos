import Foundation
import Testing
@testable import KitVoice

/// "Jarvis, call an ambulance" while a reminder begins. Whatever the times say, such a sentence gets out; Jarvis' own words still do not.
@Suite struct UrgentOverLineTests {
    static let cues = ["ambulance", "collapsed", "chest hurts", "all the pills"]
    private func script() -> Script {
        var x = Script(); x.s.isUrgent = { t in Self.cues.contains { t.lowercased().contains($0) } }; return x
    }
    private func words(_ s: String, from: Double, step: Double = 0.35) -> String {
        s.split(separator: " ").enumerated().map { i, w in "\(w)@\(from + Double(i) * step)-\(from + Double(i + 1) * step)" }.joined(separator: " ")
    }

    /// The line begins at every moment before, inside and after the sentence, planned or not, with and without headphones.
    @Test func aLineAtAnyMomentDropsNoEmergency() {
        for line in ["Ring the plumber", "Call Asha", "Your next meeting is in ten minutes"] { for planned in [true, false] { for phones in [true, false] {
            for tenth in stride(from: 5, through: 45, by: 1) {
                let at = Double(tenth) / 10, arrives = 3.9
                var x = script(); x.send(.setHeadphones(phones))
                func begin() { x.run(to: at); if planned { x.send(.speechPlanned(at: at, text: line)) }; x.send(.speechBegan(at: at, text: line)) }
                if at < arrives { begin() }
                x.final(words("Jarvis, call an ambulance", from: 2), at: arrives)
                if at >= arrives { begin() }
                x.run(to: max(at, arrives) + 2); x.send(.speechEnded(at: x.now)); x.run(to: 14)
                #expect(x.submits.count == 1 && x.submits[0].contains("ambulance"), "\(line) at \(at) planned \(planned) phones \(phones): \(x.submits)")
                #expect(x.triggers == [.wakeWord])
            }
        } } }
    }
    /// The recogniser finishes the sentence in two results, cut anywhere, and the line begins in between.
    @Test func cutInTwoItStillGetsOut() {
        let all = ["Jarvis,@1-1.6", "call@1.7-2", "an@2-2.2", "ambulance@2.2-2.9"]
        for cut in 1...3 { for at in [1.5, 1.8, 2.1, 2.4] { for second in [3.2, 4.2, 5.0] {
            var x = script(); x.run(to: at); x.send(.speechBegan(at: at, text: "Ring the plumber"))
            x.final(all[..<cut].joined(separator: " "), at: 2.5); x.final(all[cut...].joined(separator: " "), at: second)
            x.run(to: 6); x.send(.speechEnded(at: 6)); x.run(to: 14)
            #expect(x.submits.count == 1 && x.submits[0].contains("ambulance"), "cut \(cut) at \(at) second \(second): \(x.submits)")
        } } }
    }
    /// The recogniser mixes the line into the sentence. Its words are left out where they are known.
    @Test func mixedWithTheLineItGetsOutAndTheLineIsSilenced() {
        var x = script(); x.run(to: 1.9); x.send(.speechBegan(at: 1.9, text: "Ring the plumber"))
        x.final("Jarvis,@1-1.6 call@1.6-1.9 Ring@1.9-2.1 an@2.1-2.2 the@2.2-2.3 ambulance@2.3-2.9 plumber@2.9-3.2", at: 3.4); x.run(to: 8)
        #expect(x.submits == ["call an ambulance"]); #expect(x.count(.stopSpeaking) == 1)
    }
    /// Words of the line in front of the name leave no pause before it.
    @Test func saidRightInTheMiddleOfALine() {
        var x = script(); x.run(to: 1); x.send(.speechBegan(at: 1, text: "Ring the plumber before you leave the house"))
        x.final("Ring@1-1.3 the@1.3-1.4 bummer@1.4-1.8 Jarvis@1.8-2.2 my@2.2-2.4 father@2.4-2.7 collapsed@2.7-3.2", at: 3.6); x.run(to: 8)
        #expect(x.submits == ["my father collapsed"])
    }
    /// An answer is awaited, so no name is needed, also over the end of the question.
    @Test func withoutTheNameWhileAnAnswerIsAwaited() {
        for from in [10.5, 11.5, 12.1, 12.8] {
            var x = script(); x.send(.approvalLive(true)); x.say("Which one, the plumber or the bank?", from: 10, to: 12)
            x.final(words("my chest hurts badly", from: from), at: 14.4); x.run(to: 18)
            #expect(x.submits == ["my chest hurts badly"], "\(from)")
        }
    }
    @Test func withTheTalkKeyOverALine() {
        var x = script(); x.run(to: 2); x.send(.hotkeyDown)
        x.run(to: 2.9); x.send(.speechBegan(at: 2.9, text: "Ring the plumber")); x.run(to: 4); x.send(.hotkeyUp)
        x.final(words("call an ambulance", from: 2.2), at: 4.4); x.run(to: 8)
        #expect(x.submits.count == 1 && x.submits[0].contains("ambulance"), "\(x.submits)")
    }

    // MARK: its own voice

    /// Lines that hold such words themselves, whole or cut anywhere, with one word misheard, with every state that listens.
    @Test func itsOwnLineNeverActs() {
        for line in ["Call the ambulance company about the bill", "Ask whether Dad collapsed the tent", "Did you take all the pills today?", "Call 112 now for an ambulance", "Call Amber Lance about lunch", "Shall I book the table?"] {
            let w = line.split(separator: " ").map(String.init)
            for asked in [true, false] { for named in [true, false] { for from in w.indices { for to in w.indices where to - from >= 1 { for wrong in [nil] + (from...to).map(Optional.some) { for bad in wrong == nil ? [""] : ["bring", "ambulance", "collapsed"] {
                var x = script(); x.send(.approvalLive(asked))
                if named { x.final("Jarvis.@8-8.6", at: 9.3) }
                x.run(to: 10); x.send(.speechBegan(at: 10, text: line))
                var heard = Array(w[from...to]); if let wrong { heard[wrong - from] = bad }
                // The first word is stretched back over the silence before it.
                let t = heard.enumerated().map { i, h in "\(h)@\(10 + Double(from + i) * 0.3 - (i == 0 ? 0.6 : 0))-\(10.3 + Double(from + i) * 0.3)" }.joined(separator: " ")
                x.final(t, at: 13); x.run(to: 13.2); x.send(.speechEnded(at: 13.2)); x.run(to: 30)
                #expect(x.submits.isEmpty, "\(line) asked \(asked) named \(named): \(heard) gave \(x.submits)"); #expect(x.count(.stopSpeaking) == 0)
            } } } } } }
        }
    }
    /// Nobody called Jarvis and nothing was asked: talk in the room over a line goes nowhere, as before.
    @Test func talkInTheRoomOverALineIsStillLeftAlone() {
        var x = script(); x.run(to: 2); x.send(.speechBegan(at: 2, text: "Ring the plumber"))
        x.final(words("they called an ambulance yesterday", from: 2.2), at: 4.4); x.run(to: 5); x.send(.speechEnded(at: 5)); x.run(to: 12)
        #expect(x.submits.isEmpty)
    }
    /// Anything that is no emergency is dropped exactly as before.
    @Test func anOrdinaryRequestIsStillDropped() {
        for tenth in 12...26 {
            var x = script(); let at = Double(tenth) / 10
            x.run(to: at); x.send(.speechBegan(at: at, text: "Ring the plumber"))
            x.final("Jarvis,@1-1.6 delete@1.6-2 the@2-2.2 invoice@2.2-2.9", at: 3.3); x.run(to: 4); x.send(.speechEnded(at: 4)); x.run(to: 10)
            #expect(x.submits.isEmpty, "\(at)")
        }
    }
    @Test func mutedStaysMuted() {
        var x = script(); x.send(.setMuted(true)); x.send(.speechBegan(at: 0.5, text: "Ring the plumber")); x.final(words("Jarvis, call an ambulance", from: 1), at: 3); x.run(to: 6)
        #expect(x.submits.isEmpty)
    }

    // MARK: found by the review

    /// Talk of the room just before a line does not make the line the user's.
    @Test func roomWordsInFrontOfAMisheardLine() {
        for heard in ["Bid you take all the pills today", "you take all the pills today"] {
            var x = script(); x.send(.approvalLive(true)); x.run(to: 10); x.send(.speechBegan(at: 10, text: "Did you take all the pills today?"))
            x.final("um@8.8-9.1 so@9.1-9.4 " + words(heard, from: 10, step: 0.3), at: 13); x.send(.speechEnded(at: 13)); x.run(to: 20)
            #expect(x.submits.isEmpty, "\(x.submits)")
        }
    }
    /// The name inside other talk calls nobody, over a line as in a quiet room.
    @Test func talkAboutJarvisCallsNobody() {
        for from in [2.2, 5.5] {
            var x = script(); x.run(to: 2); x.send(.speechBegan(at: 2, text: "Ring the plumber")); if from > 5 { x.run(to: 5); x.send(.speechEnded(at: 5)) }
            x.final(words("I told Jarvis my neighbour collapsed", from: from), at: from + 2.5); x.run(to: 9); x.send(.speechEnded(at: 9)); x.run(to: 16)
            #expect(x.submits.isEmpty, "\(from): \(x.submits)"); #expect(x.count(.stopSpeaking) == 0)
        }
    }
    /// Later talk is not joined to a request that was dropped.
    @Test func aDroppedRequestDoesNotLeakIntoLaterTalk() {
        for mute in [true, false] { for from in [4.0, 8.0] {
            var x = script(); x.final("Jarvis,@1-1.6", at: 1.8); x.run(to: 2); x.send(.speechBegan(at: 2, text: "Ring the plumber")); x.final("delete@1.75-2.4", at: 2.6)
            if mute { x.run(to: 3.7); x.send(.setMuted(true)); x.send(.setMuted(false)) }
            x.final(words("they called an ambulance yesterday", from: from), at: from + 2); x.run(to: 11); x.send(.speechEnded(at: 11)); x.run(to: 18)
            #expect(x.submits.isEmpty, "\(mute) \(from): \(x.submits)")
        } }
    }
    @Test func inAQuietRoomTheWordsStayAsTheyWere() {
        var x = script(); x.final(words("Hey Jarvis, call an ambulance", from: 2), at: 4.2); x.run(to: 8); #expect(x.submits == ["call an ambulance"])
        var y = script(); y.run(to: 2.4); y.send(.speechBegan(at: 2.4, text: "Ring the plumber")); y.final(words("Hey Jarvis, call an ambulance", from: 2), at: 4.2); y.run(to: 8); #expect(y.submits == ["call an ambulance"])
    }
    /// The user uses words of the question.
    @Test func inWordsOfTheLine() {
        for tenth in 5...35 {
            let at = Double(tenth) / 10
            var x = script(); x.run(to: at); x.send(.speechBegan(at: at, text: "Have you taken all the pills?")); x.final(words("Jarvis, I took all the pills", from: 1), at: 3.9); x.run(to: 5); x.send(.speechEnded(at: 5)); x.run(to: 12)
            #expect(x.submits.count == 1 && x.submits[0].contains("all the pills"), "\(at): \(x.submits)")
        }
    }
}
