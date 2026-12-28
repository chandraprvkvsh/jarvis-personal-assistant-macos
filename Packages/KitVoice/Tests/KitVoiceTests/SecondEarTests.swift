import Foundation
import Testing
@testable import KitVoice

@Suite struct VoiceActivityTests {
    private func feed(_ v: inout VoiceActivity, _ level: Double, from a: Int, to b: Int) { for i in a..<b { v.level(level, endingAt: Double(i + 1) / 10) } }

    @Test func findsSpeechInQuietAndTheStartOfIt() {
        var v = VoiceActivity()
        feed(&v, 0.0005, from: 0, to: 20)
        #expect(v.lastSpeechAt == nil)
        feed(&v, 0.07, from: 20, to: 30)
        #expect(v.onsetAt == 2.0); #expect(v.lastSpeechAt == 3.0)
        feed(&v, 0.0005, from: 30, to: 33); feed(&v, 0.07, from: 33, to: 35)
        #expect(v.onsetAt == 2.0, "0.3 s is not a pause")
        feed(&v, 0.0005, from: 35, to: 40); feed(&v, 0.07, from: 40, to: 41)
        #expect(abs((v.onsetAt ?? 0) - 4.0) < 0.001)
    }

    @Test func steadyNoiseIsNotSpeechButSpeechOnTopOfItIs() {
        var v = VoiceActivity()
        feed(&v, 0.022, from: 0, to: 100)
        #expect(v.lastSpeechAt == nil)
        feed(&v, 0.074, from: 100, to: 101)
        #expect(v.lastSpeechAt == 10.1)
    }

    @Test func buffersOfAnySizeGiveTheSameWindows() {
        let audio = (0..<16_000).map { Int16($0 < 8_000 ? 0 : (($0 % 2 == 0) ? 3_000 : -3_000)) }
        for size in [160, 1_000, 1_600, 4_800] {
            var v = VoiceActivity(), at = 0
            while at < audio.count {
                let n = min(size, audio.count - at)
                _ = audio[at..<(at + n)].withUnsafeBufferPointer { v.feed($0, rate: 16_000, endingAt: Double(at + n) / 16_000) }
                at += n
            }
            #expect(abs((v.onsetAt ?? 0) - 0.5) < 0.001, "\(size)")
            #expect(abs((v.lastSpeechAt ?? 0) - 1.0) < 0.001, "\(size)")
        }
    }

    @Test func badNumbersAreIgnored() {
        var v = VoiceActivity()
        v.level(.nan, endingAt: 1); v.level(1, endingAt: .infinity)
        #expect(v.lastSpeechAt == nil)
    }
}

@Suite struct WakeEarTests {
    /// Text growing word by word; each result covers the audio up to 0.2 s before it arrives.
    private func hear(_ e: inout WakeEar, _ text: String, at t: Double, onset: Double?, start: Double = 0) -> WakeEarHit? {
        e.heard(.volatile(text, start: start, end: t - 0.2, receivedAt: t), onsetAt: onset)
    }

    @Test func theFirstWordOfSpeechIsAHitAndTheRestIsTheCommand() throws {
        var e = WakeEar()
        _ = hear(&e, "that was all", at: 2, onset: 1)
        let h = try #require(hear(&e, "that was all Jarvis", at: 5.6, onset: 5))
        #expect(h.standing && !h.hasPrefix && h.command == [] && h.onsetAt == 5)
        let more = try #require(hear(&e, "that was all Jarvis what time", at: 6, onset: 5))
        #expect(more.at == h.at); #expect(more.command == ["what", "time"])
        #expect(hear(&e, "that was all Jarvis what time", at: 6.1, onset: 5) == nil, "nothing new")
    }

    @Test func prefixesCount() throws {
        for p in ["Hey", "OK", "they"] {
            var e = WakeEar()
            _ = hear(&e, "x", at: 3, onset: 2.5); _ = hear(&e, "x \(p)", at: 5.4, onset: 5)
            #expect(try #require(hear(&e, "x \(p) Jarvis", at: 5.7, onset: 5), "\(p)").hasPrefix)
        }
    }

    @Test func theNameInsideASentenceIsNoHit() {
        var e = WakeEar()
        for (i, t) in ["I", "I told", "I told Jarvis", "I told Jarvis yesterday"].enumerated() { #expect(hear(&e, t, at: 5.3 + Double(i) * 0.3, onset: 5) == nil) }
        var late = WakeEar()
        #expect(hear(&late, "Jarvis", at: 8, onset: 5) == nil, "speech began three seconds ago")
        var deaf = WakeEar()
        #expect(hear(&deaf, "Jarvis", at: 5.5, onset: nil) == nil, "no speech in the audio")
    }

    @Test func aWordThatGrowsKeepsItsTimeAndFiresOnce() {
        var e = WakeEar()
        #expect(hear(&e, "ja", at: 5.4, onset: 5) == nil)
        #expect(hear(&e, "Jarvis", at: 5.6, onset: 5) != nil)
        #expect(hear(&e, "Jarvis.", at: 5.7, onset: 5) == nil)
    }

    @Test func aChangeOfMindIsReported() throws {
        var e = WakeEar()
        _ = hear(&e, "Jarvis", at: 5.5, onset: 5)
        #expect(try #require(hear(&e, "Java was updated", at: 6, onset: 5)).standing == false)
        #expect(try #require(hear(&e, "Jarvis was updated", at: 6.3, onset: 5)).standing)
        var f = WakeEar()
        _ = hear(&f, "Jarvis", at: 5.5, onset: 5)
        #expect(try #require(hear(&f, "why does Jarvis keep", at: 6, onset: 5)).standing == false)
        var g = WakeEar()
        _ = hear(&g, "Jarvis Jarvis", at: 5.5, onset: 5)
        #expect(try #require(hear(&g, "hey Jarvis tell", at: 6, onset: 5)).standing)
    }

    @Test func aFreshTextMakesTheCommandUnknown() throws {
        var e = WakeEar()
        _ = hear(&e, "Jarvis what", at: 5.5, onset: 5)
        let h = try #require(hear(&e, "time is it", at: 6, onset: 5, start: 5.3))
        #expect(h.command == nil && h.standing)
        #expect(hear(&e, "time is it now", at: 6.2, onset: 5, start: 5.3) == nil)
    }

    /// Several results at once, the older ones about earlier audio.
    @Test func wordsAboutEarlierAudioDoNotCountAsThisSentence() {
        var e = WakeEar()
        #expect(e.heard(.volatile("keep doing that", start: 0, end: 3, receivedAt: 6.5), onsetAt: 5) == nil)
        #expect(e.heard(.volatile("keep doing that Jarvis", start: 0, end: 5.6, receivedAt: 6.5), onsetAt: 5) != nil)
    }

    @Test func finalsAndDeniedNamesDoNothing() {
        var e = WakeEar()
        #expect(e.heard(HeardResult(tokens: [HeardToken("Jarvis", start: 5, end: 5.5)], isFinal: true, start: 5, end: 5.5, receivedAt: 5.7), onsetAt: 5) == nil)
        #expect(hear(&e, "Travis", at: 5.6, onset: 5) == nil)
    }
}

@Suite struct RescuedWakeTests {
    private func hit(_ command: [String]? = [], standing: Bool = true, prefix: Bool = false) -> WakeEarHit {
        WakeEarHit(at: 1.8, onsetAt: 1, audioEnd: 1.6, hasPrefix: prefix, command: command, standing: standing)
    }
    private func woken(_ config: WakeConfig = WakeConfig(), prefix: Bool = false) -> Script {
        var x = Script(config)
        x.run(to: 1.8); x.send(.earHeard(hit(prefix: prefix)))
        return x
    }

    @Test func theEarOpensTheTurnAndTheFirstRecogniserConfirmsIt() {
        var x = woken()
        #expect(x.s.state == .attending); #expect(x.submits.isEmpty)
        x.final("Jarvis,@1-1.5 call@1.6-1.8 Asha@1.8-2.2", at: 3); x.run(to: 4)
        #expect(x.submits == ["call Asha"]); #expect(x.s.rescuedRequests == 0)
    }

    @Test func aMisheardNameIsRescuedWithTheEarsWords() {
        var x = woken()
        x.run(to: 2.4); x.send(.earHeard(hit(["call", "Asha"])))
        x.final("Jeremy,@1-1.5 fall@1.6-1.8 ashore@1.8-2.2", at: 3); x.run(to: 4)
        #expect(x.submits == ["call Asha"]); #expect(x.triggers == [.wakeWord]); #expect(x.s.rescuedRequests == 1)
        #expect(x.effects.contains(.submit(text: "call Asha", startedAt: 1, trigger: .wakeWord)))
    }

    @Test func withoutTheEarsWordsTheFirstRecognisersAreUsed() {
        for command in [nil, []] as [[String]?] {
            var x = woken()
            x.run(to: 2.4); x.send(.earHeard(hit(command)))
            x.final("Job@1-1.3 is@1.3-1.5 call@1.6-1.8 Asha@1.8-2.2", at: 3); x.run(to: 4)
            #expect(x.submits == ["call Asha"])
        }
    }

    @Test func nothingIsSubmittedOnTheEarAlone() {
        var x = woken()
        x.send(.earHeard(hit(["delete", "everything"]))); x.run(to: 30)
        #expect(x.submits.isEmpty); #expect(x.s.state == .armed)
    }

    @Test func aFinalAboutEarlierSpeechDecidesNothing() {
        var x = woken()
        x.final("bye@0.2-0.5", at: 2)
        #expect(x.s.state == .attending)
        x.final("John,@1-1.5 stop@1.6-2", at: 3); x.run(to: 4)
        #expect(x.count(.cue(.dismissed)) == 1); #expect(x.s.state == .armed)
    }

    @Test func vetoes() {
        let sentences = [
            "Why@1-1.2 does@1.2-1.4 Jarvis@1.4-1.8 keep@1.8-2",      // the name further in
            "Java's@1-1.5 fine,@1.5-1.8 stop@1.9-2.2", "JavaSlow@1-1.7 stop@1.9-2.2", "Jarwick's@1-1.5 art@1.5-1.8", "Hey@0.9-1 Jarvik@1-1.5 stop@1.6-2", "Travis@1-1.5 stop@1.6-2",
        ]
        for s in sentences {
            var x = woken()
            x.send(.earHeard(hit(["stop", "now"])))
            x.final(s, at: 3); x.run(to: 12)
            #expect(x.submits.isEmpty, "\(s)"); #expect(!x.effects.contains { if case .cue = $0 { return true } else { return false } }, "\(s)")
        }
    }

    @Test func aSentenceThatBeganWellBeforeTheNameIsAVeto() {
        var x = Script()
        x.run(to: 2.8); x.send(.earHeard(WakeEarHit(at: 2.8, onsetAt: 1, audioEnd: 2.6, hasPrefix: false, command: ["cancel", "it"])))
        x.final("We@1-1.2 can@1.2-1.4 fail@1.8-2.1 job@2.2-2.5 cancel@2.6-2.9 it@2.9-3", at: 4); x.run(to: 6)
        #expect(x.submits.isEmpty); #expect(x.s.state == .armed)
    }

    @Test func aWordTheRecogniserReallyWritesForTheNameIsNoVeto() {
        for w in ["Jarring", "Charles,", "Job", "Jeremy,", "John,", "Jorbus"] {
            var x = woken()
            x.final("\(w)@1-1.5 call@1.6-1.8 Asha@1.8-2.2", at: 3); x.run(to: 4)
            #expect(x.submits == ["call Asha"], "\(w)")
        }
    }

    @Test func theEarMayTakeItBackBeforeAndAfterTheFinal() {
        var x = woken()
        x.run(to: 2); x.send(.earHeard(hit(["was", "updated"], standing: false)))
        x.final("John@1-1.5 was@1.6-1.8 updated@1.8-2.2", at: 3); x.run(to: 5)
        #expect(x.submits.isEmpty); #expect(x.s.state == .armed)
        var y = woken()
        y.final("John@1-1.5 was@1.6-1.8 updated@1.8-2.2", at: 2.4); y.send(.earHeard(hit(["was"], standing: false))); y.run(to: 5)
        #expect(y.submits.isEmpty); #expect(y.s.state == .armed)
        y.send(.earHeard(hit(["was"]))); y.run(to: 9)
        #expect(y.s.state == .armed, "news about an old hit opens nothing")
    }

    @Test func aTurnThatWaitsForARequestDoesNotSwallowTheNextCall() {
        var x = woken()
        x.final("John@1-1.5", at: 2.4)
        x.run(to: 5.7); x.send(.earHeard(WakeEarHit(at: 5.7, onsetAt: 5, audioEnd: 5.6, hasPrefix: false)))
        x.final("Jarvis,@5-5.5 call@5.6-5.8 Asha@5.8-6.2", at: 7); x.run(to: 8)
        #expect(x.submits == ["call Asha"]); #expect(x.s.rescuedRequests == 0)
        var y = woken()
        y.final("John@1-1.5", at: 2.4)
        y.run(to: 5.7); y.send(.earHeard(WakeEarHit(at: 5.7, onsetAt: 5, audioEnd: 5.6, hasPrefix: false, command: ["call", "Asha"])))
        y.final("Jeremy,@5-5.5 fall@5.6-5.8 Asha@5.8-6.2", at: 7); y.run(to: 8)
        #expect(y.submits == ["call Asha"])
    }

    @Test func theFirstRecognisersWordsWinWhenTheEarLostSome() {
        var x = woken()
        x.run(to: 2.4); x.send(.earHeard(hit(["read", "reminders"])))
        x.final("Job@1-1.3 is@1.3-1.4 read@1.6-1.8 my@1.8-1.9 overdue@1.9-2.2 reminders@2.2-2.5", at: 3); x.run(to: 5)
        #expect(x.submits == ["read my overdue reminders"])
    }

    @Test func itsOwnVoiceNeverCounts() {
        var x = Script()
        x.say("I called it.", from: 0.5, to: 1.5)
        x.run(to: 1.8); x.send(.earHeard(hit()))
        #expect(x.s.state == .armed)
        var y = woken()
        y.send(.earHeard(hit(["call"])))
        y.send(.speechBegan(at: 1.9, text: "Your alarm."))
        y.send(.earHeard(hit(["call", "your", "alarm"])))
        y.final("John@1-1.5 call@1.6-1.8", at: 3); y.send(.speechEnded(at: 3)); y.run(to: 5)
        #expect(!y.submits.contains { $0.contains("alarm") })
    }

    @Test func onlyAnArmedSessionIsWoken() {
        var x = Script(handsFree: false)
        x.run(to: 1.8); x.send(.earHeard(hit()))
        #expect(x.s.state == .off)
    }

    @Test func vetoedWakesCountInANoisyRoom() {
        var x = Script(), t = 0.0
        for _ in 0..<2 {
            x.run(to: t + 1.8)
            x.send(.earHeard(WakeEarHit(at: t + 1.8, onsetAt: t + 1, audioEnd: t + 1.6, hasPrefix: false)))
            x.final("Java@\(t + 1)-\(t + 1.5) stop@\(t + 1.6)-\(t + 2)", at: t + 3)
            t += 4
        }
        #expect(x.s.answersNeedName)
    }

    @Test func badNumbersAreIgnored() {
        var x = Script()
        x.run(to: 1)
        x.send(.earHeard(WakeEarHit(at: .nan, onsetAt: 1, audioEnd: 1, hasPrefix: false))); x.send(.voice(lastSpeechAt: .infinity))
        #expect(x.s.state == .armed)
    }
}

@Suite struct EndOfTurnHoldTests {
    @Test func speechHoldsTheEndOfATurn() {
        func play(_ voice: Bool) -> Script {
            var x = Script()
            x.run(to: 3)
            if voice { x.send(.voice(lastSpeechAt: 3)) }
            x.final("Jarvis,@1-1.5 add@1.5-1.7 milk@1.7-2", at: 3)
            x.run(to: 3.3); if voice { x.send(.voice(lastSpeechAt: 3.3)) }
            x.final("and@2.7-2.9 eggs@2.9-3.3", at: 3.9); x.run(to: 6)
            return x
        }
        #expect(play(false).submits == ["add milk"])
        #expect(play(true).submits == ["add milk and eggs"])
    }

    @Test func aRoomThatNeverGoesQuietHoldsItOnlySoLong() {
        var x = Script()
        x.final("Jarvis,@1-1.5 ring@1.5-1.7 the@1.7-1.9 bank@1.9-2.1", at: 3)
        for i in 1...30 { x.run(to: 3 + Double(i) / 10); x.send(.voice(lastSpeechAt: x.now)); if !x.submits.isEmpty { break } }
        #expect(x.submits == ["ring the bank"]); #expect(x.now <= 4.6 + 0.1)
    }

    /// Two pauses in one request: the hold of the first one must not use up the second.
    @Test func everyPauseIsHeldAnew() {
        var x = Script()
        func talk(to t: Double) { while x.now + 0.1 <= t + 1e-9 { x.run(to: x.now + 0.1); x.send(.voice(lastSpeechAt: x.now)) } }
        x.run(to: 2.6); talk(to: 3)
        x.final("Jarvis,@1-1.5 remind@1.5-1.8 me@1.8-2", at: 3)                       // speaking again since 2.6
        talk(to: 3.4); x.run(to: 4)
        x.final("to@2.7-2.8 call@2.8-3 Asha@3-3.4", at: 4.1); talk(to: 5)              // and again
        #expect(x.submits.isEmpty)
        x.final("at@4.1-4.3 five@4.3-4.9", at: 5.2); x.run(to: 7)
        #expect(x.submits == ["remind me to call Asha at five"])
    }

    @Test func anAnswerBeingSpokenWhenTheWindowEndsIsHeard() {
        func play(_ words: String, at t: Double, voiceFrom a: Double, to b: Double) -> Script {
            var x = Script()
            x.say("When should I ring Asha?", from: 10, to: 12)                         // the window is 12.6 to 20.6
            x.run(to: a); while x.now < b { x.run(to: x.now + 0.1); x.send(.voice(lastSpeechAt: x.now)) }
            x.final(words, at: t); x.run(to: t + 3)
            return x
        }
        #expect(play("tomorrow@20-20.5 morning@20.5-21", at: 21.8, voiceFrom: 20, to: 21).submits == ["tomorrow morning"])
        #expect(play("tomorrow@21-21.5 morning@21.5-22", at: 22.6, voiceFrom: 20, to: 22).submits.isEmpty)
        #expect(play("Jarvis,@21-21.5 stop@21.5-21.8 the@21.8-22 timer@22-22.3", at: 22.9, voiceFrom: 20, to: 22.3).submits == ["stop the timer"])
    }

    @Test func aRequestBeingSpokenWhenTheBareNameRunsOutIsHeard() {
        var x = Script()
        x.final("Jarvis.@1-1.5", at: 2.5); x.run(to: 9)
        while x.now < 10.2 { x.run(to: x.now + 0.1); x.send(.voice(lastSpeechAt: x.now)) }
        x.final("what@9-9.3 is@9.3-9.6 next@9.6-10.2", at: 11); x.run(to: 13)
        #expect(x.submits == ["what is next"])
    }

    /// The name at 1 s, a request from 7 to 18 s: the 15 s belong to the request.
    @Test func aLateRequestAfterTheBareNameHasItsFullTime() {
        var x = Script()
        x.final("Jarvis.@1-1.5", at: 2.5)
        x.final("remind@7-7.4 me@7.4-7.6", at: 8.2)
        for i in 0..<10 { x.volatile("to pack \(i)", at: 8.3 + Double(i), from: 7.6) }
        x.final("to@8-8.2 pack@8.2-17.5 bags@17.5-18", at: 18.6); x.run(to: 21)
        #expect(x.submits == ["remind me to pack bags"])
    }

    /// The echo of the question's own last word is no refusal by the user.
    @Test func aRefusingWordOfTheQuestionItselfBlocksNoAnswer() {
        var x = Script(); x.say("Shall I delete buy a yoga mat?", from: 10, to: 12)
        x.final("mat@11.7-12 keep@12.7-12.9 the@12.9-13 old@13-13.1 one@13.1-13.3", at: 14); x.run(to: 16)
        #expect(x.submits == ["keep the old one"])
    }
    @Test func aLostDontNeverTurnsAnAnswerAround() {
        func answer(_ words: String) -> Script {
            var x = Script(); x.say("Should I call him?", from: 10, to: 12); x.final(words, at: 14); x.run(to: 16); return x
        }
        let x = answer("Don't@12.3-12.6 call@12.6-12.8 him@12.8-13.1")
        #expect(x.submits.isEmpty); #expect(x.s.state == .followUp)
        #expect(answer("No,@12.3-12.6 call@12.6-12.8 Asha@12.8-13.1").submits == ["call Asha"])
        #expect(answer("Don't@12.7-12.9 ring@12.9-13.1 him@13.1-13.4").submits == ["Don't ring him"])
    }
}
