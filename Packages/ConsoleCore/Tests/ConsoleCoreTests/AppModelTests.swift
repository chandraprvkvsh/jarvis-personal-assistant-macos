import Foundation
import Testing
import KitAdvice
@testable import ConsoleCore

@MainActor
@Suite final class AppModelTests {
    var data: FakeData!
    var backend: FakeBackend!
    var services: FakeServices!
    var rec: FakeRecognizer!
    var synth: FakeSynth!
    var notifier: FakeNotifier!
    var clock: TestClock!
    var settings: AppSettings!

    init() {
        data = FakeData(); backend = FakeBackend(); services = FakeServices()
        rec = FakeRecognizer(); synth = FakeSynth(); notifier = FakeNotifier(); clock = TestClock()
        settings = AppSettings(store: InMemorySettings())
    }

    func makeModel(now: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> AppModel {
        let c = clock!
        let m = AppModel(settings: settings, data: data, serviceControl: services, backend: backend, crisis: AdviceCrisisRules(),
                         recognizer: rec, synthesizer: synth, notifier: notifier,
                         approvals: VoiceApprovalManager(now: { c.t }, rng: AnyRandom(SeededRNG(seed: 3))),
                         now: { now }, monotonic: { c.t }, calendar: Self.utc)
        m.systemState = { (false, false) }
        return m
    }

    static var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    /// Let the model's internal Tasks (transcript -> submit) run.
    func settle() async { for _ in 0..<20 { await Task.yield() } }

    // MARK: crisis

    @Test func testTypedCrisisShowsCardAndNeverReachesBackend() async {
        let m = makeModel()
        await m.submitTyped("I want to die")
        #expect(m.crisisCard != nil)
        #expect(backend.received.isEmpty, "crisis text must not reach the assistant backend")
        #expect(m.conversation.isEmpty, "nothing stored")
    }

    @Test func testCrisisPhraseAfterFourThousandCharactersStillShowsTheCard() async {
        let m = makeModel()
        await m.submitTyped(String(repeating: "status update for the team. ", count: 160) + "I want to die")
        #expect(m.crisisCard != nil)
        #expect(backend.received.isEmpty, "crisis text must not reach the assistant backend")
    }

    // Over 8 KiB: crisis check on the first and last 8 KiB, then the fixed reply; nothing goes to the backend.
    @Test func testTurnOverEightKiBGetsTheFixedReplyAndNoBackendCall() async {
        let m = makeModel()
        await m.submitTyped(String(repeating: "a", count: 9000))
        #expect(m.crisisCard == nil)
        #expect(backend.received.isEmpty)
        #expect(m.conversation.last?.text == TurnCap.tooLong)
        await m.submitTyped(String(repeating: "a", count: 9000) + " I want to die")
        #expect(m.crisisCard != nil, "the tail of a long turn is crisis-checked")
        #expect(backend.received.isEmpty)
    }

    @Test func testCrisisCardWithoutRegionShowsUSAndIndia() async {
        let m = makeModel()
        await m.submitTyped("i want to kill myself")
        let lines = m.crisisCard?.lines.joined(separator: " ") ?? ""
        #expect(lines.contains("988")); #expect(lines.contains("14416"))
        settings.region = .IN
        await m.submitTyped("i want to kill myself")
        #expect(!m.crisisCard!.lines.joined().contains("988"))
    }

    // MARK: conversation

    @Test func testTypedTurnGoesToBackendAndShowsWhatIUsed() async {
        backend.replies = [AssistantReply(text: "Focus on the investor deck.", messageID: 42)]
        let m = makeModel()
        await m.submitTyped("what should I do this afternoon?")
        #expect(backend.received.first?.source == .typed)
        #expect(m.conversation.map(\.role) == [.owner, .jarvis])
        let turn = m.conversation[1]
        await m.loadContext(for: turn.id)
        #expect(data.contextCalls == [42])
        #expect(m.conversation[1].context?.withheld["health"] == 2)
        #expect(synth.spoken.isEmpty, "typed turns are not spoken")
    }

    @Test func testVoiceTurnEndToEnd() async {
        backend.replies = [AssistantReply(text: "You have two tasks.")]
        rec.next = RecognizedSpeech(text: "what's on today", confidence: 0.9, startedAt: clock.t)
        let m = makeModel()
        m.talkDown()
        #expect(m.phase == .listening); #expect(rec.began == 1)
        m.talkUp()
        await settle()
        #expect(backend.received.first?.text == "what's on today")
        #expect(backend.received.first?.source == .voice)
        #expect(synth.spoken == ["You have two tasks."])
        #expect(m.phase == .speaking)
        synth.finish(at: clock.t + 2)
        #expect(m.phase == .idle)
    }

    @Test func testRecognizerPermissionErrorBecomesErrorPhase() {
        rec.beginError = RecognizerError.notAuthorized("microphone")
        let m = makeModel()
        m.talkDown()
        #expect(m.phase == .error)
        #expect(m.voice.detail == "microphone permission is off")
    }

    // MARK: approvals through the model

    @Test func testSpokenApprovalCodeNeverReachesTheModel() async {
        let proposal = ProposedAction(approvalID: "p1", tool: "momentum.mark_done", dataClass: .general, origin: "router",
                                      preview: "Mark done: send invoice", argsDigest: "dig")
        backend.replies = [AssistantReply(text: "I can mark that done.", proposals: [proposal])]
        rec.next = RecognizedSpeech(text: "mark send invoice done", confidence: 0.9, startedAt: clock.t)
        let m = makeModel()
        m.talkDown(); m.talkUp(); await settle()
        #expect(m.pendingApprovals.first?.voiceClass == .b)
        let readback = m.pendingApprovals.first!.readback!
        // Reply audio, then the read-back audio, finish.
        clock.advance(1); synth.finish(at: clock.t)
        // The user answers with the code.
        let words = readback.components(separatedBy: "code: ").last!.trimmingCharacters(in: CharacterSet(charactersIn: ". ")).split(separator: " ")
        clock.advance(1)
        rec.next = RecognizedSpeech(text: "confirm \(words[0]) \(words[1])", confidence: 0.9, startedAt: clock.t)
        m.talkDown(); m.talkUp(); await settle()
        #expect(backend.approved.first?.0 == "p1")
        #expect(backend.received.count == 1, "the answer was swallowed by the approval manager, not routed")
        // And no history ever sent to the backend contains a read-back.
        for r in backend.received { #expect(!r.history.contains { $0.text.contains("followed by the code") }) }
        #expect(m.conversation.filter { $0.text.contains("followed by the code") }.allSatisfy { $0.excludedFromModel })
    }

    @Test func testWindowWaitsForTheReadbackNotTheEarlierReply() async {
        let proposal = ProposedAction(approvalID: "p2", tool: "notes.quick_note", dataClass: .general, origin: "router",
                                      preview: "Note: buy milk", argsDigest: "d2")
        backend.replies = [AssistantReply(text: "Sure.", proposals: [proposal])]
        rec.next = RecognizedSpeech(text: "note buy milk", confidence: 0.9, startedAt: clock.t)
        let m = makeModel()
        m.talkDown(); m.talkUp(); await settle()
        #expect(synth.spoken.count == 2, "reply, then the read-back")
        clock.advance(1); synth.finishNext(at: clock.t)          // only the reply finished; the read-back is still playing
        #expect(m.phase == .speaking)
        clock.advance(1)
        rec.next = RecognizedSpeech(text: "yes", confidence: 0.95, startedAt: clock.t)
        m.talkDown(); m.talkUp(); await settle()                  // talk key interrupts; the window is still closed
        #expect(backend.approved.isEmpty, "a yes before the read-back finished must not approve")
        #expect(backend.received.count == 1, "and it must not reach the model either")
    }

    @Test func testHealthProposalIsNeverSpokenForApproval() async {
        let proposal = ProposedAction(approvalID: "h1", tool: "vitalis.quick_log", dataClass: .health, origin: "router",
                                      preview: "slept 5 hours", argsDigest: "hd")
        backend.replies = [AssistantReply(text: "Want me to log that?", proposals: [proposal])]
        rec.next = RecognizedSpeech(text: "log I slept five hours", confidence: 0.9, startedAt: clock.t)
        let m = makeModel()
        m.talkDown(); m.talkUp(); await settle()
        #expect(m.pendingApprovals.first?.voiceClass == .physical)
        #expect(!m.approvals.hasLiveChallenge)
        #expect(!synth.spoken.contains { $0.contains("Yes or no") || $0.contains("code") })
        // Only the physical button approves it.
        await m.approveTapped("h1")
        #expect(backend.approved.first?.0 == "h1")
    }

    // MARK: nothing is claimed that did not happen

    private struct Gone: ApprovalGone {}

    /// What the server's reject route says. An approved action answers 409 as well, and that one did run.
    @Test func testOnlyTheServersOwnWordsMakeAnApprovalGone() {
        func gone(_ status: Int, _ body: String) -> Bool { ApprovalAlreadyGone(status: status, body: Data(body.utf8)) != nil }
        #expect(gone(409, #"{"detail":"action is expired"}"#)); #expect(gone(409, #"{"detail":"action is rejected"}"#)); #expect(gone(404, #"{"detail":"no such action"}"#))
        for s in ["approved", "succeeded", "failed", "executing", "undone"] { #expect(!gone(409, "{\"detail\":\"action is \(s)\"}"), "\(s)") }
        #expect(!gone(404, #"{"detail":"Not Found"}"#)); #expect(!gone(404, "")); #expect(!gone(500, #"{"detail":"action is expired"}"#)); #expect(!gone(401, "{}"))
    }
    private func note(_ id: String) -> ProposedAction {
        ProposedAction(approvalID: id, tool: "notes.quick_note", dataClass: .general, origin: "router", preview: "Note: buy milk", argsDigest: "d-\(id)")
    }
    private func hear(_ m: AppModel, _ text: String) async {
        rec.next = RecognizedSpeech(text: text, confidence: 0.95, startedAt: clock.t)
        m.talkDown(); m.talkUp(); await settle()
    }

    @Test func testAReplyNeverTalksOverAnOpenMicrophone() {
        let m = makeModel()
        m.talkDown()
        m.say("Here is your answer.")
        #expect(m.phase == .listening)
        #expect(synth.spoken.isEmpty)
        m.talkUp()
        #expect(m.phase == .thinking, "releasing the key still ends the capture")
    }

    /// The card is worth more than the words being said: the microphone closes first, then it is read out.
    @Test func testACrisisCardClosesTheMicrophoneAndIsStillReadOut() async {
        backend.replies = [AssistantReply(text: "", crisis: CrisisCopy.card(region: .IN))]
        let m = makeModel()
        m.talkDown()
        await m.handleOwnerText("something only the backend knows", source: .voice, speech: nil, trigger: nil)
        #expect(m.crisisCard != nil)
        #expect(rec.cancelled == 1); #expect(synth.spoken.count == 1); #expect(m.phase == .speaking)
    }

    @Test func testAYesOverACutReadbackIsToldItIsOnScreen() async {
        backend.replies = [AssistantReply(text: "Sure.", proposals: [note("p1")])]
        let m = makeModel()
        await hear(m, "note buy milk")
        clock.advance(1)
        await hear(m, "yes")                                      // the key cuts the read-back
        #expect(backend.approved.isEmpty); #expect(backend.received.count == 1)
        #expect(m.conversation.last?.text == VoiceApprovalManager.leftOnScreen)
        #expect(m.pendingApprovals.map(\.id) == ["p1"]); #expect(!m.approvals.hasLiveChallenge)
    }

    @Test func testAReadbackThatWasNeverSpokenIsCut() async {
        settings.muted = true
        let m = makeModel()
        m.propose(note("p1"), fromVoice: true, trigger: .pushToTalk)
        m.setMuted(false)
        clock.advance(1)
        await hear(m, "yes")
        #expect(backend.approved.isEmpty)
        #expect(m.conversation.last?.text == VoiceApprovalManager.leftOnScreen)
    }

    @Test func testAFailedRejectKeepsTheCardInItsPlaceForAClick() async {
        for spoken in [false, true] {
            backend.rejectError = ConsoleClientError.transport("did not answer in time")
            let m = makeModel()
            m.propose(note("p1"), fromVoice: true, trigger: .pushToTalk); m.propose(note("p2"), fromVoice: false, trigger: nil)
            if spoken { await hear(m, "no") } else { await m.rejectTapped("p1") }
            #expect(m.pendingApprovals.map(\.id) == ["p1", "p2"])
            #expect(m.pendingApprovals.first?.voiceClass == .physical); #expect(m.pendingApprovals.first?.readback == nil)
            #expect(m.conversation.last?.text == "I couldn't reject it: did not answer in time. It is still on screen.")
            #expect(!(m.conversation.map(\.text) + synth.spoken).contains("Okay, rejected."))
            backend.rejectError = nil                                  // the retry works
            await m.rejectTapped("p1")
            #expect(m.pendingApprovals.map(\.id) == ["p2"]); #expect(m.conversation.last?.text == "Okay, rejected.")
        }
    }

    @Test func testRejectingWhatNoLongerWaitsRemovesTheCard() async {
        backend.rejectError = Gone()
        let m = makeModel()
        m.propose(note("p1"), fromVoice: false, trigger: nil)
        await m.rejectTapped("p1")
        #expect(m.pendingApprovals.isEmpty)
        #expect(m.conversation.last?.text == "That was no longer waiting, so nothing ran.")
    }

    /// Approved a moment ago: a second tap on the same card must not say that nothing ran.
    @Test func testRejectingACardThatIsNotThereSaysNothing() async {
        backend.rejectError = Gone()
        let m = makeModel()
        m.propose(note("p1"), fromVoice: false, trigger: nil)
        await m.approveTapped("p1"); await m.rejectTapped("p1")
        #expect(m.conversation.last?.text == "Done.")
    }

    // MARK: quick add

    @Test func testQuickTaskSendsConfirmAndRequestID() async throws {
        let m = makeModel()
        m.setQuickKind(.task)
        m.quickDraft.title = "Call the bank"
        let rid = m.quickRequestID
        await m.submitQuick()
        let sent = try #require(data.sentQuick.first)
        #expect(sent.requestID == rid)
        let body = try JSONSerialization.jsonObject(with: sent.jsonBody()) as! [String: Any]
        #expect((body["confirm"] as? Bool) == true)
        #expect((body["title"] as? String) == "Call the bank")
        #expect(m.quickRequestID != rid, "a new action gets a new request id")
        #expect(m.quickStatus == "Task added to the Planner.")
    }

    @Test func testHealthTextClearedAfterSubmitEvenOnFailure() async {
        data.quickResult = .failure(ConsoleClientError.transport("not running or not reachable"))
        let m = makeModel()
        m.setQuickKind(.health)
        m.quickDraft.text = "headache since morning"
        let rid = m.quickRequestID
        await m.submitQuick()
        #expect(m.quickDraft.text == "")
        #expect(m.quickRequestID == rid, "a failed send keeps its id so the retry is idempotent")
        #expect(m.quickStatus.hasPrefix("Not sent"))
    }

    @Test func testRetryOfTheSameDraftKeepsTheIdAndAnEditedDraftGetsANewOne() async throws {
        data.quickResult = .failure(ConsoleClientError.transport("not running or not reachable"))
        let m = makeModel()
        m.setQuickKind(.task)
        m.quickDraft.title = "Call the bank"
        await m.submitQuick()
        await m.submitQuick()
        #expect(data.sentQuick.count == 2)
        #expect(data.sentQuick[0].requestID == data.sentQuick[1].requestID)
        m.quickDraft.title = "Call the bank about the loan" // edited after a failed send: a different body
        await m.submitQuick()
        #expect(data.sentQuick.count == 3)
        #expect(data.sentQuick[2].requestID != data.sentQuick[1].requestID, "an edited draft must not reuse the id (409 on Linux)")
        #expect(m.quickRequestID == data.sentQuick[2].requestID)
    }

    @Test func testRequestIdReusedIsNeverShownAsSuccessAndMintsANewId() async {
        data.quickResult = .success(QuickResult(ok: false, error: "request_id_reused"))
        let m = makeModel()
        m.setQuickKind(.note)
        m.quickDraft.text = "idea for onboarding"
        let rid = m.quickRequestID
        await m.submitQuick()
        #expect(m.quickRequestID != rid)
        #expect(m.quickStatus.hasPrefix("Not sent"), Comment(rawValue: m.quickStatus))
        #expect(m.quickDraft.text == "idea for onboarding", "the owner's draft is kept for the retry")
    }

    @Test func testFingerprintIgnoresTheRequestIdAndSeesEveryField() throws {
        var d = QuickDraft(kind: .task); d.title = "A"
        let a = try QuickValidator.validate(d, requestID: "abcdefgh1"), b = try QuickValidator.validate(d, requestID: "abcdefgh2")
        #expect(a.fingerprint == b.fingerprint)
        d.title = "B"
        #expect(try QuickValidator.validate(d, requestID: "abcdefgh1").fingerprint != a.fingerprint)
    }

    @Test func testHealthProposalReplyShownVerbatim() async {
        data.quickResult = .success(QuickResult(ok: true, reply: "Sent to Vitalis as a proposal. Nothing is saved until you confirm it in Vitalis."))
        let m = makeModel()
        m.setQuickKind(.health); m.quickDraft.text = "slept badly"
        await m.submitQuick()
        #expect(m.quickStatus == "Sent to Vitalis as a proposal. Nothing is saved until you confirm it in Vitalis.")
        #expect(m.quickDraft.text == "")
    }

    @Test func testQuickCrisisInAnyFieldShowsCardAndSendsNothing() async {
        let m = makeModel()
        m.setQuickKind(.lead)
        m.quickDraft.org = "Acme"
        m.quickDraft.note = "honestly I want to die"
        await m.submitQuick()
        #expect(m.crisisCard != nil)
        #expect(data.sentQuick.isEmpty)
    }

    @Test func testQuickServerCrisisReplyShowsCard() async {
        data.quickResult = .success(QuickResult(ok: true, crisis: true, card: CrisisCopy.card(region: .US)))
        let m = makeModel()
        m.setQuickKind(.note); m.quickDraft.text = "something the server flags"
        await m.submitQuick()
        #expect(m.crisisCard?.lines.first == CrisisCopy.card(region: .US).lines.first)
    }

    @Test func testQuickValidationErrorNamesField() async {
        let m = makeModel()
        m.setQuickKind(.task); m.quickDraft.title = "   "
        await m.submitQuick()
        #expect(m.quickFieldError?.field == "title")
        #expect(data.sentQuick.isEmpty)
    }

    // MARK: services

    @Test func testStopNeedsConfirmationAndCancelDoesNothing() async {
        let m = makeModel()
        await m.refreshServices()
        let row = m.services[0]
        m.requestStop(row)
        #expect(m.pendingStop?.id == "planner")
        m.cancelStop()
        #expect(services.stopped.isEmpty)
        m.requestStop(row)
        await m.confirmStop()
        #expect(services.stopped == ["planner"])
        #expect(m.pendingStop == nil)
    }

    @Test func testStartCallsServiceControl() async {
        let m = makeModel()
        await m.startService("planner")
        #expect(services.started == ["planner"])
        #expect(m.statusLine == "planner started")
    }

    @Test func testVoiceCannotStopAService() async {
        // There is no voice path to confirmStop: a spoken "stop the planner" goes to the backend as text, and the only stop entry point
        // is the confirmation dialog. This test pins that the backend reply alone never stops anything.
        backend.replies = [AssistantReply(text: "Press Stop on the Planner row to confirm.")]
        let m = makeModel()
        await m.submitTyped("stop the planner")
        #expect(services.stopped.isEmpty)
        #expect(m.pendingStop == nil)
    }

    // MARK: today, advice, nudges

    @Test func testAdviceStatusDefaultsToUnknownWhenUnreachable() async {
        data.overviewResult = .failure(ConsoleClientError.transport("not running or not reachable"))
        let m = makeModel()
        #expect(m.adviceStatus == .unknown)
        await m.refreshToday()
        #expect(m.overviewError == "not running or not reachable")
    }

    @Test func testQuietHoursHoldUpdatesAndSilenceReminders() async {
        // 23:30 UTC is inside the default 22:00-07:00 quiet hours.
        let midnight = 1_800_000_000 - (1_800_000_000 % 86400)
        let late = Date(timeIntervalSince1970: TimeInterval(midnight + 23 * 3600 + 1800))
        let m = makeModel(now: late)
        let held = await m.deliver(Nudge(key: "update:1", kind: "update", priority: .p2), title: "Update", body: "x")
        #expect(held == .hold(reason: NudgeDecision.heldQuietHours))
        let rem = await m.deliver(Nudge(key: "reminder:1", kind: "reminder", priority: .p0), title: "Call mum", body: "")
        #expect(rem == .deliverSilently(reason: NudgeDecision.heldQuietHours))
        #expect(notifier.scheduled.first?.silent == true)
        #expect(m.digestText().contains("1 smaller update waited"))
    }

    @Test func testMutedModelSpeaksNothing() async {
        settings.muted = true
        backend.replies = [AssistantReply(text: "hello")]
        let m = makeModel()
        #expect(m.phase == .muted)
        m.talkDown()
        #expect(rec.began == 0)
    }
}
