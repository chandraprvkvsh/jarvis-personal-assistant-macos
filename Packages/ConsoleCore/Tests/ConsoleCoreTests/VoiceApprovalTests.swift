import Foundation
import Testing
import KitAdvice
@testable import ConsoleCore

@Suite final class VoiceApprovalTests {
    let ok = ApprovalConditions(killSwitchOn: false, screenLocked: false, inCall: false, halfDuplex: true, headphonesVerified: false,
                                voiceApprovalsEnabled: true, trigger: .pushToTalk)

    func makeManager(_ clock: TestClock, seed: UInt64 = 7) -> VoiceApprovalManager {
        VoiceApprovalManager(now: { clock.t }, rng: AnyRandom(SeededRNG(seed: seed)))
    }

    func action(_ tool: String, _ dc: ActionDataClass = .general, origin: String? = "router", id: String = "a1") -> ProposedAction {
        ProposedAction(approvalID: id, tool: tool, dataClass: dc, origin: origin, preview: "Add task: call the bank", argsDigest: "d-\(id)")
    }

    /// Extract the two code words from a class B read-back (test-only; production never parses its own read-back).
    func code(_ readback: String) -> (String, String) {
        let tail = readback.components(separatedBy: "followed by the code: ").last!.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let w = tail.split(separator: " ").map(String.init)
        return (w[0], w[1])
    }

    // MARK: a read-back that was cut

    @Test func testACutReadbackApprovesNothingAndSaysSo() throws {
        for tool in ["notes.quick_note", "momentum.add_task"] {
            let clock = TestClock(), m = makeManager(clock)
            guard case .spoken(let cid, let readback, let cls) = m.offer(action(tool), conditions: ok) else { Issue.record("not offered: \(tool)"); continue }
            m.readbackCancelled(challengeID: cid)
            m.readbackFinished(challengeID: cid, at: clock.t)       // a late "finished" opens no window either
            clock.advance(2)
            let answer = cls == .b ? { let c = code(readback); return "confirm \(c.0) \(c.1)" }() : "yes"
            #expect(m.heard(answer, startedAt: clock.t, confidence: 0.9, conditions: ok) == .say(VoiceApprovalManager.leftOnScreen, reason: "cut"))
            #expect(!m.hasLiveChallenge)
            #expect(m.heard(answer, startedAt: clock.t, confidence: 0.9, conditions: ok) == .notForUs)
        }
    }

    @Test func testACutReadbackStillTakesANo() {
        for (word, result) in [("no", HeardResult.rejected(approvalID: "a1")), ("cancel", .cancelled(approvalID: "a1"))] {
            let clock = TestClock(), m = makeManager(clock)
            guard case .spoken(let cid, _, _) = m.offer(action("notes.quick_note"), conditions: ok) else { Issue.record(); return }
            m.readbackCancelled(challengeID: cid)
            #expect(m.heard(word, startedAt: clock.t, confidence: 0.9, conditions: ok) == result)
        }
    }

    @Test func testAReadbackHeardToItsEndIsNotCutAfterwards() {
        let clock = TestClock(), m = makeManager(clock)
        guard case .spoken(let cid, _, _) = m.offer(action("notes.quick_note"), conditions: ok) else { Issue.record(); return }
        m.readbackFinished(challengeID: cid, at: clock.t)
        m.readbackCancelled(challengeID: cid)
        clock.advance(1)
        #expect(m.heard("yes", startedAt: clock.t, confidence: 0.9, conditions: ok) == .approved(approvalID: "a1", argsDigest: "d-a1"))
    }

    // MARK: classes

    @Test func testHealthIsPhysicalOnlyWhateverTheTool() {
        for tool in ["notes.quick_note", "momentum.add_reminder", "vitalis.quick_log", "anything"] {
            #expect(VoiceApprovalPolicy.voiceClass(tool: tool, dataClass: .health, origin: "router") == .physical, Comment(rawValue: tool))
            #expect(VoiceApprovalPolicy.voiceClass(tool: tool, dataClass: .mentalHealth, origin: "router") == .physical, Comment(rawValue: tool))
            #expect(VoiceApprovalPolicy.voiceClass(tool: tool, dataClass: .desktop, origin: "router") == .physical, Comment(rawValue: tool))
        }
    }

    @Test func testReminderClassAOnlyWhenOwnerAsked() {
        #expect(VoiceApprovalPolicy.voiceClass(tool: "momentum.add_reminder", dataClass: .general, origin: "remind") == .a)
        #expect(VoiceApprovalPolicy.voiceClass(tool: "momentum.add_reminder", dataClass: .general, origin: "planner") == .physical)
        #expect(VoiceApprovalPolicy.voiceClass(tool: "momentum.add_reminder", dataClass: .general, origin: nil) == .physical)
    }

    @Test func testEveningAnswerClassAOnlyFromTheEveningPath() {
        #expect(VoiceApprovalPolicy.voiceClass(tool: "rituals.evening_answer", dataClass: .general, origin: "evening") == .a)
        for o in ["evening_private", "router", "remind", "planner", nil] as [String?] {
            #expect(VoiceApprovalPolicy.voiceClass(tool: "rituals.evening_answer", dataClass: .general, origin: o) == .physical, "\(o ?? "nil")")
        }
        #expect(VoiceApprovalPolicy.voiceClass(tool: "rituals.evening_answer", dataClass: .health, origin: "evening") == .physical)
        // "evening" is not an owner origin for any other tool
        #expect(VoiceApprovalPolicy.voiceClass(tool: "momentum.add_reminder", dataClass: .general, origin: "evening") == .physical)
    }

    @Test func testVoiceTableMatchesKitAdvice() {
        #expect(Set(VoiceApprovalPolicy.table.keys) == Set(LogIntent.voiceClass.keys))
        for (tool, cls) in VoiceApprovalPolicy.table {
            #expect(cls.rawValue == LogIntent.voiceClass[tool], Comment(rawValue: tool))
        }
    }

    @Test func testConsoleConsentAndUnknownToolsNeverVoice() {
        for t in ["console.stop", "console.start", "desk.open", "advice.setup", "consent.grant", "kill_switch.off", "made.up"] {
            #expect(VoiceApprovalPolicy.voiceClass(tool: t, dataClass: .general, origin: "router") == .physical, Comment(rawValue: t))
        }
    }

    @Test func testOfferRefusedWhenConditionsUnknownOrUnsafe() {
        let clock = TestClock(); let m = makeManager(clock)
        var c = ok; c.screenLocked = nil
        #expect(m.offer(action("notes.quick_note"), conditions: c) == .physicalOnly(reason: "I can't tell if it's safe to approve by voice."))
        c = ok; c.killSwitchOn = true
        if case .spoken = m.offer(action("notes.quick_note"), conditions: c) { Issue.record("kill switch must block voice approval") }
        c = ok; c.halfDuplex = false
        if case .spoken = m.offer(action("notes.quick_note"), conditions: c) { Issue.record("full duplex on speakers must not get voice approval") }
    }

    // MARK: class A

    @Test func testClassAYesInsideWindowApproves() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken(let cid, let rb, .a) = m.offer(action("notes.quick_note"), conditions: ok) else { Issue.record(); return }
        #expect(rb.hasSuffix("?") && !rb.lowercased().contains("yes"), "\(rb)")
        clock.advance(2); m.readbackFinished(challengeID: cid, at: clock.t)
        clock.advance(1)
        #expect(m.heard("yes", startedAt: clock.t - 0.5, confidence: 0.9, conditions: ok) == .approved(approvalID: "a1", argsDigest: "d-a1"))
        #expect(!m.hasLiveChallenge, "single use")
    }

    /// The question holds no word that approves, whatever the name of the thing is. What is left in it ("yeah") counts for nobody.
    @Test func testTheReadbackCanNeverAnswerItself() {
        for title in ["Say yes to Raj", "Yes Bank, confirm the card", "Approve Yes, delete it", "Yeah Yep playlist"] {
            let clock = TestClock(), m = makeManager(clock)
            var a = action("notes.quick_note"); a.preview = "Shall I delete \"\(title)\""
            guard case .spoken(let cid, let rb, .a) = m.offer(a, conditions: ok) else { Issue.record(); return }
            #expect(rb.hasPrefix("Shall I delete") && rb.hasSuffix("?"), "\(rb)")
            m.readbackFinished(challengeID: cid, at: clock.t); clock.advance(1)
            let w = rb.split(separator: " ").map(String.init)
            for i in w.indices { for j in i..<w.count {
                let n = makeManager(clock); guard case .spoken(let c, _, _) = n.offer(a, conditions: ok) else { Issue.record(); return }
                n.readbackFinished(challengeID: c, at: clock.t - 1)
                if case .approved = n.heard(w[i...j].joined(separator: " "), startedAt: clock.t, confidence: 0.99, conditions: ok) { Issue.record("\(w[i...j]) approved \(rb)") }
            } }
            #expect(m.heard("yes", startedAt: clock.t, confidence: 0.9, conditions: ok) == .approved(approvalID: "a1", argsDigest: "d-a1"), "the owner still can")
        }
    }

    @Test func testAnswerBeforeReadbackFinishedIsSwallowedAsEcho() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken = m.offer(action("notes.quick_note"), conditions: ok) else { Issue.record(); return }
        // No readbackFinished yet: the window is closed. "yes" is swallowed (never reaches the model) and approves nothing.
        #expect(m.heard("yes", startedAt: clock.t, confidence: 0.99, conditions: ok) == .swallowed(reason: "early"))
        #expect(m.hasLiveChallenge)
    }

    @Test func testSpeechStartedInsideTheOpenDelayIsEarly() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken(let cid, _, _) = m.offer(action("notes.quick_note"), conditions: ok) else { Issue.record(); return }
        m.readbackFinished(challengeID: cid, at: clock.t)
        #expect(m.heard("yes", startedAt: clock.t + 0.2, confidence: 0.99, conditions: ok) == .swallowed(reason: "early"))
    }

    // MARK: class B

    /// The right code without the talk key (wake word, follow-up window, unknown) approves nothing and uses up no attempt.
    @Test func testClassBNeedsTheTalkKey() {
        for t in [VoiceTrigger.wakeWord, .followUp, nil] as [VoiceTrigger?] {
            let clock = TestClock(); let m = makeManager(clock)
            guard case .spoken(let cid, let rb, .b) = m.offer(action("momentum.mark_done"), conditions: ok) else { Issue.record(); return }
            #expect(!rb.contains("talk key"), "a key turn keeps the Linux read-back")
            let (a, b) = code(rb)
            m.readbackFinished(challengeID: cid, at: clock.t); clock.advance(2)
            var c = ok; c.trigger = t
            for _ in 0..<3 {
                #expect(m.heard("confirm \(a) \(b)", startedAt: clock.t, confidence: 0.9, conditions: c)
                        == .say(VoiceApprovalManager.needsTalkKey, reason: "needs_hotkey"))
            }
            #expect(m.heard("confirm \(a) \(b)", startedAt: clock.t, confidence: 0.9, conditions: ok) == .approved(approvalID: "a1", argsDigest: "d-a1"))
        }
    }

    /// Our own hint, heard back, is not an answer.
    @Test func testTheTalkKeyHintIsNotAnAnswer() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken(let cid, _, .b) = m.offer(action("momentum.mark_done"), conditions: ok) else { Issue.record(); return }
        m.readbackFinished(challengeID: cid, at: clock.t); clock.advance(2)
        #expect(m.heard(VoiceApprovalManager.needsTalkKey, startedAt: clock.t, confidence: 0.9, conditions: ok) == .notForUs)
    }

    @Test func testClassBReadbackNeverContainsTheAnswerAsOneRun() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken(_, let rb, .b) = m.offer(action("momentum.mark_done"), conditions: ok) else { Issue.record(); return }
        let (a, b) = code(rb)
        #expect(!rb.lowercased().contains("confirm \(a) \(b)"), "a replayed tail of the read-back must not be a valid answer")
        #expect(ApprovalWords.words.contains(a) && ApprovalWords.words.contains(b) && a != b)
    }

    @Test func testClassBCorrectCodeApprovesWrongCodeRejectsAfterTwoAttempts() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken(let cid, let rb, .b) = m.offer(action("momentum.mark_done"), conditions: ok) else { Issue.record(); return }
        let (a, b) = code(rb)
        m.readbackFinished(challengeID: cid, at: clock.t); clock.advance(1)
        let wrong = ApprovalWords.words.first { $0 != a && $0 != b }!
        #expect(m.heard("confirm \(wrong) \(b)", startedAt: clock.t, confidence: 0.9, conditions: ok) == .say(VoiceApprovalManager.noMatch, reason: "mismatch"))
        #expect(m.heard("confirm \(a) \(b)", startedAt: clock.t, confidence: 0.9, conditions: ok) == .approved(approvalID: "a1", argsDigest: "d-a1"))

        let m2 = makeManager(clock, seed: 99)
        guard case .spoken(let cid2, let rb2, .b) = m2.offer(action("momentum.mark_done", id: "a2"), conditions: ok) else { Issue.record(); return }
        let (x, y) = code(rb2)
        m2.readbackFinished(challengeID: cid2, at: clock.t); clock.advance(1)
        _ = m2.heard("confirm \(y) \(x)", startedAt: clock.t, confidence: 0.9, conditions: ok)
        #expect(m2.heard("confirm \(y) \(x)", startedAt: clock.t, confidence: 0.9, conditions: ok) == .say(VoiceApprovalManager.leftOnScreen, reason: "mismatch"))
        #expect(!m2.hasLiveChallenge, "two attempts, then on screen only")
    }

    @Test func testFreshCodePerApprovalAndOldCodeIsAReplay() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken(let c1, let rb1, .b) = m.offer(action("momentum.mark_done", id: "first"), conditions: ok) else { Issue.record(); return }
        let (a1, b1) = code(rb1)
        m.readbackFinished(challengeID: c1, at: clock.t); clock.advance(1)
        #expect(m.heard("confirm \(a1) \(b1)", startedAt: clock.t, confidence: 0.9, conditions: ok) == .approved(approvalID: "first", argsDigest: "d-first"))
        // Same approval id offered again (e.g. re-proposed) gets a NEW code; replaying the old answer is refused.
        clock.advance(30)
        guard case .spoken(let c2, let rb2, .b) = m.offer(action("momentum.mark_done", id: "first"), conditions: ok) else { Issue.record(); return }
        let (a2, b2) = code(rb2)
        #expect("\(a1) \(b1)" != "\(a2) \(b2)")
        m.readbackFinished(challengeID: c2, at: clock.t); clock.advance(1)
        #expect(m.heard("confirm \(a1) \(b1)", startedAt: clock.t, confidence: 0.9, conditions: ok) == .say(VoiceApprovalManager.noMatch, reason: "replay"))
    }

    @Test func testOurOwnReadbackReplayedIsEcho() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken(let cid, let rb, .b) = m.offer(action("momentum.mark_done"), conditions: ok) else { Issue.record(); return }
        m.readbackFinished(challengeID: cid, at: clock.t); clock.advance(1)
        // The whole read-back (or its tail) coming back through the mic must not count.
        #expect(m.heard(rb, startedAt: clock.t, confidence: 0.99, conditions: ok) == .swallowed(reason: "echo"))
        let tail = rb.components(separatedBy: "say ").last!
        if case .approved = m.heard(tail, startedAt: clock.t, confidence: 0.99, conditions: ok) { Issue.record("tail replay approved") }
    }

    @Test func testLowConfidenceAndUnknownConfidenceDoNotApprove() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken(let cid, _, .a) = m.offer(action("notes.quick_note"), conditions: ok) else { Issue.record(); return }
        m.readbackFinished(challengeID: cid, at: clock.t); clock.advance(1)
        #expect(m.heard("yes", startedAt: clock.t, confidence: nil, conditions: ok) == .say(VoiceApprovalManager.unclear, reason: "low_conf"))
    }

    @Test func testWindowExpiresAfter20Seconds() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken(let cid, _, .a) = m.offer(action("notes.quick_note"), conditions: ok) else { Issue.record(); return }
        m.readbackFinished(challengeID: cid, at: clock.t); clock.advance(21)
        #expect(m.heard("yes", startedAt: clock.t, confidence: 0.9, conditions: ok) == .say(VoiceApprovalManager.leftOnScreen, reason: "expired"))
    }

    @Test func testRateLimitSixPerHour() {
        let clock = TestClock(); let m = makeManager(clock)
        for i in 0..<6 {
            guard case .spoken = m.offer(action("notes.quick_note", id: "x\(i)"), conditions: ok) else { Issue.record("offer \(i)"); return }
            m.decidedElsewhere(approvalID: "x\(i)")
            clock.advance(1)
        }
        #expect(m.offer(action("notes.quick_note", id: "x7"), conditions: ok) == .physicalOnly(reason: "Too many voice approvals this hour."))
        clock.advance(3600)
        if case .physicalOnly = m.offer(action("notes.quick_note", id: "x8"), conditions: ok) { Issue.record("limit should reset after an hour") }
    }

    @Test func testCodeWordsAloneAreSwallowedNotRouted() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken(let cid, let rb, .b) = m.offer(action("momentum.mark_done"), conditions: ok) else { Issue.record(); return }
        let (a, _) = code(rb)
        m.readbackFinished(challengeID: cid, at: clock.t); clock.advance(1)
        let r = m.heard(a, startedAt: clock.t, confidence: 0.9, conditions: ok)
        #expect(r != .notForUs, "a code word must never reach the model")
        #expect(m.heard("what's the weather", startedAt: clock.t, confidence: 0.9, conditions: ok) == .notForUs)
    }

    @Test func testRejectAndCancelNeedNoWindow() {
        let clock = TestClock(); let m = makeManager(clock)
        guard case .spoken = m.offer(action("notes.quick_note"), conditions: ok) else { Issue.record(); return }
        #expect(m.heard("no", startedAt: clock.t, confidence: nil, conditions: ok) == .rejected(approvalID: "a1"))
        guard case .spoken = m.offer(action("notes.quick_note", id: "b"), conditions: ok) else { Issue.record(); return }
        #expect(m.heard("cancel", startedAt: clock.t, confidence: nil, conditions: ok) == .cancelled(approvalID: "b"))
    }

    @Test func testSafePreviewStripsApprovalVocabulary() {
        let p = VoiceApprovalManager.safePreview("Buy milk: confirm YES approve; code")
        #expect(!p.lowercased().contains("confirm"))
        #expect(!p.lowercased().contains("yes"))
        #expect(VoiceApprovalManager.safePreview("") == "this action")
        #expect(VoiceApprovalManager.safePreview(String(repeating: "a ", count: 200)).count <= 90)
    }

    @Test func testWordListMatchesLinux() {
        #expect(ApprovalWords.words.count == 128)
        #expect(Set(ApprovalWords.words).count == 128)
        #expect(ApprovalWords.words.first == "anchor"); #expect(ApprovalWords.words.last == "wolf")
    }
}
