import Foundation
import KitVoice
import Testing
@testable import JarvisCommands

@Suite struct DialogueTests {
    // MARK: undo
    @Test func aQuestionInBetweenDoesNotLoseTheUndo() async {
        let d = Desk(); await d.say("mute yourself")
        #expect(await d.say("what is due today") == nil); await d.say("what can you do")
        #expect(await d.say("undo")?.id == "undo"); #expect(d.host.s.speaks)
        #expect(await d.say("undo")?.spoken == DialogueLine.nothingToUndo.rawValue, "and it goes no further")
        d.dialogue.othersActed(); #expect(await d.say("undo") == nil, "a newer change of somebody else is theirs")
    }
    @Test func theNewestCommandIsTakenBackFirst() async {
        let d = Desk(); d.host.s.battery = true
        await d.say("mute yourself"); d.dialogue.othersActed(); await d.say("only answer to hey Jarvis")
        await d.say("undo"); #expect(!d.host.s.speaks, "only the newest")
    }

    @Test func aSentenceForAnotherTakesTheYesButNotTheUndo() async {
        let d = Desk(); await d.say("mute yourself"); await d.say("quit"); await d.router.leaveToOthers()
        #expect(await d.say("yes") == nil); #expect(d.host.s.quits == 0); await d.say("undo"); #expect(d.host.s.speaks)
    }

    // MARK: corrections
    @Test func noIMeantChangesTheLastCommand() async throws {
        let d = Desk()
        await d.say("quiet hours from ten to seven"); let first = d.host.s.quiet
        let r = try #require(await d.say("no, quiet hours from eleven to six")); #expect(d.host.s.quiet != first, "\(r.spoken)")
        #expect(d.host.s.quiet == QuietSpan(start: 23, end: 6), "\(r.spoken)")
        await d.say("undo"); #expect(d.host.s.quiet != first && d.host.s.quiet != QuietSpan(start: 23, end: 6), "one undo for both: back to the start")
    }
    /// The recogniser puts a full stop after the "no".
    @Test func aFullStopAfterNoIsStillACorrection() async throws {
        let d = Desk(); await d.say("quiet hours from 10 to 7."); await d.say("no. Quiet hours from 11 to 6.")
        #expect(d.host.s.quiet == QuietSpan(start: 23, end: 6))
    }
    @Test func aCorrectionOfAWriteAsksAgain() async throws {
        let d = Desk(); d.host.installed.insert("en-GB")
        await d.say("use Indian English"); await d.say("yes", .followUp); let was = d.host.s.language
        let r = try #require(await d.say("no, I meant British")); #expect(r.asks, "\(r.spoken)"); #expect(d.host.s.language == was, "nothing before the yes")
        await d.say("yes", .followUp); #expect(d.host.s.language == "en-GB")
    }
    @Test func nonsenseCorrectionsChangeNothing() async {
        let d = Desk(); await d.say("quiet hours from ten to seven"); let b = d.host.s
        await d.say("no, I meant Klingon"); #expect(d.host.s == b)
        await d.say("quiet hours from ten to seven"); #expect(await d.say("remind me to call Asha") == nil)
        #expect(await d.say("no, I meant Friday") == nil, "about the reminder"); #expect(d.host.s.quiet == b.quiet)
    }
    @Test func aCorrectionNeedsTheSameRightsAsTheCommand() async {
        let d = Desk(); await d.say("quiet hours from ten to seven"); let b = d.host.s
        await d.say("no, quiet hours from eleven to six", locked: true); #expect(d.host.s == b); await d.say("no, quiet hours from eleven to six", tainted: true); #expect(d.host.s == b)
    }

    // MARK: lists
    @Test func onlyWhatWasReadAloudCanBePointedAt() async {
        let d = Desk(); d.host.lists = [.today: ["A1", "B2", "C3", "D4", "E5"]]
        func at(_ s: String) -> [String]? { d.dialogue.resolve(s, kinds: [.task]).items?.map(\.id) }
        await d.say("read my list"); #expect(d.dialogue.justListed); #expect(at("the second one") == ["id of B2"]); #expect(at("the fifth one") == nil, "not read yet")
        await d.say("next"); #expect(at("that one") == ["id of D4"], "the one just read")
        let t = Desk(); t.host.lists = d.host.lists; await t.say("read my list", .typed)
        #expect(t.dialogue.resolve("the fifth one", kinds: [.task]).items?.map(\.id) == ["id of E5"], "on screen all are there")
    }
    @Test func lockingForgetsTheList() async {
        let d = Desk(); d.host.lists = [.today: ["A1", "B2"]]; await d.say("read my list"); await d.router.forget()
        #expect(!d.dialogue.hasList); #expect(d.dialogue.resolve("the second one").items == nil)
    }

    /// The sentence goes on to the reminder side, which must still know that a list was just read.
    @Test func aSentenceForTheOthersLeavesTheListAsItIs() async {
        let d = Desk(); d.host.lists = [.today: ["A1", "B2"]]; await d.say("read my list")
        #expect(await d.say("delete the last one") == nil); #expect(d.dialogue.justListed)
    }
    @Test func aNewListReplacesTheOldOneWhole() async {
        let d = Desk(); d.host.lists = [.today: ["A1", "B2", "C3"], .overdue: ["B2"]]
        await d.say("read my list"); await d.say("read the overdue ones")
        #expect(d.dialogue.resolve("the first one").items?.map(\.id) == ["id of B2"]); #expect(d.dialogue.resolve("the third one").items == nil)
        d.dialogue.listIsOver(); d.dialogue.named([Referent(.task, id: "id of B2", name: "B2")], listed: false)
        #expect(!d.dialogue.hasList); #expect(d.dialogue.resolve("the second one").items == nil, "an ended list does not come back")
    }
    @Test func theLastOfACutListIsAskedFor() async {
        let d = Desk(); d.host.lists = [.today: ["A1", "B2", "C3", "D4"]]
        await d.say("read my list"); #expect(d.dialogue.resolve("the last one").items == nil); await d.say("more"); #expect(d.dialogue.resolve("the last one").items?.map(\.id) == ["id of D4"])
    }
    @Test func undoAfterAPauseReachesNothingOlder() async {
        let d = Desk(); await d.say("mute yourself"); await d.router.forget()
        #expect(await d.say("undo")?.spoken == DialogueLine.nothingToUndo.rawValue); #expect(!d.host.s.speaks)
        d.dialogue.othersActed(); #expect(await d.say("undo") == nil)
        let n = Desk(); await n.router.forget(); #expect(await n.say("undo") == nil, "nothing was done here")
    }

    // MARK: Vitalis
    @Test func openingVitalisSaysOnlyACount() async {
        let d = Desk(); d.host.vitalis = .open(waiting: 2)
        #expect(await d.say("open Vitalis")?.spoken == "Vitalis is open. 2 items wait there for your click."); #expect(d.host.s.vitalis == 1)
        #expect(await d.say("undo")?.spoken.contains("only opened a window") == true)
        d.host.vitalis = .linkOff; #expect(await d.say("open vitals")?.spoken.contains("switched off") == true)
        d.host.vitalis = .notThere; #expect(await d.say("open Vitalis")?.spoken.contains("by hand") == true)
        for s in ["open Vitalis and save everything", "save it in Vitalis", "check my vitals"] { #expect(await d.say(s) == nil, "\(s)") }
    }
}
