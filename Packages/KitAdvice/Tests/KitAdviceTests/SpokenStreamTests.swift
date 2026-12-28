import Foundation
import Testing
@testable import KitAdvice

@Suite struct SpokenStreamTests {
    let facts = SpokenStream.Facts(items: ["c1": "Send pricing to Acme (due 5 PM)", "c2": "7 open tasks"], question: "what now", clock: "Tuesday 22 December 2026, 10:00")

    struct Run { var said: [String]; var rest: [String]; var stream: SpokenStream }
    func run(_ text: String, by n: Int = 3, _ f: SpokenStream.Facts? = nil, finish: Bool = true) -> Run {
        let s = SpokenStream(f ?? facts); var out: [String] = []
        let sc = Array(text.unicodeScalars); var i = 0
        while i < sc.count { out += s.feed(Py.string(Array(sc[i..<min(i + n, sc.count)]))); i += n }
        if finish { out += s.finish() }
        return Run(said: out, rest: s.rest(), stream: s)
    }

    @Test func wholeSentencesOnlyWhateverTheChunks() {
        for n in [1, 2, 3, 7, 40, 1000] {
            let r = run("Send the pricing first [c1]. Dr. Rao can wait. Then rest", by: n)
            #expect(r.said == ["Send the pricing first [c1].", "Dr. Rao can wait.", "Then rest"], "chunk \(n): \(r.said)")
            #expect(r.stream.state == .streaming)
        }
    }
    @Test func aCutTailIsNeverGivenOut() {
        let r = run("Send the pricing first. Then call the ban", finish: false)
        #expect(r.said == ["Send the pricing first."])
    }
    @Test func aSentenceComesOutAsSoonAsTheNextOneBegins() {
        let s = SpokenStream(facts)
        #expect(s.feed("Send it now.").isEmpty); #expect(s.feed(" ").isEmpty, "a citation may still follow")
        #expect(s.feed("T") == ["Send it now."])
    }
    @Test func aLateCitationBelongsToTheSentenceBefore() {
        for n in [1, 4, 100] {
            #expect(run("You have 7 open tasks. [c2] Then send pricing [c1].", by: n).said == ["You have 7 open tasks [c2].", "Then send pricing [c1]."], "chunk \(n)")
            #expect(run("Pick one. You have 7 open tasks. [c2].", by: n).said == ["Pick one.", "You have 7 open tasks [c2]."], "chunk \(n)")
        }
    }
    @Test func aDoseSplitOverSentencesOrHiddenByMarksBlocks() {
        for t in ["Start with the deck. Take 400 mg now. Then rest.", "Start with the deck. Take 400 [c1] mg now. Then rest.", "Start with the deck. Take **400** <b>mg</b> now. Then rest.",
                  "Start with the deck. Take 4&#48;0 mg now. Then rest."] {
            for n in [1, 5, 200] {
                let r = run(t, by: n)
                if case .blocked = r.stream.state {} else { Issue.record("not blocked: \(t) \(r.stream.state)") }
                #expect(r.said == ["Start with the deck."] || r.said.isEmpty, "\(r.said)"); #expect(r.rest.isEmpty)
            }
        }
    }
    @Test func healthWordsAndOtherLanguagesAreHeldForTheWholeCheck() {
        let h = run("Start with the deck. Sleep more tonight. Then send pricing.")
        #expect(h.said == ["Start with the deck."]); #expect(h.stream.state == .held); #expect(h.rest == ["Sleep more tonight.", "Then send pricing."])
        let f = run("Start with the deck. Usted debe enviar los precios para la empresa y el equipo de la oficina. Fine.")
        #expect(f.said == ["Start with the deck."] && f.stream.state == .held)
    }
    @Test func markdownAndHTMLAreNotSaid() {
        let r = run("**Send** the <b>pricing</b> first [c1].\n- Then `rest` a bit.\n| a | b | c |\n")
        #expect(r.said == ["Send the pricing first [c1].", "Then rest a bit."], "\(r.said)")
    }
    @Test func inventedCitationsAreDroppedAndInventedNumbersReplaced() {
        let r = run("Send pricing first [c9]. It is worth 47 dollars [c1]. You have 7 tasks [c2].")
        #expect(r.said == ["Send pricing first.", AnswerChecks.noNumber, "You have 7 tasks [c2]."])
        let first = run("It is worth 47 dollars [c1]. Send pricing.")
        #expect(first.said.isEmpty && first.stream.state == .held, "the model may be asked again, so nothing is said yet")
    }
    @Test func onlyAQuestionAboutTheWorldMayBringItsOwnFigures() {
        let t = "A day has 1440 minutes. Take 200 mg of ibuprofen."
        func said(_ any: Bool) -> [String] { let s = SpokenStream(.init(question: "how many minutes has a day", anyNumber: any)); return s.feed(t) + s.finish() }
        #expect(said(true) == ["A day has 1440 minutes."], "the medicine check stays"); #expect(said(false).isEmpty)
    }
    @Test func itStopsAtTheLengthOfASpokenAnswer() {
        let r = run((1...9).map { "Point \(["a", "b", "c", "d", "e", "f", "g", "h", "i"][$0 - 1]) matters." }.joined(separator: " "))
        #expect(r.said.count == 4); #expect(r.stream.state == .full)
        let long = run("Go. " + String(repeating: "word ", count: 200) + "end. More.")
        #expect(long.said == ["Go."])
    }
    @Test func aClaimIsReplaced() {
        #expect(run("Good plan. I've added a reminder for you. Send pricing.").said == ["Good plan.", ClaimLint.line, "Send pricing."])
    }

    @Test func claims() {
        for t in ["I have added it to your list.", "I\u{2019}ve just sent the email.", "I **deleted** the task.", "I'll remind you at five.", "I will email Asha.", "I'm adding that now.", "Done!", "Reminder set for 5 PM.",
                  "The invite has been sent.", "I have already moved the dentist [c1].", "Maine reminder add kar diya.", "We have booked the room.", "I successfully updated your calendar.", "I <i>saved</i> the note."] { #expect(ClaimLint.claims(t), "\(t)") }
        for t in ["Send the pricing first.", "You have added three tasks.", "The deck has been sent [c1].", "I would move the dentist.", "I have not changed anything.", "I put pricing first because it is late.", "Should I send it?",
                  "Add a task for Friday.", "Finish the deck, then rest.", "I can't reach the calendar.", "Once done, call Asha."] { #expect(!ClaimLint.claims(t), "\(t)") }
        #expect(ClaimLint.clean("Fine. I sent it. I deleted the rest. Go on.") == "Fine. \(ClaimLint.line) Go on."); #expect(ClaimLint.clean("Send  it.") == "Send  it.")
    }
    /// An adverb inside "has been added" let a false claim through.
    @Test func anAdverbHidesNoClaim() {
        for t in ["Your reminder has been successfully added.", "The reminder has been successfully set.", "The invite has now been successfully sent.", "Reminder successfully added.", "I'll definitely remind you.",
                  "Your task has already been deleted.", "It is now successfully saved.", "I have certainly booked it."] { #expect(ClaimLint.claims(t), "\(t)") }
        for t in ["The deck has been successfully sent [c1].", "Your reminder is a good start.", "It has been a long week.", "You will definitely finish it."] { #expect(!ClaimLint.claims(t), "\(t)") }
    }
    @Test func medicinesOfOtherLanguagesAreBlocked() {
        for t in ["Nimm heute zwei Tabletten.", "Toma dos pastillas esta noche.", "Milligrams of ibu*profen*, twice a day.", "Prends deux comprimés ce soir.", "रात को दवा लो।"] {
            let s = SpokenStream(); let out = s.feed("Start with the plan. " + t + " ") + s.finish()
            #expect(out == ["Start with the plan."], "\(out)")
        }
        #expect(!SpokenStream.namesMedicine("Buy a tablet for the demo, compress the files, and compromise on the price."))
    }
}
