import Foundation
import KitVoice
import Testing
@testable import JarvisVoice

@Suite struct SpokenTurnTests {
    private func turn(_ confidence: Double?) throws -> SpokenTurn {
        let r = Rig()
        r.voice.setHandsFree(true); r.wait(2)
        r.hear("Jarvis, move it please", at: 2, confidence: confidence); r.wait(1.5)
        return try #require(r.turns.value.first)
    }
    @Test func aWakeTurnCarriesItsStartAndItsCertainty() throws {
        #expect(try turn(0.7) == SpokenTurn(text: "move it please", startedAt: 2, confidence: 0.7, trigger: .wakeWord))
    }
    @Test func aRecogniserWithoutCertaintyGivesNone() throws { #expect(try turn(nil).confidence == nil) }

    @Test func theLeastCertainWordCountsAndOnlyForTheseWords() {
        var h = HeardWords()
        func result(_ words: [(String, Double, Double?)], final: Bool = true) -> HeardResult {
            HeardResult(tokens: words.map { HeardToken($0.0, start: $0.1, end: $0.1 + 0.2, confidence: $0.2) }, isFinal: final, start: 0, end: 9, receivedAt: 10)
        }
        h.add(result([("Yes.", 1, 0.95)]))
        h.add(result([("Yes,", 5, 0.8), ("please", 5.3, 0.3)]))
        #expect(h.confidence(of: "Yes, please", since: 5) == 0.3)
        #expect(h.confidence(of: "yes", since: 5) == nil, "an earlier yes must not vouch for this one")
        #expect(h.confidence(of: "yes please now", since: 5) == nil)
        h.add(result([("delete", 7, 0.9)], final: false))
        #expect(h.confidence(of: "delete", since: 6) == nil, "unfinished words have no certainty")
        h.add(result([("okay", 8, .nan)]))
        #expect(h.confidence(of: "okay", since: 7.5) == nil)
        h.forget(before: 9); #expect(h.confidence(of: "Yes, please", since: 5) == nil)
    }
    @Test func aNewRequestClosesTheOldQuestion() {
        let r = Rig()
        r.voice.setHandsFree(true); r.wait(2)
        r.voice.turnFinished(question: true); r.voice.settle()
        r.hear("Jarvis, what is next", at: 2); r.wait(1.5)
        r.speech.enqueue("Let me look at that."); r.engine.begin(); r.voice.settle(); r.engine.end(); r.voice.settle()
        #expect(r.state == .armed, "an acknowledgement is not a question")
    }
}

@Suite struct SpokenLineEndTests {
    @Test func everyLineReportsItsEndOnceAndWhetherItWasWhole() {
        let e = FakeEngine(), s = SpeechOut(engine: e), log = Box<[String]>([])
        for l in ["one", "two", "three"] { s.enqueue(l) { ok in log.update { $0.append("\(l) \(ok)") } } }
        e.begin(); e.end()
        #expect(log.value == ["one true"])
        e.begin(); s.stopNow()
        #expect(log.value == ["one true", "three false", "two false"])
        #expect(!s.isBusy)
        s.enqueue(" ") { ok in log.update { $0.append("empty \(ok)") } }
        #expect(log.value.last == "empty true")
    }
}
