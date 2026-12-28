import Foundation
import Testing
@testable import KitVoice

/// "Cancel" and "no, that's okay" answer the open question. Only a refusal may get out more easily than before, never a yes.
@Suite struct RefusalTests {
    private static let question = "Shall I delete \"Call Raj\"?"

    /// The talk key cuts `line` off at 12, then `said` is heard from 13 on.
    private func overLine(_ line: String, _ said: [String], waits: Bool, live: Bool = true) -> Script {
        var x = Script(); x.send(.approvalLive(live)); x.send(.questionWaits(waits)); press(&x, line, said, at: 10); return x
    }
    private func press(_ x: inout Script, _ line: String, _ said: [String], at t: Double) {
        x.run(to: t); x.send(.speechBegan(at: t, text: line)); x.run(to: t + 2)
        x.send(.hotkeyDown); x.send(.speechEnded(at: t + 2.1)); x.run(to: t + 5); x.send(.hotkeyUp)
        x.final(words(said, from: t + 3), at: t + 5.5); x.run(to: t + 9)
    }
    private func words(_ w: [String], from t: Double) -> String {
        w.enumerated().map { i, w in "\(w)@\(t + Double(i) * 0.3)-\(t + Double(i + 1) * 0.3)" }.joined(separator: " ")
    }

    @Test(arguments: ["cancel", "Cancel that.", "cancel it", "no cancel that", "never mind", "Nevermind.", "Jarvis, cancel please"])
    func cancelWithTheTalkKeyOverAQuestionAnswersIt(_ said: String) {
        let x = overLine(Self.question, said.split(separator: " ").map(String.init), waits: true)
        // The plain word: "cancel that" would be taken for "take back the last change".
        #expect(x.submits == ["cancel"]); #expect(x.triggers == [.hotkey]); #expect(x.count(.stopSpeaking) == 1)
    }

    @Test func stopOnlySilencesTheQuestion() {
        for said in ["stop", "Stop it.", "stop that", "quiet", "enough"] {
            var x = overLine(Self.question, said.split(separator: " ").map(String.init), waits: true)
            #expect(x.submits.isEmpty, "\(said)")
            press(&x, Self.question, ["cancel"], at: 30); #expect(x.submits == ["cancel"], "the question still waits")
        }
    }

    @Test func cancelWithNoQuestionWaitingSubmitsNothing() {
        for live in [true, false] { for said in [["cancel"], ["cancel", "that"], ["never", "mind"]] {
            #expect(overLine("Ring the plumber", said, waits: false, live: live).submits.isEmpty)
        } }
    }

    @Test func everyAnswerEndsTheQuestion() {
        for (said, sent) in [("cancel", "cancel"), ("no", "no"), ("yes", "yes"), ("the bank", "the bank")] {
            var x = overLine(Self.question, said.split(separator: " ").map(String.init), waits: true)
            #expect(x.submits == [sent]); x.send(.turnFinished)
            press(&x, "Ring the plumber", ["cancel"], at: 30); #expect(x.submits == [sent], "nothing waits any more")
        }
        var x = Script(); x.send(.questionWaits(true)); x.send(.questionWaits(false))
        press(&x, "Ring the plumber", ["cancel"], at: 10); #expect(x.submits.isEmpty)
    }

    /// Whatever is heard, the signal changes nothing but a "cancel" that was only dismissed before.
    @Test func theSignalLetsOutNothingButCancel() {
        var g = SystemRandomNumberGenerator()
        let lines = [Self.question, "Shall I cancel the gym?", "Cancel the gym", "Never mind the gap", "Yes Bank card", "Say confirm, followed by the code: blue fox."]
        let heard = ["yes", "no", "cancel", "stop", "that", "it", "never", "mind", "okay", "delete", "please", "go", "ahead", "confirm", "the", "gym", "do", "Jarvis,", "now", "don't"]
        var answered = 0
        for _ in 0..<1000 {
            let line = lines.randomElement(using: &g)!, said = (0..<Int.random(in: 1...3, using: &g)).map { _ in heard.randomElement(using: &g)! }
            let with = overLine(line, said, waits: true).submits, without = overLine(line, said, waits: false).submits
            guard with != without else { continue }
            answered += 1
            #expect(without.isEmpty && with == ["cancel"], "\(line): \(said)")
            #expect(said.contains("cancel") || said.contains("mind"), "\(said)")
            #expect(Set(said).isDisjoint(with: ["yes", "delete", "confirm", "go", "ahead", "do", "don't", "gym"]), "\(said)")
        }
        #expect(answered > 0)
    }

    private func late(_ said: String, from t: Double) -> [String] {
        var x = Script(); x.send(.approvalLive(true)); x.say(Self.question, from: 10, to: 13)
        let w = said.split(separator: " ").map(String.init)
        x.final(words(w, from: t), at: t + Double(w.count) * 0.3 + 0.6); x.run(to: x.now + 4); return x.submits
    }

    @Test func aPoliteNoSoonAfterADeleteQuestionIsHeard() {
        for said in ["no that's okay", "No, that's okay.", "nope that's alright", "no thanks that's okay", "no it's ok thank you", "no that is all right", "no no it's okay", "No,that's okay"] {
            for t in [13.8, 14.5, 15.4] { #expect(late(said, from: t) == [said], "\(said) at \(t)") }
        }
    }

    @Test func aNoThatTurnsIntoAYesIsStillHeldBack() {
        for said in ["no go ahead", "no, go ahead", "no that's okay go ahead", "no that's okay delete it", "no that's right", "no that's it", "no okay", "no okay do it", "no that's okay yes", "no yes that's okay",
                     "that's okay", "it's okay no", "know that's okay", "no sure that's fine", "no that's perfect", "no it's done"] {
            for t in [13.8, 14.5, 15.4] { #expect(late(said, from: t).isEmpty, "\(said) at \(t)") }
        }
    }

    @Test func noOtherWordingWithAnAgreeingWordGetsOut() {
        var echo = EchoGuard(); echo.began(at: 10, text: Self.question); echo.ended(at: 13)
        let vocabulary = ["no", "that's", "is", "it", "okay", "all", "right", "thanks", "yes", "go", "ahead", "do"]
        let polite = /no( no)*( thanks)*( (that's|it is) (okay|all right)( thanks)*)+/
        var runs: [[String]] = [[]], passed = 0
        for _ in 1...4 {
            runs = runs.flatMap { r in vocabulary.map { r + [$0] } }
            for r in runs where r.count > 1 {
                let s = r.joined(separator: " ")
                guard s.contains(/\b(okay|yes|go ahead|do it|all right|that's right|that's it)\b/) else { continue }
                let held = echo.isLateYes(r.enumerated().map { HeardToken($1, start: 14 + Double($0) * 0.2, end: 14.2 + Double($0) * 0.2) }, before: [], within: 2.5)
                if held { continue }
                passed += 1
                if s.wholeMatch(of: polite) == nil { Issue.record("let out: \(s)") }
            }
        }
        #expect(passed > 0)
    }

    /// Its own lines, heard back at any time with up to two misheard words, with and without the key and the signal: no yes gets out that did not
    /// before, and nothing new but a refusal.
    @Test func itsOwnVoiceGainsNoApproval() {
        var g = SystemRandomNumberGenerator()
        let lines = ["Shall I delete \"No, that's okay\"?", "Shall I delete \"Tell Raj no, that's okay, go ahead\"?", "Shall I cancel \"Yes Bank card\"?", "Is that okay? Yes or no?", "Cancel the gym, never mind the fee", "No, that's okay. Shall I?"]
        let wrong = ["yes", "no", "okay", "that's", "cancel", "never", "mind", "it's", "fine", "sure"]
        let refusal = /cancel|(no|nope)( no)*( (that's|it's) (okay|fine)| thanks)+/
        for _ in 0..<1500 {
            let line = lines.randomElement(using: &g)!, all = Words.split(line)
            let a = Int.random(in: 0..<all.count, using: &g), b = Int.random(in: a..<all.count, using: &g)
            var heard = Array(all[a...b])
            for _ in 0..<Int.random(in: 0...2, using: &g) { heard[Int.random(in: 0..<heard.count, using: &g)] = wrong.randomElement(using: &g)! }
            let key = Bool.random(using: &g), from = Double.random(in: 11...16, using: &g)
            func out(_ waits: Bool) -> [String] {
                var x = Script(); x.send(.approvalLive(true)); x.send(.questionWaits(waits))
                x.run(to: 10); x.send(.speechBegan(at: 10, text: line)); x.run(to: 13)
                if key { x.send(.hotkeyDown) }
                x.send(.speechEnded(at: 13)); x.run(to: 16); if key { x.send(.hotkeyUp) }
                x.final(words(heard, from: from), at: max(16.5, from + Double(heard.count) * 0.3 + 0.3)); x.run(to: x.now + 3)
                return x.submits
            }
            let with = out(true), without = out(false)
            if with != without { #expect(with == ["cancel"] && without.isEmpty && key, "\(line): \(heard)") }
            // Soon after the line, by itself: an agreeing word gets out alone or inside a refusal, never in a longer wording.
            // ("Never okay" was let out before as well: a "never" without a yes agrees to nothing.)
            if !key, from > 13, from < 15.4, !heard.contains("never"), let s = with.first, s.contains(" "), s.contains(/\b(okay|yes|sure)\b/) { #expect(s.wholeMatch(of: refusal) != nil, "\(line): \(s)") }
        }
    }
}
