import Testing
import Foundation
import KitVoice
@testable import JarvisCommands

@Suite struct CommandTests {
    /// Says a phrase and, for an A action, "yes".
    func perform(_ d: Desk, _ e: CatalogEntry, _ phrase: String) async -> CommandReply? {
        let r = await d.say(phrase)
        return e.tier == .A && r?.asks == true ? await d.say("yes", .followUp) : r
    }
    func ready(_ d: Desk, for id: String) {
        d.host.lists = [.overdue: ["Pay rent", "Call Asha"], .today: ["Gym"], .done: ["Mail"]]
        switch id {
        case "speech.on": d.host.s.speaks = false
        case "battery.off": d.host.s.battery = true
        case "wake.plain": d.host.s.hey = true
        case "speech_model.download": d.host.installed = []
        case "model.withhold": d.host.s.allowed = ["finance", "general", "health", "relationship", "startup"]
        default: break
        }
    }

    @Test(arguments: CatalogTests.mine.filter { $0.tier == .L || $0.tier == .A }) func everyChangeIsUndoneOrSaysWhyNot(_ e: CatalogEntry) async throws {
        for p in e.phrases {
            let d = Desk(); ready(d, for: e.id)
            if p == "normal speed" { d.host.s.pace = .slow }
            var before = d.host.s
            _ = await perform(d, e, p)
            let after = d.host.s
            if e.id == "voice.change" { continue }                  // a dialogue, tested below
            #expect(after != before, "\(p) did nothing")
            let u = try #require(await d.say("undo"), "\(p)"); #expect(u.id == "undo")
            let oneWay: Set = ["lock.down", "lock.siblings", "lock.approvals", "model.withhold", "permissions.open", "speech_model.download", "data.backup", "health.open", "app.quit", "app.restart"]
            if e.id == "language" { before.downloads = after.downloads }       // what was fetched stays; the switch must not follow
            #expect((d.host.s == before) != oneWay.contains(e.id), "\(p)")
            let state = d.host.s
            #expect(await d.say("undo")?.spoken == (oneWay.contains(e.id) ? u.spoken : DialogueLine.nothingToUndo.rawValue)); #expect(d.host.s == state, "undo twice does not redo")
        }
    }
    @Test(arguments: CatalogTests.mine.filter { $0.tier == .R || $0.tier == .H }) func readingAndHandsOnlyChangeNothing(_ e: CatalogEntry) async throws {
        for p in e.phrases {
            for t in CommandTrigger.allCases {
                let d = Desk(); ready(d, for: e.id); let before = d.host.s
                let r = try #require(await d.say(p, t))
                var after = d.host.s; after.panel = before.panel; after.setup = before.setup
                #expect(after == before); #expect(!r.asks || e.id == "list.read")
                if e.tier == .H { #expect(r.spoken == e.wayOut) }
            }
        }
    }
    @Test func aFailedChangeIsNeverReportedAsDone() async throws {
        for e in CatalogTests.mine where (e.tier == .L || e.tier == .A) && !["speech.off", "speech.on", "speech.pace", "voice.change", "app.quit", "app.restart", "speech_model.download"].contains(e.id) {
            let d = Desk(); ready(d, for: e.id); d.host.failing = true
            let r = try #require(await perform(d, e, e.phrases[0]))
            #expect(r.spoken.contains("could not") || r.spoken.contains("did not"), "\(e.id): \(r.spoken)")
        }
    }
    @Test(arguments: [("playing Jarvis is fine", "wake.plain"), ("you can drop the hay", "wake.plain"), ("do you start a login", "login.check"), ("started login", "login.change"), ("lockdown", "lock.down"), ("show advice set up", "window.setup"), ("close advice set-up", "window.setup"), ("back-up my data", "data.backup"), ("quiet hours from 10 to 7", "quiet.times"), ("only answer to, hey, Jarvis.", "wake.strict")])
    func misheardCommandsAreTaken(_ c: (String, String)) async throws {
        let d = Desk(); d.host.s.hey = true
        #expect(try #require(await d.say(c.0)).id == c.1)
    }

    @Test func noLineSaysTheName() async {
        for e in CatalogTests.mine {
            for p in e.phrases {
                let d = Desk(); ready(d, for: e.id)
                for r in [await d.say(p), await d.say("yes", .followUp), await d.say("undo")].compactMap({ $0 }) { #expect(!SpokenTextPolicy.containsWakeName(r.spoken), "\(r.spoken)") }
            }
        }
    }

    // Settings
    @Test(arguments: [("quiet hours from ten to seven", 22, 7), ("quiet hours from 10:00 to 7:00", 22, 7), ("set quiet hours from 10 p.m. to 6 a.m.", 22, 6), ("quiet hours from eleven until eight", 23, 8),
                      ("quiet hours 10-7", 22, 7), ("quiet hours from midnight to nine", 0, 9), ("quiet hours between 22 and 6", 22, 6), ("my quiet hours from one to six", 1, 6), ("quiet hours from 1 pm to 3 pm", 13, 15),
                      ("quiet hours from ten at night to seven in the morning", 22, 7), ("quiet hours from twelve to six", 0, 6)])
    func quietHours(_ s: String, _ from: Int, _ to: Int) async { let d = Desk(); await d.say(s); #expect(d.host.s.quiet == QuietSpan(start: from, end: to)) }
    @Test func quietHoursWithMinutes() async throws {
        for (s, q, line) in [("quiet hours from half past ten to seven", QuietSpan(start: 22, startMinute: 30, end: 7), "10:30 PM"), ("quiet hours from eleven to six thirty", QuietSpan(start: 23, end: 6, endMinute: 30), "6:30 AM"), ("quiet hours from 9.45 pm to 6:15 am", QuietSpan(start: 21, startMinute: 45, end: 6, endMinute: 15), "9:45 PM")] {
            let d = Desk(), r = try #require(await d.say(s)); #expect(d.host.s.quiet == q && r.spoken.contains(line), "\(s): \(r.spoken)")
        }
    }
    @Test(arguments: ["quiet hours from ten seventy to seven", "quiet hours from ten to ten pm", "quiet hours from 25 to 7", "quiet hours from Friday to Monday", "quiet hours from 14 am to 3"])
    func oddQuietHoursChangeNothing(_ s: String) async throws { let d = Desk(); let r = try #require(await d.say(s)); #expect(d.host.s == .init()); #expect(r.spoken.contains("Nothing was changed")) }

    @Test func choosingAVoice() async throws {
        let d = Desk()
        #expect(try #require(await d.say("change your voice")).spoken == "I have Ava, Karen and Moira. Which one?")
        let r = try #require(await d.say("the second one", .followUp)); #expect(d.host.s.voice == "karen"); #expect(r.spoken.hasPrefix("This is Karen") && r.asks)
        await d.say("Moira", .followUp); #expect(d.host.s.voice == "moira", "another one can be tried")
        await d.say("go back", .followUp); #expect(d.host.s.voice == "sam")
        #expect(await d.say("the second one") == nil, "over once it is decided")
        await d.say("change your voice"); await d.say("the last one", .followUp); await d.say("keep it", .followUp); #expect(d.host.s.voice == "moira")
        await d.say("undo"); #expect(d.host.s.voice == "sam")
        await d.say("change your voice"); await d.say("never mind", .followUp); #expect(d.host.s.voice == "sam")
        await d.say("change your voice"); #expect(await d.say("add milk") == nil); #expect(await d.say("the first one") == nil, "something else was said in between")
        d.host.others = []; #expect(await d.say("change your voice")?.asks == false)
    }
    @Test func languageAsksForTheDownloadItNeeds() async throws {
        let d = Desk()
        #expect(try #require(await d.say("use British English")).spoken.contains("download")); await d.say("yes", .followUp)
        #expect(d.host.s.downloads == ["en-GB"] && d.host.s.switchAfterDownload == "en-GB" && d.host.s.language == "en-US")
        await d.say("use Indian English"); await d.say("yes", .followUp); #expect(d.host.s.language == "en-IN")
        #expect(try #require(await d.say("use Indian English")).asks == false)
    }

    // Safety
    @Test func withdrawingNamesWhatIsLeft() async throws {
        let d = Desk()
        #expect(try #require(await d.say("stop sharing my spending with the model")).spoken.contains("general notes and reminders and startup"))
        #expect(d.host.s.allowed == ["general", "startup"])
        #expect(try #require(await d.say("don't share anything with the model")).spoken.contains("see nothing")); #expect(d.host.s.allowed.isEmpty)
    }
    /// Restrict free, loosen confirmed or by hand: no single wake-word sentence loosens anything.
    @Test func noSentenceAloneLoosens() async {
        for e in CatalogTests.mine { for p in e.phrases {
            let d = Desk(); d.host.s.battery = false; d.host.s.hey = true; d.host.s.allowed = []; let b = d.host.s
            await d.say(p)
            let s = d.host.s
            #expect(!s.battery && s.hey && s.allowed.isEmpty && s.language == b.language && s.quits == 0 && s.restarts == 0 && s.downloads.isEmpty, "\(p)")
        } }
    }

    // System
    @Test func readingAList() async throws {
        let d = Desk(); d.host.lists = [.overdue: (1...8).map { "Item \($0)" }]
        #expect(try #require(await d.say("read the overdue ones")).spoken == "8 overdue: Item 1; Item 2; Item 3; and 5 more. Say more.")
        #expect(try #require(await d.say("next", .followUp)).spoken == "Item 4; and 4 more. Say more.")
        d.host.said = "Item 4; and 4 more. Say more."
        #expect(try #require(await d.say("say that again")).spoken == d.host.said); #expect(try #require(await d.say("slower")).spoken.hasPrefix("Slower now. Item 4")); #expect(d.host.s.pace == .slow)
        d.host.said = "Slower now. Item 4."; #expect(try #require(await d.say("normal speed")).spoken == "Normal speed. Item 4.")
        #expect(try #require(await d.say("more")).spoken.hasPrefix("Item 5; Item 6; Item 7; and 1 more"))
        let last = try #require(await d.say("the rest")); #expect(last.spoken == "Item 8." && !last.asks); #expect(await d.say("more")?.spoken == "That was the last one.")
        #expect(await d.say("add milk") == nil); #expect(await d.say("more") == nil, "'more' belongs to others again")
        await d.say("read the overdue ones"); d.clock.time += 700; #expect(await d.say("more") == nil)
        #expect(try #require(await d.say("read the done ones")).spoken == "Nothing done today.")
    }
    /// The recogniser may write one short "more" twice; other words are not read as "more".
    @Test func moreHeardTwiceIsMore() async throws {
        let d = Desk(); d.host.lists = [.overdue: (1...8).map { "Item \($0)" }]
        await d.say("read the overdue ones")
        #expect(try #require(await d.say("More. More.", .followUp)).spoken.hasPrefix("Item 4; Item 5; Item 6"))
        #expect(await d.say("more money", .followUp) == nil)
    }
    @Test func aTitleIsNeverACommand() async throws {
        let d = Desk(); d.host.lists = [.overdue: ["lock down", "quit", "yes"]]
        let before = d.host.s; await d.say("read the overdue ones"); #expect(d.host.s == before)
    }
    @Test func hideItMeansThePanelOnlyAfterItWasShown() async {
        let d = Desk(); #expect(await d.say("hide it") == nil)
        await d.say("show the panel"); #expect(d.host.s.panel); await d.say("hide it"); #expect(!d.host.s.panel)
    }
    @Test func whatWasHeardAndUsed() async throws {
        let d = Desk(); d.host.heard = .words("remind me to call Asha"); #expect(await d.say("what did you hear")?.spoken == "I heard: \"remind me to call Asha\".")
        d.host.heard = .privateWords; #expect(await d.say("what did you hear")?.spoken.contains("private") == true)
        d.host.use = AdviceUse(used: ["general": 2, "startup": 1], heldBack: ["health": 1])
        #expect(await d.say("what did you use for that")?.spoken == "For the last advice I used 2 from general notes and reminders and 1 from startup. Held back: 1 from health.")
    }
    @Test func theSelfCheckSaysWhatIsWrong() async throws {
        let d = Desk(); d.host.model = .silent; d.host.granted = [.notifications]; d.host.s.speaks = false
        let r = try #require(await d.say("are you all right")).spoken
        #expect(r.contains("does not answer") && r.contains("missing microphone and speech recognition") && r.contains("My voice is off"))
    }
}

@Suite struct RouterTests {
    /// "Up" is a short word: the recogniser wrote "of" for it.
    @Test(arguments: ["is the model up", "Is the model of?", "is the model app", "is your model up right now", "is the model on", "is the AI model running", "is the model down", "does the model answer", "check the model"])
    func theModelIsAskedAndNotTheWeb(_ s: String) async throws {
        let d = Desk(); d.host.model = .ready
        #expect(try #require(await d.say(s), "\(s)").spoken == "The model answers.")
    }
    @Test(arguments: ["is the model of the car new", "what is the model of my phone", "is the model up for sale", "check the model of the pump"])
    func anotherModelIsNotMine(_ s: String) async { let d = Desk(); #expect(await d.say(s) == nil, "\(s)") }
    @Test func aWriteWaitsForYes() async throws {
        let d = Desk()
        let q = try #require(await d.say("keep listening on battery")); #expect(q.asks && q.spoken.hasSuffix(" Shall I?")); #expect(!d.host.s.battery)
        await d.say("yes", .followUp); #expect(d.host.s.battery)
        #expect(await d.say("yes", .followUp)?.spoken == CommandRouter.nothingAsked, "one yes, one action")
        #expect(await d.say("keep listening on battery")?.asks == false)
    }
    @Test func noOrSomethingElseEndsTheQuestion() async {
        let d = Desk()
        await d.say("quit"); #expect(await d.say("no", .followUp)?.spoken == CommandRouter.left); #expect(await d.say("yes")?.spoken == CommandRouter.nothingAsked)
        for said in ["cancel that", "cancel it", "stop that", "no, that's okay", "No that’s fine.", "no, don't"] { await d.say("quit"); #expect(await d.say(said, .followUp)?.spoken == CommandRouter.left, "\(said)") }
        await d.say("quit"); #expect(await d.say("remind me to call Asha") == nil); #expect(await d.say("yes") == nil)
        await d.say("quit"); d.clock.time += 60; #expect(await d.say("yes")?.spoken == CommandRouter.nothingAsked, "too late")
        #expect(d.host.s.quits == 0)
    }
    /// Others behind the router wait for a "yes" too ("forget everything about Asha"). One said to a command must never reach them.
    @Test(arguments: ["yes", "ok", "sure", "haan", "do it"]) func aYesAfterACommandNeverReachesTheOthers(_ yes: String) async throws {
        let d = Desk()
        await d.say("quit"); d.clock.time += 60
        #expect(try #require(await d.say(yes)).spoken == CommandRouter.nothingAsked)      // the question had run out
        await d.say("read my list"); #expect(await d.say(yes) != nil); #expect(await d.say(yes) != nil)
        #expect(await d.say("remind me to call Asha") == nil); #expect(await d.say(yes) == nil)     // now it is theirs
        #expect(d.host.s.quits == 0)
    }
    @Test func aDoubtfulYesDoesNotCount() async {
        let bad: [(Desk) async -> CommandReply?] = [
            { await $0.say("yes", .followUp, confidence: 0.3) }, { await $0.say("yes", .followUp, confidence: nil) }, { await $0.say("yes", .followUp, began: 1) },
            { await $0.say("yes", .followUp, noisy: true) }, { await $0.say("yes", locked: true) }, { await $0.say("yes", locked: nil) }, { await $0.say("yes", inCall: true) }, { await $0.say("yes", inCall: nil) },
            { await $0.say("yes", kill: true) }, { await $0.say("yes", approvals: false) }, { await $0.say("yes", tainted: true) }]
        for (i, f) in bad.enumerated() { let d = Desk(); await d.say("quit"); #expect(await f(d) != nil, "\(i): it must not go on to anybody else"); #expect(d.host.s.quits == 0, "\(i)") }
        let d = Desk(); await d.say("quit"); await d.say("yes", .followUp, confidence: 0.1); await d.say("yes", .followUp); #expect(d.host.s.quits == 1, "one more try")
        let e = Desk(); await e.say("quit"); for _ in 0..<2 { await e.say("yes", .followUp, confidence: 0.1) }; #expect(await e.say("yes", .followUp)?.spoken == CommandRouter.nothingAsked); #expect(e.host.s.quits == 0)
        let n = Desk(); await n.say("quit"); await n.say("yes", .wakeWord, noisy: true); #expect(n.host.s.quits == 1, "with the name it counts in noise")
    }
    @Test func theQuestionIsNotEvenAskedWhenYesCannotCount() async {
        for f: (Desk) async -> CommandReply? in [{ await $0.say("quit", kill: true) }, { await $0.say("quit", approvals: false) }, { await $0.say("quit", locked: nil) }, { await $0.say("quit", inCall: nil) }, { await $0.say("quit", tainted: true) }] {
            #expect(await f(Desk())?.asks == false)
        }
        let d = Desk(); await d.say("quit", .typed, locked: nil, inCall: nil, approvals: false); await d.say("yes", .typed, locked: nil, inCall: nil, approvals: false); #expect(d.host.s.quits == 1, "the keyboard is a hand")
    }
    @Test func aLockedScreenAllowsOnlyLockingDown() async {
        let d = Desk(); d.host.lists = [.overdue: ["Secret"]]
        #expect(await d.say("read the overdue ones", locked: true)?.spoken.contains("Secret") == false)
        await d.say("mute yourself", locked: true); #expect(d.host.s.speaks); await d.say("lock down", locked: true); #expect(d.host.s.restricted == [.lockdown])
        let u = Desk(); await u.say("mute yourself"); await u.say("undo", locked: true); #expect(!u.host.s.speaks)
    }
    @Test func foreignWordsOnlyRead() async {
        for e in CatalogTests.mine where e.tier > .R { let d = Desk(); d.host.s.battery = true; let b = d.host.s; await d.say(e.phrases.first ?? "", tainted: true); await d.say("yes", tainted: true); #expect(d.host.s == b, "\(e.id)") }
    }
    @Test func tiersAboveTheTriggerAndUnknownPlansAreRefused() async {
        struct Odd: Command { let id: String; func match(_ t: String, context: CommandContext) -> CommandPlan? { t == "go" ? CommandPlan(id) { h in await h.quit(); return CommandResult("done") } : nil } }
        // B from the wake word, H from anywhere, planned, not in the catalog, and A without a question.
        for id in ["reminders.delete", "unlock", "services.status", "nonsense", "app.quit"] {
            for t in CommandTrigger.allCases { let d = Desk([Odd(id: id)]); await d.say("go", t); await d.say("yes", t); #expect(d.host.s.quits == 0, "\(id) \(t)") }
        }
    }
    @Test func aQuestionIsAnsweredTheWayItWasAsked() async {
        let d = Desk(); await d.say("quit", .typed); await d.say("yes", .followUp); #expect(d.host.s.quits == 0)
        await d.say("quit"); await d.say("yes", .typed); #expect(d.host.s.quits == 0)
        await d.say("quit", .typed); await d.say("yes", .typed); #expect(d.host.s.quits == 1)
    }
    @Test func aSecondUndoAfterALockdownReachesNothingOlder() async {
        let d = Desk(); await d.say("lock down")
        for _ in 0..<2 { #expect(await d.say("undo")?.id == "undo") }
    }
    @Test func undoGoesBackOnlyToWhatWasJustDone() async {
        let d = Desk(); #expect(await d.say("undo") == nil)
        await d.say("mute yourself"); #expect(await d.say("done with the report") == nil); d.dialogue.othersActed()
        #expect(await d.say("undo") == nil, "that undo means the report"); #expect(!d.host.s.speaks)
        await d.say("save battery"); await d.say("only answer to hey Jarvis"); d.clock.time += 601; #expect(await d.say("undo") == nil)
        await d.say("lock down"); #expect(await d.say("undo")?.spoken.contains("Only your hands") == true)
    }
    @Test func theRouterForgetsOnRequest() async { let d = Desk(); await d.say("quit"); await d.router.forget(); await d.say("yes"); #expect(d.host.s.quits == 0) }

    @Test func talkInTheRoomDoesNothing() async {
        let d = Desk(); let b = d.host.s
        for s in ["and then he said lock down the building right this minute", "the model can see right through you", "quit your job and come with me", "we should all save battery life on this planet",
                  "you can change your voice but not your face", "yes", "no", "keep it", "the second one", "undo"] { #expect(await d.say(s, .followUp) == nil, "\(s)") }
        #expect(d.host.s == b)
    }
}

extension CommandTests {
    @Test func takingAwayWhatWasNeverSharedIsNotReportedAsDone() async throws {
        let d = Desk(); d.host.s.allowed = ["general", "startup"]
        let line = try #require(await d.say("stop sharing finance with the model")).spoken
        #expect(!line.contains("Done") && line.contains("Nothing changed"), "\(line)")
    }
}
