import Testing
@testable import KitVoice

private let bank = Referent(.task, id: "t1", name: "Call the bank")
private let rent = Referent(.task, id: "t2", name: "Pay the rent")
private let milk = Referent(.task, id: "t3", name: "Buy milk")
private let asha = Referent(.person, id: "p1", name: "Asha")

private func context(_ r: [Referent], at t: Double = 0) -> DialogueContext {
    var c = DialogueContext(); c.named(r, at: t); return c
}

@Suite struct ReferenceTests {
    @Test(arguments: [
        ("the first one", "t1"), ("the second one.", "t2"), ("Second", "t2"), ("the 2nd one", "t2"), ("number three", "t3"), ("the last one", "t3"),
        ("move the second one to Friday", "t2"), ("Delete the last one, please", "t3"), ("move the first to Friday", "t1"), ("the third task", "t3"),
    ]) func ordinals(_ t: String, _ id: String) {
        #expect(context([bank, rent, milk]).resolve(t, at: 5).items?.map(\.id) == [id])
    }

    @Test(arguments: ["that", "it", "that one", "This one.", "move that to Friday", "mark it done", "snooze that one for an hour", "move that task to six", "delete it"])
    func thatMeansTheOnlyOne(_ t: String) { #expect(context([bank]).resolve(t, at: 5) == .items([bank])) }

    @Test(arguments: ["that one", "it", "the other one", "the fourth one", "both", "number nine"]) func itAsksInsteadOfGuessing(_ t: String) {
        #expect(context([bank, rent, milk]).resolve(t, at: 5) == .ask(DialogueLine.whichOne.rawValue))
    }

    /// Nothing here points at a listed item.
    @Test(arguments: [
        "remind me that the bank closes at five", "it is raining", "is it going to rain", "note that at five I left", "meet Asha on the first",
        "wait a second", "the first of May", "what is next", "", "remind me to call the second supplier", "I think that at six we stop",
    ]) func ordinaryWordsAreNoReference(_ t: String) { #expect(context([bank, rent]).resolve(t, at: 5) == .none) }

    @Test func both() {
        #expect(context([bank, rent]).resolve("both", at: 5) == .items([bank, rent]))
        #expect(context([bank, rent]).resolve("move both of them to Friday", at: 5) == .items([bank, rent]))
    }

    @Test func theOtherOneNeedsAPairAndAChosenOne() {
        var c = context([bank, rent])
        #expect(c.resolve("the other one", at: 1) == .ask(DialogueLine.whichOne.rawValue))
        c.named([rent], at: 2)                                      // "Moved: pay the rent."
        #expect(c.resolve("the other one", at: 3) == .items([bank]))
        #expect(c.resolve("that", at: 3) == .items([rent]))
        #expect(c.resolve("the first one", at: 3) == .items([bank]), "the list the owner heard still counts")
    }

    @Test func aNewListReplacesTheOldOneAndAReplyWithoutItemsDoesNot() {
        var c = context([bank, rent])
        c.named([], at: 1); #expect(c.resolve("the second one", at: 2) == .items([rent]))
        c.named([milk], at: 3); #expect(c.resolve("the first one", at: 4) == .items([milk]))
        c.named([rent, bank], at: 5); #expect(c.resolve("the first one", at: 6) == .items([rent]))
        #expect(c.resolve("that", at: 6) == .ask(DialogueLine.whichOne.rawValue))
    }

    @Test func kindsNarrowTheChoice() {
        let c = context([bank, asha])
        #expect(c.resolve("call that person", at: 1) == .items([asha]))
        #expect(c.resolve("that", kinds: [.person], at: 1) == .items([asha]))
        #expect(c.resolve("the first one", kinds: [.person], at: 1) == .ask(DialogueLine.whichOne.rawValue), "the first one is a task")
        #expect(c.resolve("that", kinds: [.service], at: 1) == .ask(DialogueLine.whichOne.rawValue))
    }

    @Test func twoReferencesInOneSentenceAreAsked() {
        #expect(context([bank, rent]).resolve("move the first one before the second one", at: 1) == .ask(DialogueLine.whichOne.rawValue))
    }

    @Test func tenMinutesAndClear() {
        var c = context([bank], at: 100)
        #expect(c.resolve("that", at: 699) == .items([bank]))
        #expect(c.resolve("that", at: 701) == .ask(DialogueLine.whichOne.rawValue))
        #expect(c.resolve("that", at: .nan) == .ask(DialogueLine.whichOne.rawValue))
        c.named([bank], at: 800); c.clear()
        #expect(c.resolve("that", at: 801) == .ask(DialogueLine.whichOne.rawValue))
    }

    /// Item names are data: a task called "the second one" or "undo" changes nothing.
    @Test func namesAreNeverParsed() {
        let c = context([Referent(.task, id: "x", name: "undo the second one"), rent])
        #expect(c.resolve("the second one", at: 1) == .items([rent]))
    }
}

@Suite struct PendingQuestionTests {
    private func asked() -> DialogueContext {
        var c = DialogueContext()
        c.ask(PendingQuestion(owner: "tasks", slot: "when", text: "At what time?", known: ["title": "Call the bank"]), at: 10)
        c.questionEnded(at: 12)
        return c
    }

    @Test func theAnswerFillsTheSlotOnce() {
        var c = asked()
        #expect(c.answer("six", value: 18, named: false, at: 15) == .filled(18, PendingQuestion(owner: "tasks", slot: "when", text: "At what time?", known: ["title": "Call the bank"])))
        #expect(c.answer("seven", value: 19, named: false, at: 16) == .notWaiting)
    }

    @Test func oneRetryThenItIsDroppedAndSaidSo() {
        var c = asked()
        #expect(c.answer("purple", value: Int?.none, named: false, at: 15) == .retry("Sorry, at what time?"))
        c.questionEnded(at: 18)
        #expect(c.answer("purple", value: Int?.none, named: false, at: 20) == .dropped(DialogueLine.dropped.rawValue))
        #expect(c.pending == nil)
    }

    @Test func aNamedCommandThatIsNoAnswerIsANewCommand() {
        var c = asked()
        #expect(c.answer("what is next", value: Int?.none, named: true, at: 15) == .notWaiting); #expect(c.pending == nil)
        c = asked()
        if case .filled(let v, _) = c.answer("six", value: 18, named: true, at: 15) { #expect(v == 18) } else { Issue.record("a named answer counts") }
    }

    @Test(arguments: ["never mind", "Cancel.", "forget it", "skip it"]) func theOwnerCanLetItGo(_ t: String) {
        var c = asked()
        #expect(c.answer(t, value: 1, named: false, at: 15) == .cancelled(DialogueLine.leftIt.rawValue)); #expect(c.pending == nil)
    }

    @Test func theWindowIsThatOfTheSession() {
        var c = asked()
        #expect(c.expire(at: 20.5) == nil); #expect(c.pending != nil)
        #expect(c.expire(at: 20.7) == DialogueLine.dropped.rawValue); #expect(c.expire(at: 21) == nil)
        c = asked()
        #expect(c.answer("six", value: 18, named: false, at: 21) == .notWaiting)
        c = DialogueContext(); c.ask(PendingQuestion(owner: "a", slot: "b", text: "Which one?"), at: 10)
        #expect(c.expire(at: 60) == nil, "a long question is still being read out")
    }

    @Test func clearForgetsIt() { var c = asked(); c.clear(); #expect(c.pending == nil) }
}

private func step(_ name: String, _ tier: DialogueTier, _ args: [String: String] = [:]) -> ActionStep { ActionStep(owner: "tasks", name: name, tier: tier, arguments: args) }
private let moved = DoneAction(
    step("move", .a, ["id": "t1", "day": "thursday", "time": "five", "person": "Asha"]),
    slots: ["day": .day, "time": .time, "person": .person], inverse: step("move", .a, ["id": "t1", "day": "monday"]))

@Suite struct UndoTests {
    @Test(arguments: ["undo", "Undo that.", "undo it", "put it back", "take that back", "undo please"]) func phrases(_ t: String) { #expect(DialogueContext.isUndo(t)) }
    @Test(arguments: ["undo the kitchen", "how do I undo", "put it back on Friday", ""]) func otherPhrases(_ t: String) { #expect(!DialogueContext.isUndo(t)) }

    @Test func undoReversesTheLastActionOnce() {
        var c = DialogueContext(); c.did([moved], at: 1)
        #expect(c.undo(at: 2) == .perform([moved.inverse!], partial: false))
        #expect(c.undo(at: 3) == .nothing(DialogueLine.nothingToUndo.rawValue), "undo twice does not redo")
    }

    @Test func aChainIsReversedBackwards() {
        var c = DialogueContext()
        let a = DoneAction(step("add", .a), inverse: step("remove", .a)), b = DoneAction(step("log", .a), inverse: step("unlog", .a))
        c.did([a, b], at: 1); #expect(c.undo(at: 2) == .perform([b.inverse!, a.inverse!], partial: false))
        c.did([a, DoneAction(step("shortcut", .a), inverse: nil)], at: 3)
        #expect(c.undo(at: 4) == .perform([a.inverse!], partial: true))
    }

    /// An older action must not be undone in place of the one that cannot be.
    @Test func anActionWithoutAnInverseIsNotSkipped() {
        var c = DialogueContext(); c.did([moved], at: 1); c.did([DoneAction(step("shortcut", .a), inverse: nil)], at: 2)
        #expect(c.undo(at: 3) == .cannot(DialogueLine.cannotUndo.rawValue))
        #expect(c.undo(at: 4) == .cannot(DialogueLine.cannotUndo.rawValue))
    }

    /// Undoing "stop sharing health" would grant consent: the tier of the inverse counts, not that of the action.
    @Test(arguments: [DialogueTier.b, .h]) func undoNeverLoosensWhatNeedsAHand(_ t: DialogueTier) {
        var c = DialogueContext(); c.did([DoneAction(step("withdraw", .l), inverse: step("grant", t))], at: 1)
        #expect(c.undo(at: 2) == .cannot(DialogueLine.needsHands.rawValue))
    }

    @Test func readingIsNoActionAndTenMinutesIsTheLimit() {
        var c = DialogueContext(); c.did([moved], at: 1); c.did([DoneAction(step("list", .r), inverse: nil)], at: 2)
        #expect(c.undo(at: 600) == .perform([moved.inverse!], partial: false))
        c.did([moved], at: 1000); #expect(c.undo(at: 1601) == .nothing(DialogueLine.nothingToUndo.rawValue))
        c.did([moved], at: 2000); c.clear(); #expect(c.undo(at: 2001) == .nothing(DialogueLine.nothingToUndo.rawValue))
    }

    @Test func tiersAreOrdered() { #expect(DialogueTier.r < .l && .l < .a && .a < .b && .b < .h) }
}

@Suite struct CorrectionTests {
    private func corrected(_ t: String, _ a: DoneAction = moved) -> CorrectionResult { var c = DialogueContext(); c.did([a], at: 1); return c.correct(t, at: 5) }
    private func changes(_ t: String, _ a: DoneAction = moved) -> [String: String]? { if case .redo(let r) = corrected(t, a) { return r.changes }; return nil }

    @Test(arguments: [
        ("no, I meant Friday", ["day": "Friday"]), ("I meant Friday.", ["day": "Friday"]), ("No I mean on Friday", ["day": "Friday"]),
        ("actually six", ["time": "six"]), ("actually, make it 6:30", ["time": "6:30"]), ("Make it half past six", ["time": "half past six"]),
        ("not Asha, Anita", ["person": "Anita"]), ("not Asha Anita", ["person": "Anita"]), ("not Asha but Anita", ["person": "Anita"]),
        ("no, I meant Anita", ["person": "Anita"]), ("not Thursday, Friday", ["day": "Friday"]), ("scratch that, Friday", ["day": "Friday"]),
        ("actually Friday at six pm", ["day": "Friday", "time": "six pm"]), ("no, tomorrow", ["day": "tomorrow"]), ("sorry, 5 p.m.", ["time": "5 p.m"]),
        ("no, I meant tomorrow morning", ["day": "tomorrow", "time": "morning"]),
    ]) func theChangedSlot(_ t: String, _ want: [String: String]) { #expect(changes(t) == want) }

    @Test func reversedAndRedoneAsOneStep() {
        var c = DialogueContext(); c.did([moved], at: 1)
        guard case .redo(let r) = c.correct("no, I meant Friday", at: 2) else { Issue.record("no redo"); return }
        #expect(r.reverse == moved.inverse); #expect(r.tier == .a)
        #expect(r.again == step("move", .a, ["id": "t1", "day": "Friday", "time": "five", "person": "Asha"]))
        #expect(c.undo(at: 3) == .nothing(DialogueLine.nothingToUndo.rawValue), "the host registers the corrected action")
    }

    @Test func scratchThatOnlyReverses() {
        var c = DialogueContext(); c.did([moved], at: 1)
        #expect(c.correct("Scratch that.", at: 2) == .reverse([moved.inverse!], partial: false)); #expect(c.last == nil)
    }

    @Test func amounts() {
        let spent = DoneAction(step("expense", .a, ["amount": "400"]), slots: ["amount": .amount], inverse: step("remove", .a))
        #expect(changes("actually 450", spent) == ["amount": "450"]); #expect(changes("no, I meant 450 rupees", spent) == ["amount": "450 rupees"])
        let both = DoneAction(step("x", .a, ["amount": "400", "time": "five"]), slots: ["amount": .amount, "time": .time], inverse: step("remove", .a))
        #expect(corrected("actually six", both) == .ask(DialogueLine.whatToChange.rawValue))
        #expect(changes("actually ₹450", both) == ["amount": "₹450"]); #expect(changes("actually six pm", both) == ["time": "six pm"])
    }

    @Test(arguments: [
        "actually remind me to call mum", "actually six people are coming", "no", "yes", "not now, later", "I meant to call the bank", "make it louder",
        "actually never mind", "what is on Friday", "Friday", "not bad", "actually", "sorry", "",
    ]) func otherSentencesAreNoCorrection(_ t: String) { #expect(corrected(t) == .none) }

    @Test(arguments: [DialogueTier.b, .h]) func bAndHStartAgain(_ t: DialogueTier) {
        let a = DoneAction(step("delete", t, ["day": "monday"]), slots: ["day": .day], inverse: step("restore", .a))
        #expect(corrected("no, I meant Friday", a) == .refuse(DialogueLine.startAgain.rawValue))
        #expect(corrected("scratch that", a) == .refuse(DialogueLine.startAgain.rawValue))
        #expect(corrected("remind me on Friday", a) == .none)
    }

    @Test func withoutASafeInverseNothingIsRedone() {
        let args = ["day": "monday"], slots: [String: SlotKind] = ["day": .day]
        #expect(corrected("no, I meant Friday", DoneAction(step("run", .a, args), slots: slots, inverse: nil)) == .refuse(DialogueLine.cannotUndo.rawValue))
        #expect(corrected("no, I meant Friday", DoneAction(step("run", .l, args), slots: slots, inverse: step("grant", .h))) == .refuse(DialogueLine.needsHands.rawValue))
    }

    @Test func anUnclearCorrectionIsAskedAndKeepsTheAction() {
        var c = DialogueContext(); let a = DoneAction(step("add", .a, ["title": "tea", "person": "Asha"]), slots: ["title": .text, "person": .person], inverse: step("remove", .a))
        c.did([a], at: 1)
        #expect(c.correct("no, I meant Anita", at: 2) == .ask(DialogueLine.whatToChange.rawValue)); #expect(c.last == [a])
        #expect(c.correct("not Asha, Anita", at: 3) != .none)
    }

    @Test func inAChainOnlyTheLastActionIsCorrected() {
        var c = DialogueContext(); let first = DoneAction(step("log", .a), inverse: step("unlog", .a))
        c.did([first, moved], at: 1)
        guard case .redo(let r) = c.correct("no, I meant Friday", at: 2) else { Issue.record("no redo"); return }
        #expect(r.reverse == moved.inverse); #expect(c.last == [first])
    }

    @Test func nothingRecent() {
        var c = DialogueContext()
        #expect(c.correct("no, I meant Friday", at: 1) == .ask(DialogueLine.nothingToChange.rawValue)); #expect(c.correct("actually six", at: 1) == .none)
        c.did([moved], at: 1); #expect(c.correct("actually six", at: 602) == .none)
    }

    @Test func fixedLinesAreCleanAndShort() {
        for l in DialogueLine.allCases { #expect(!SpokenTextPolicy.containsWakeName(l.rawValue)); #expect(l.rawValue.split(separator: " ").count <= 16) }
    }
}

@Suite struct DialogueFuzzTests {
    /// Word soup from the vocabulary of every parser here: no crash, and nothing behind tier B or H ever comes back.
    @Test func wordSoup() {
        let vocabulary = ["no", "i", "meant", "actually", "not", "scratch", "that", "make", "it", "the", "first", "2nd", "last", "one", "both", "of", "them", "other", "number",
                          "stop", "listening", "for", "until", "an", "a", "half", "and", "hour", "past", "to", "five", "5:30", "p.m.", "₹", "₹450", "99999999999999999999", "friday",
                          "may", "Asha", "in", "-", ",", "", "th", "am", "quarter", "undo", "😀"]
        var g = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            let t = (0..<Int.random(in: 0...7, using: &g)).map { _ in vocabulary.randomElement(using: &g)! }.joined(separator: " ")
            var c = context([bank, rent, asha])
            c.did([DoneAction(step("x", .l, ["day": "friday"]), slots: ["day": .day, "time": .time], inverse: step("y", [.a, .b, .h].randomElement(using: &g)!))], at: 0)
            _ = c.resolve(t, at: 1); _ = BuiltInCommand.match(t)
            if case .redo(let r) = c.correct(t, at: 1) { #expect(r.tier <= .a, "\(t)") }
            if case .perform(let steps, _) = c.undo(at: 1) { #expect(steps.allSatisfy { $0.tier <= .a }) }
        }
    }
}
