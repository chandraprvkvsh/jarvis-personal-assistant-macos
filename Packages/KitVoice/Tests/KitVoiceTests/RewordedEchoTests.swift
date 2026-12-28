import Foundation
import Testing
@testable import KitVoice

@Suite struct RewordedEchoTests {
    /// The microphone is open after a line that ended at 13. `heard` begins at `from`.
    private func after(_ lines: [String], _ heard: String, from: Double = 13.8, question: Bool = false, key: Bool = false, delay: Double = 0) -> Script {
        var x = Script(); x.s.isUrgent = { $0.lowercased().contains("die") || $0.contains("chest") }
        x.send(.setOutputDelay(delay)); x.send(.questionWaits(question)); x.send(.approvalLive(true))
        let first = 13 - Double(lines.count)
        for (i, l) in lines.enumerated() { x.run(to: first + Double(i)); x.send(.speechPlanned(at: first + Double(i), text: l)); x.send(.speechBegan(at: first + Double(i), text: l)) }
        x.run(to: 13); x.send(.speechEnded(at: 13))
        if key { x.run(to: 13.2); x.send(.hotkeyDown) }
        let w = heard.split(separator: " ")
        let end = from + Double(w.count) * 0.3
        if key { x.run(to: end + 0.1); x.send(.hotkeyUp) }
        x.final(w.enumerated().map { i, w in "\(w)@\(from + Double(i) * 0.3)-\(from + Double(i + 1) * 0.3)" }.joined(separator: " "), at: end + 0.6, confidence: 0.56)
        x.run(to: x.now + 3)
        return x
    }

    @Test(arguments: ["Sunday. Today, 10:35 PM.", "Today, Sunday 10:35 p.m.", "10:35 PM. Sunday today.", "Sunday today 10 35 PM"])
    func theTimeItJustSaidIsNoRequest(_ heard: String) {
        for from in [13.65, 13.8, 14.5, 15.4] {
            let x = after(["It is 10:35 pm."], heard, from: from)
            #expect(x.submits.isEmpty, "\(heard) at \(from)"); #expect(x.s.state == .followUp, "the owner can still go on")
        }
    }
    @Test func theWordsMayComeInTwoResults() {
        var x = after(["It is 10:35 pm."], "Sunday. Today,")
        #expect(x.submits == ["Sunday. Today,"], "nothing in it is the line's: this one the text cannot tell")
        x = Script(); x.send(.approvalLive(true)); x.say("It is 10:35 pm.", from: 12, to: 13)
        x.final("Sunday.@13.8-14.1 Today,@14.1-14.5", at: 14.6); x.final("10:35@14.5-15 PM.@15-15.3", at: 15.2); x.run(to: 18)
        #expect(x.submits.isEmpty)
    }
    @Test func aReplyOfSeveralLinesIsOneText() {
        #expect(after(["Dentist on Monday.", "Plumber on Friday."], "Dennis Monday plumber Friday", from: 13.8).submits.isEmpty)
    }
    @Test func theOwnerCanGoOnAfterTheEcho() {
        var x = after(["It is 10:35 pm."], "Sunday. Today, 10:35 PM.")
        x.final("remind@18.5-18.8 me@18.8-19 tomorrow@19-19.5", at: 20); x.run(to: 23)
        #expect(x.submits == ["remind me tomorrow"])
    }

    /// Everything a person says in words of the reply. Some of it has half of its words from there.
    @Test(arguments: ["Move to 10:35 pm", "Remind me at 10:35 pm tomorrow", "Not today, 10:35 tomorrow pm", "what about Monday 10:35 pm", "Why 10:35 pm Sunday today", "and in Delhi 10:35 pm now?", "wake Asha before 10:35 pm"])
    func aRequestInWordsOfTheReplyCounts(_ s: String) { #expect(after(["It is 10:35 pm."], s).submits == [s]) }

    @Test func aSentenceAboutSomethingInTheReplyCounts() {
        for (line, s) in [("You have three reminders: call the bank, buy milk and pay the gas bill.", "gas bill is paid"), ("\"Submit the expense report\", finished.", "expense report is wrong"),
                          ("Your next meeting is with Asha on Monday at 9:30 am.", "Asha moved it to Tuesday at 9:30 am")] { #expect(after([line], s).submits == [s]) }
    }
    @Test func laterItIsTheOwners() { #expect(after(["It is 10:35 pm."], "Sunday. Today, 10:35 PM.", from: 15.6).submits.count == 1) }
    @Test func aSlowLoudspeakerCounts() { #expect(after(["It is 10:35 pm."], "Sunday. Today, 10:35 PM.", from: 16.5, delay: 2).submits.isEmpty) }

    /// An answer may be given in the words of the question, so nothing changes there.
    @Test func anAnswerIsNeverTakenForAnEcho() {
        for l in ["Which one, Sunday 10:35 pm or Monday 9 am?", "Is it Sunday 10:35 pm?", "Say the time, like 10:35 pm."] { #expect(after([l], "Tuesday morning 10:35 PM").submits.count == 1, "\(l)") }
        #expect(after(["It is 10:35 pm."], "Sunday. Today, 10:35 PM.", question: true).submits.count == 1, "a question waits")
        #expect(after(["Shall I move it?", "It is 10:35 pm."], "Sunday. Today, 10:35 PM.").submits.count == 1, "one of the lines asked")
        for s in ["yes", "no", "Yes.", "no don't"] { for q in [true, false] { #expect(after(["It is 10:35 pm."], s, question: q).submits == [s]) } }
    }
    @Test func stopAndCrisisAreNeverHeld() {
        for s in ["stop", "stop at 10:35 pm", "cancel the 10:35 pm", "Sunday 10:35 pm stop"] { #expect(after(["It is 10:35 pm."], s, question: true).submits == [s], "\(s)") }
        for s in ["stop at 10:35 pm", "cancel the 10:35 pm", "Sunday 10:35 pm cancel"] { #expect(after(["It is 10:35 pm."], s).submits == [s], "\(s)") }
        // Most of the words are the line's, and it still gets out.
        #expect(after(["It is 10:35 pm."], "tonight die 10:35 pm").submits == ["tonight die 10:35 pm"])
        #expect(after(["It is 10:35 pm."], "chest pain 10:35 pm").submits == ["chest pain 10:35 pm"])
    }
    /// The name and the key say whose words these are.
    @Test func withTheNameOrTheKeyItCounts() {
        #expect(after(["It is 10:35 pm."], "Jarvis, Sunday today 10:35 PM").submits == ["Sunday today 10:35 PM"])
        #expect(after(["It is 10:35 pm."], "Sunday today 10:35 PM", key: true).submits == ["Sunday today 10:35 PM"])
    }
}
