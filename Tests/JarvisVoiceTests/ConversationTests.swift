import Foundation
import KitVoice
import Testing
@testable import JarvisVoice

@Suite struct ConversationTests {
    /// Says the name and a request, and answers it aloud.
    private func opened(_ reply: String = "Done. Deck review, Friday at three.") -> Rig {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2)
        r.hear("Jarvis, move the deck review to Friday", at: 2); r.wait(1.5); answer(r, reply)
        return r
    }
    private func answer(_ r: Rig, _ reply: String, question: Bool = false) {
        r.speech.enqueue(reply); r.voice.turnFinished(question: question, goesOn: true); r.voice.settle()
        r.engine.begin(); r.voice.settle(); r.wait(1); r.engine.end(); r.voice.settle()
    }

    @Test func theTalkGoesOnWithoutTheName() {
        let r = opened(); #expect(r.state == .followUp)
        for (i, said) in ["and what is after that", "add milk too", "no make it four", "undo that"].enumerated() {
            r.wait(1); r.hear(said, at: r.clock.value); r.wait(1.5)
            #expect(r.submitted.value.count == i + 2); #expect(r.submitted.value.last == "followUp: \(said)")
            answer(r, "All right.")
            #expect(r.state == .followUp)
        }
    }

    @Test func theRoomIsNotAnswered() {
        for said in ["the president said the talks went well", "goal", "she left him last night", "coming up after the break"] {
            let r = opened(); r.wait(1); r.hear(said, at: r.clock.value); r.wait(1.5)
            #expect(r.submitted.value.count == 1, "\(said)"); #expect(r.state == .armed)
            r.wait(1); r.hear("what is the weather", at: r.clock.value); r.wait(1.5); #expect(r.submitted.value.count == 1, "the window is closed")
        }
        let r = opened(); r.wait(1); r.hear("add milk too", at: r.clock.value, confidence: 0.1); r.wait(1.5); #expect(r.submitted.value.count == 1, "badly heard")
    }

    /// The recogniser writes "Jar," for the name now and then. Where no name is needed that must not cost the request, and it earns nothing either.
    @Test func aMisheardNameInTheOpenWindowIsLeftOut() {
        for (heard, sent) in [("Jar, move that to eight.", "move that to eight."), ("Jar. what is the date", "what is the date"), ("Jar, his chest hurts", "his chest hurts")] {
            let r = opened(); r.wait(1); r.hear(heard, at: r.clock.value); r.wait(1.5)
            #expect(r.submitted.value.count == 2 && r.submitted.value.last == "followUp: \(sent)", "\(heard): \(r.submitted.value)")
        }
        for heard in ["Jar, she left him last night", "Jar lids are in the kitchen", "Jar, stop", "Jar.", "Jar, thanks"] {
            let r = opened(); r.wait(1); r.hear(heard, at: r.clock.value); r.wait(1.5); #expect(r.submitted.value.count == 1, "\(heard)")
        }
        let quiet = Rig(); quiet.voice.setHandsFree(true); quiet.wait(2); quiet.hear("Jar, move that to eight", at: 2); quiet.wait(2)
        #expect(quiet.submitted.value.isEmpty, "it wakes nothing")
        let asked = opened(); asked.wait(1); asked.hear("add milk", at: asked.clock.value); asked.wait(1.5); answer(asked, "Which list?", question: true); asked.wait(1)
        asked.hear("Jar, the blue one", at: asked.clock.value); asked.wait(1.5); #expect(asked.submitted.value.last == "followUp: Jar, the blue one", "an answer to a question is left as it is")
    }

    @Test func anEmergencyIsNeverDropped() {
        let r = opened(); r.wait(1); r.hear("his chest hurts badly", at: r.clock.value, confidence: 0.1); r.wait(1.5); #expect(r.submitted.value.last == "followUp: his chest hurts badly")
    }

    /// Several words with a "yes" right after a line may be Jarvis, heard late. An emergency is heard all the same.
    @Test func anEmergencyGetsPastTheEchoGuard() {
        for (said, counts) in [("yes my chest hurts badly", true), ("yes do it then", false)] {
            let r = opened("Shall I move the deck review?"); r.wait(0.5); let n = r.submitted.value.count
            r.hear(said, at: r.clock.value + 0.2); r.wait(2); #expect((r.submitted.value.count > n) == counts, "\(said)")
        }
    }

    @Test func thanksOrStopEndsItSilently() {
        for said in ["thanks", "that's all", "stop", "never mind", "Jarvis stop"] {
            let r = opened(); r.wait(1); r.hear(said, at: r.clock.value); r.wait(1.5)
            #expect(r.submitted.value.count == 1, "\(said)"); #expect(r.state == .armed); #expect(r.engine.spoken.value.count == 1)
        }
    }

    /// "Cancel that" after a new reminder did nothing and said nothing: it was taken for "stop talking".
    @Test func cancelThatIsARequestOnceItIsQuiet() {
        for said in ["cancel that", "Cancel that.", "Jarvis cancel that"] {
            let r = opened(); r.wait(1); r.hear(said, at: r.clock.value); r.wait(1.5)
            #expect(r.submitted.value.count == 2 && r.submitted.value.last?.lowercased().contains("cancel that") == true, "\(said): \(r.submitted.value)")
        }
        let unsure = opened(); unsure.wait(1); unsure.hear("cancel that", at: unsure.clock.value, confidence: 0.1); unsure.wait(1.5); #expect(unsure.submitted.value.count == 1, "badly heard")
        let o = Rig(); o.voice.setHandsFree(true); o.wait(2)
        o.voice.willOffer(); o.speech.enqueue("Two things are late. Want to hear them?"); o.engine.begin(); o.voice.settle(); o.wait(1); o.engine.end(); o.voice.settle()
        o.wait(1); o.hear("cancel that", at: o.clock.value); o.wait(1.5); #expect(o.submitted.value.isEmpty, "a no to an offer")
    }
    @Test func cancelThatOverAReplyOnlySilencesIt() {
        let r = Rig(); r.voice.setHandsFree(true); r.voice.conditions({ var c = SystemConditions(); c.headphones = true; return c }(), wakeOnBattery: true); r.wait(2)
        r.hear("Jarvis, move the deck review to Friday", at: 2); r.wait(1.5)
        r.speech.enqueue("Done. Deck review, Friday at three."); r.voice.turnFinished(question: false, goesOn: true); r.engine.begin(); r.voice.settle(); r.wait(0.5)
        r.hear("Jarvis cancel that", at: r.clock.value); r.wait(2)
        #expect(r.submitted.value.count == 1, "\(r.submitted.value)"); #expect(r.engine.stops.value == 1)
    }

    /// The app presses the key first and stops the speech after it; the words come when it is quiet.
    @Test func cancelThatWithTheTalkKeyOverAReplyOnlySilencesIt() {
        for said in ["cancel that", "stop", "Jarvis cancel that"] { for question in [false, true] {
            let r = Rig(); r.voice.setHandsFree(true); r.wait(2)
            r.hear("Jarvis, move the deck review to Friday", at: 2); r.wait(1.5)
            r.speech.enqueue("Done. Deck review, Friday at three."); r.voice.turnFinished(question: question, goesOn: true); r.engine.begin(); r.voice.settle(); r.wait(0.5)
            #expect(r.speech.isSounding); r.speech.hold(); r.voice.hotkeyDown(); r.speech.stopNow(); r.voice.settle(); #expect(!r.speech.isSounding)
            r.wait(1); r.hear(said, at: r.clock.value); r.voice.hotkeyUp(); r.wait(3)
            // Over a question "cancel" is the answer, as the plain word. It never goes on as "cancel that", which would take back the last change.
            #expect(Array(r.submitted.value.dropFirst()) == (question && said != "stop" ? ["hotkey: cancel"] : []), "\(said): \(r.submitted.value)"); #expect(r.engine.stops.value >= 1)
        } }
        let q = opened(); q.wait(1); q.voice.hotkeyDown(); q.wait(0.5); q.hear("cancel that", at: q.clock.value); q.voice.hotkeyUp(); q.wait(2)
        #expect(q.submitted.value.last == "hotkey: cancel that", "in a quiet room it is a request")
    }

    @Test func itEndsByItself() {
        let r = opened(); r.wait(9.5); #expect(r.state == .armed)
        r.hear("what is next", at: r.clock.value); r.wait(1.5); #expect(r.submitted.value.count == 1)
        // A later line of Jarvis opens nothing.
        r.speech.enqueue("A reminder."); r.engine.begin(); r.voice.settle(); r.wait(1); r.engine.end(); r.voice.settle(); #expect(r.state == .armed)
    }

    @Test func afterSixSentencesTheNameIsNeededAgain() {
        let r = opened()
        for _ in 0..<6 { r.wait(1); r.hear("what is next", at: r.clock.value); r.wait(1.5); answer(r, "The invoice.") }
        #expect(r.submitted.value.count == 7); #expect(r.state == .armed)
        r.wait(1); r.hear("Jarvis, what is next", at: r.clock.value); r.wait(1.5); answer(r, "The invoice."); #expect(r.state == .followUp)
    }

    @Test func aQuestionTakesAnyAnswerAndAnApprovalIsAsBefore() {
        let r = opened("Which Rahul?"); r.wait(1); r.hear("the bank one", at: r.clock.value); r.wait(1.5); #expect(r.submitted.value.last == "followUp: the bank one")
        answer(r, "Delete the deck review. Yes or no.", question: true); r.wait(1); r.hear("cancel", at: r.clock.value); r.wait(1.5)
        #expect(r.submitted.value.last == "followUp: cancel", "a no to an approval must arrive")
    }

    @Test func noWindowWithoutSpeechOrWithoutHandsFree() {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2); r.hear("Jarvis, what is next", at: 2); r.wait(1.5)
        r.voice.turnFinished(question: false, goesOn: true); r.voice.settle(); #expect(r.state == .armed)
        r.speech.enqueue("A reminder."); r.engine.begin(); r.voice.settle(); r.wait(1); r.engine.end(); r.voice.settle(); #expect(r.state == .armed)
        let q = Rig(); q.speech.enqueue("Done."); q.voice.turnFinished(question: false, goesOn: true); q.engine.begin(); q.engine.end(); q.voice.settle(); #expect(q.state == .off); #expect(!q.voice.snapshot.microphone)
    }

    @Test func aNoisyRoomNeedsTheName() {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2)
        for _ in 0..<2 { r.voice.recognizer(.heard(HeardResult(tokens: [HeardToken("Jarvis", start: r.clock.value, end: r.clock.value + 0.3)], isFinal: false, start: r.clock.value, end: r.clock.value + 0.3, receivedAt: r.clock.value))); r.voice.settle(); r.hear("nothing like it", at: r.clock.value + 0.5); r.wait(2) }
        #expect(r.voice.snapshot.noisy)
        r.hear("Jarvis, what is next", at: r.clock.value + 1); r.wait(1.5); answer(r, "The invoice."); #expect(r.state == .armed)
    }

    @Test func anOfferTakesOnlyAPlainAnswer() {
        for (said, taken) in [("yes", true), ("not now", true), ("stop that", true), ("what is it", true), ("the match starts at nine", false), ("we are back live", false)] {
            let r = Rig(); r.voice.setHandsFree(true); r.wait(2)
            r.voice.willOffer(); r.speech.enqueue("Two things are late. Want to hear them?"); r.engine.begin(); r.voice.settle(); r.wait(1); r.engine.end(); r.voice.settle()
            #expect(r.state == .followUp); r.wait(1); r.hear(said, at: r.clock.value); r.wait(1.5)
            #expect((r.submitted.value.count == 1) == taken, "\(said)")
        }
    }
}

/// What is not taken leaves a sign in the panel, never a word of what was heard.
@Suite struct NotTakenTests {
    private func opened() -> Rig {
        let r = Rig(); r.voice.setHandsFree(true); r.wait(2)
        r.hear("Jarvis, move the deck review to Friday", at: 2); r.wait(1.5)
        r.speech.enqueue("Done. Deck review, Friday at three."); r.voice.turnFinished(question: false, goesOn: true); r.voice.settle()
        r.engine.begin(); r.voice.settle(); r.wait(1); r.engine.end(); r.voice.settle(); r.wait(3.5)
        return r
    }
    private func unfinished(_ r: Rig, _ first: String, _ rest: String) -> Double {
        r.hear(first, at: r.clock.value)
        let t = r.clock.value
        r.voice.recognizer(.heard(.volatile(rest, start: t, end: t + 0.8, receivedAt: t + 0.8))); r.voice.settle(); r.clock.value = t + 0.8; r.wait(2.2)
        return t
    }
    private func finish(_ r: Rig, _ s: String, _ t: Double, _ confidence: Double) {
        let words = s.split(separator: " ").enumerated().map { HeardToken(String($0.element), start: t + Double($0.offset) * 0.2, end: t + Double($0.offset) * 0.2 + 0.2, confidence: confidence) }
        r.voice.recognizer(.heard(HeardResult(tokens: words, isFinal: true, start: t, end: t + 1, receivedAt: r.clock.value))); r.voice.settle()
    }

    @Test func talkInTheRoomIsNotedAndThanksIsNot() {
        let r = opened(); r.hear("she left him last night", at: r.clock.value); r.wait(1.5)
        #expect(r.notes.value == [.notForMe] && r.submitted.value.count == 1 && r.engine.spoken.value.count == 1, "shown, not said")
        let t = opened(); t.hear("thanks", at: t.clock.value); t.wait(1.5); #expect(t.notes.value.isEmpty)
    }
    @Test func theNameWithoutHeyIsNoted() {
        let r = Rig(); r.voice.setHandsFree(true); r.voice.needsHeyFirst(true); r.wait(2); r.hear("Jarvis, call the bank", at: 2); r.wait(1.5)
        #expect(r.notes.value == [.needsHey] && r.submitted.value.isEmpty)
    }
    /// The recogniser finishes the words a moment later, and is sure of them. The request counts then, but it can still approve nothing.
    @Test func aFollowUpWaitsForItsCertainty() {
        let r = opened(), t = unfinished(r, "add", "milk too"); #expect(r.submitted.value.count == 1)
        finish(r, "milk too", t, 0.9)
        #expect(r.submitted.value.last == "followUp: add milk too"); #expect(r.turns.value.last?.confidence == nil); #expect(r.notes.value.isEmpty && r.state == .thinking)
        r.voice.turnFinished(question: false); r.voice.settle(); #expect(r.state == .armed)
    }
    @Test func badlyHeardOrNeverFinishedItIsNotTaken() {
        let bad = opened(), t = unfinished(bad, "add", "milk too"); finish(bad, "milk too", t, 0.1); bad.wait(0.3)
        #expect(bad.submitted.value.count == 1 && bad.notes.value == [.notForMe] && bad.state == .armed)
        let never = opened(); _ = unfinished(never, "add", "milk too"); never.wait(2.5)
        #expect(never.submitted.value.count == 1 && never.notes.value == [.unsure] && never.state == .armed)
        let other = opened(), u = unfinished(other, "add", "milk too"); finish(other, "silk too", u, 0.9); other.wait(2.5)
        #expect(other.submitted.value.count == 1 && other.notes.value == [.unsure], "other words than those that were judged")
    }
}
