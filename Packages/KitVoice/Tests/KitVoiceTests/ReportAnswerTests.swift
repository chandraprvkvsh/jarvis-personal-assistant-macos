import Foundation
import Testing
@testable import KitVoice

/// "The pricing page is finished" answers "What went well today?". It may be kept, and nothing that is kept may ever be a yes.
@Suite struct ReportAnswerTests {
    static let how = "Answer in your own words; say skip to move on, or stop to finish."
    static let review = "Planner: 2 tasks finished, 3 still open. What went well today? \(how)"
    static let open = [review, "Forgotten. What went well today?", "Saved under what went well. Next: What is still open, and where does it go tomorrow?", "What is one thing you can let go of tonight? \(how)"]
    /// Lines that a yes or a "done" answers, or that ask nothing.
    static let closed = ["Shall I delete \"Edit the invoice\"?", "Shall I tick off \"Edit the invoice\"?", "Is \"Call the bank\" done?", "Is the invoice finished?", "Already sent it? Say done.", "Say it is finished",
                         "That was the last question. Your evening review is done.", "The day is nearly done. Shall we do the evening review?", "Which one: \"Send the deck\" or \"Call Asha\"?",
                         "Shall I delete \"What went well?\"?", "What went well today? Shall I save it?", "What went well today? Yes or no?", "What went well today? To approve, say confirm, followed by the code: blue fox.", "Tell Asha: what is finished?",
                         "What time should it move to? Say move it, and the time.", "What is the first step? I will remind you.", "What went well today? Say done when you have sent it.", "What is the invoice status? I will mark it paid unless you object.",
                         "What about ticking off the invoice?", "What time should it move to?", "What is the invoice status?", "Say done when it is sent. What went well today?", "What went well today? What about the invoice?"]

    private func out(_ lines: [String], _ heard: String, after: Double = 0.7, key: Bool = false) -> [String] {
        var x = Script(); x.send(.approvalLive(true)); x.send(.questionWaits(true))
        var end = 10.0
        for l in lines { x.say(l, from: end, to: end + 1); end += 1 }
        if key { x.run(to: end + 0.2); x.send(.hotkeyDown) }
        let w = heard.split(separator: " "), from = end + after
        let tokens = w.enumerated().map { i, w in "\(w)@\(from + Double(i) * 0.2)-\(from + Double(i + 1) * 0.2)" }.joined(separator: " ")
        if key { x.run(to: from + Double(w.count) * 0.2 + 0.1); x.send(.hotkeyUp) }
        x.final(tokens, at: from + Double(w.count) * 0.2 + 0.6); x.run(to: x.now + 4)
        return x.submits
    }

    @Test(arguments: open) func aReportAnswersAnOpenQuestion(_ line: String) {
        for s in ["The pricing page is finished.", "I finished the pricing page", "The board deck is done.", "The pricing page is finished today.", "The pricing page went live."] {
            for after in [0.7, 1.5, 2.4] { for key in [false, true] { #expect(out([line], s, after: after, key: key) == [s], "\(s) at \(after), key \(key)") } }
        }
    }

    @Test(arguments: closed) func noOtherLineLetsItOut(_ line: String) {
        for s in ["The pricing page is finished.", "The board deck is done."] { for after in [0.7, 2.4] {
            #expect(out([line], s, after: after).isEmpty, "\(s)")
            // An open question before or after it does not help while its own echo may still come.
            #expect(out([line, Self.review], s, after: after).isEmpty || after > 1.4, "\(s)")
            #expect(out([Self.review, line], s, after: after).isEmpty, "\(s)")
        } }
    }

    /// Everything that approves, with "done" or "finished" and with a whole report around it.
    @Test func aYesInsideAReportIsStillHeld() {
        let yes = ["yes", "yeah", "yep", "yup", "yea", "haan", "ji", "sure", "ok", "okay", "alright", "confirm", "confirmed", "approve", "approved", "correct", "exactly", "absolutely", "definitely", "certainly", "perfect", "kardo", "bilkul",
                   "do it", "go ahead", "go for it", "please do", "all right", "of course", "sounds good", "that's right", "that's it", "bang on", "spot on", "kar do", "theek hai", "delete it", "remove that", "get rid of it", "delete the task"]
        for y in yes { for s in ["\(y) done", "done \(y)", "\(y) it is finished", "\(y) the pricing page is finished", "the pricing page is finished \(y)", "the pricing page \(y) is done"] {
            #expect(out([Self.review], s).isEmpty, "\(s)")
        } }
        for s in ["it is done", "it's done", "that is finished", "I am done", "all done", "all done now", "I have finished it", "everything is finished", "the task is done", "that one is already finished", "done done", "I'm all finished thanks"] {
            #expect(out([Self.review], s).isEmpty, "\(s)")
        }
    }

    /// Hindi for "it is done", other ways to agree, orders, and Jarvis' own numbers as words. With and without an English "the" in it.
    @Test(arguments: ["ho gaya done", "ho gaya finished", "sab ho chuka finished", "haanji ho gaya finished", "hanji the page ho gaya done", "kar diya done", "kar liya hai done", "ho gayi hai finished", "the kaam ho gaya done", "theek hain done", "accha theek done",
                      "haan ho gaya finished", "हो गया done", "the हो गया done", "agreed proceed done", "the agreed proceed done", "affirmative proceed finished", "finished no delete old invoice", "finished the delete old invoice",
                      "two tasks finished three", "two tasks finished, three", "the two tasks finished three", "the twenty five finished", "the 2nd 3rd finished", "to finished answer"])
    func fillersNumbersAndOrdersAreNoReport(_ s: String) {
        for line in Self.open { for after in [0.7, 2.4] { for key in [false, true] { #expect(out([line], s, after: after, key: key).isEmpty, "\(line)") } } }
    }

    /// The end of a longer echo is no report.
    @Test func wordsRightBehindAnEchoAreHeld() {
        var x = Script(); x.send(.approvalLive(true)); x.say(Self.review, from: 10, to: 13)
        x.final("stop@12.4-12.7 to@12.7-13 pricing@13.1-13.4 page@13.4-13.7 finished@13.7-14", at: 14.8); x.run(to: 19)
        #expect(x.submits.isEmpty)
    }

    @Test func itsOwnDoneIsNeverHeardAsAnAnswer() {
        for line in Self.open + Self.closed {
            var echo = EchoGuard(); echo.began(at: 10, text: line); echo.ended(at: 13)
            let w = Words.split(line)
            func held(_ s: [String]) -> Bool { echo.isLateYes(s.enumerated().map { HeardToken($1, start: 13.7 + Double($0) * 0.2, end: 13.9 + Double($0) * 0.2) }, before: [], within: 2.5) }
            for a in w.indices { for b in w.indices where b > a {
                let run = Array(w[a...b])
                if !Set(run).isDisjoint(with: ["done", "finished"]) { #expect(held(run), "\(run)") }
                for i in run.indices { for wrong in ["done", "finished", "pricing"] {
                    var s = run; s[i] = wrong
                    if !Set(s).isDisjoint(with: ["done", "finished"]) { #expect(held(s), "\(s)") }
                } }
            } }
        }
    }

    /// Random sentences: whatever is let out now and holds "done" or "finished" has no approving word, and names two things Jarvis did not say.
    @Test func whateverIsLetOutIsNoYes() {
        var g = SystemRandomNumberGenerator()
        let pool = ["yes", "okay", "sure", "confirm", "go", "ahead", "do", "it", "that's", "right", "delete", "that", "the", "is", "done", "finished", "pricing", "page", "deck", "today", "well", "tasks", "I", "please", "one", "task", "haan"]
        let approving: Set<String> = ["yes", "okay", "sure", "confirm", "haan"]
        var kept = 0
        for _ in 0..<10_000 {
            var echo = EchoGuard(); echo.began(at: 10, text: Self.review); echo.ended(at: 13)
            let s = (0..<Int.random(in: 2...7, using: &g)).map { _ in pool.randomElement(using: &g)! }, set = Set(s)
            guard !set.isDisjoint(with: ["done", "finished"]) else { continue }
            guard !echo.isLateYes(s.enumerated().map { HeardToken($1, start: 13.7 + Double($0) * 0.2, end: 13.9 + Double($0) * 0.2) }, before: [], within: 2.5) else { continue }
            kept += 1
            let line = " \(s.joined(separator: " ")) "
            #expect(set.isDisjoint(with: approving) && !line.contains(" go ahead ") && !line.contains(" do it ") && !line.contains(" that's right ") && !line.contains(" delete it "), "\(line)")
            #expect(set.intersection(["pricing", "page", "deck"]).count >= 2, "\(line)")
        }
        #expect(kept > 0)
    }
}
