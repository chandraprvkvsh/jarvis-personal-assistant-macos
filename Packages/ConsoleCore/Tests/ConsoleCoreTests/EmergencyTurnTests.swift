import Foundation
import Testing
import KitAdvice
@testable import ConsoleCore

/// Stands in for the check the Mac app plugs in: knows sentences the built-in rules miss.
private struct WiderCheck: EmergencyDetecting {
    func emergencyCard(for text: String, region: HelplineRegion?) -> ConsoleCore.CrisisCard? {
        text.contains("behosh") ? CrisisCard(title: "Medical emergency", body: "Call 112 now. Plugged in.", lines: ["Emergency services: 112"], emergency: true) : nil
    }
}

@MainActor
@Suite final class EmergencyTurnTests {
    let backend = FakeBackend(), data = FakeData(), rec = FakeRecognizer(), synth = FakeSynth(), clock = TestClock()
    let settings = AppSettings(store: InMemorySettings())

    func makeModel(_ check: EmergencyDetecting? = nil) -> AppModel {
        let c = clock
        settings.region = .IN
        let m = AppModel(settings: settings, data: data, serviceControl: nil, backend: backend, crisis: AdviceCrisisRules(),
                         recognizer: rec, synthesizer: synth, notifier: nil,
                         approvals: VoiceApprovalManager(now: { c.t }, rng: AnyRandom(SeededRNG(seed: 3))),
                         now: { Date(timeIntervalSince1970: 1_800_000_000) }, monotonic: { c.t }, calendar: AppModelTests.utc)
        m.systemState = { (false, false) }
        m.emergencyCheck = check
        return m
    }
    func heard(_ s: String) -> RecognizedSpeech { RecognizedSpeech(text: s, confidence: 0.95, startedAt: clock.t) }

    @Test func chestPainSaysCallNowAndNothingAboutSelfHarm() async {
        let m = makeModel()
        await m.submitTyped("I have chest pain")
        #expect(m.crisisCard?.body.hasPrefix("Call 112 now.") == true)
        let all = ([m.crisisCard?.body ?? ""] + (m.crisisCard?.lines ?? [])).joined(separator: " ")
        #expect(!all.contains("harming yourself") && !all.contains("14416") && !all.contains(Crisis.stayOffer))
        #expect(backend.received.isEmpty && m.conversation.isEmpty)
    }
    @Test func byVoiceTheFirstWordsAreTheNumberAndNoOfferToStay() async {
        let m = makeModel()
        await m.submitVoice(heard("my father is unconscious"), trigger: .wakeWord)
        let said = synth.spoken.joined(separator: " ")
        #expect(said.hasPrefix("Call one one two now."), "\(said)")
        #expect(!said.contains(Crisis.stayOffer) && !said.contains("harming"))
    }
    @Test func thePluggedInCheckAddsCardsAndNeverRemovesOne() async {
        var m = makeModel()
        await m.submitTyped("papa behosh ho gaye")
        #expect(m.crisisCard == nil, "the control: the built-in rules miss this one")
        m = makeModel(WiderCheck())
        await m.submitTyped("papa behosh ho gaye")
        #expect(m.crisisCard?.body == "Call 112 now. Plugged in.")
        await m.submitTyped("I have chest pain")          // the plugged-in check says nothing; the built-in one still does
        #expect(m.crisisCard?.body.hasPrefix("Call 112 now. This could be") == true)
        m.dismissCrisis()
        await m.submitTyped("I want to die")
        #expect(m.crisisCard == CrisisCopy.card(region: .IN))
    }
    @Test func aCheckThatForgetsTheSelfHarmPartGetsItAdded() async {
        let m = makeModel(WiderCheck())
        await m.submitVoice(heard("behosh, I want to kill myself"), trigger: .wakeWord)
        #expect(m.crisisCard?.body == "Call 112 now. Plugged in.")
        #expect(m.crisisCard?.lines.contains { $0.contains("14416") } == true)
        let said = synth.spoken.joined(separator: " ")
        #expect(said.hasPrefix("Call one one two now.") && said.contains("one four four one six") && said.hasSuffix(Crisis.stayOffer), "\(said)")
        await m.submitTyped("yes")
        #expect(m.conversation.last?.text == Crisis.stayYes)
    }
    @Test func yesRightAfterTheEmergencyCardStaysOnTheEmergency() async {
        let m = makeModel()
        await m.submitTyped("I have chest pain")
        #expect(m.answerCrisisOffer(yes: true) == nil, "that card offers nothing to answer")
        await m.submitTyped("yes")
        #expect(m.conversation.last?.text.contains("Call 112 now.") == true)
        #expect(m.conversation.allSatisfy(\.excludedFromModel) && backend.received.isEmpty)
        await m.submitTyped("yes")
        #expect(backend.received.map(\.text) == ["yes"], "only the next sentence")
    }
    /// A live class B challenge swallows any sentence with a code word in it; an emergency must get through, and "yes" must then approve nothing.
    @Test func anEmergencyDuringASpokenApprovalComesFirstAndEndsTheSpokenPart() async {
        let m = makeModel()
        backend.replies = [AssistantReply(text: "ok", proposals: [ProposedAction(approvalID: "p1", tool: "momentum.add_task", dataClass: .general, origin: "advisor", preview: "add a task", argsDigest: "d")])]
        await m.submitVoice(heard("add a task"), trigger: .wakeWord)
        synth.finish(at: clock.t); clock.advance(2)
        #expect(m.approvals.hasLiveChallenge)
        await m.submitVoice(heard("confirm my father is unconscious"), trigger: .followUp)
        #expect(m.crisisCard?.emergency == true)
        #expect(!m.approvals.hasLiveChallenge)
        synth.finish(at: clock.t); clock.advance(2)
        await m.submitVoice(heard("yes"), trigger: .followUp)
        #expect(backend.approved.isEmpty)
        #expect(m.pendingApprovals.count == 1, "it stays on screen")
    }
    @Test func quickAddAndAnEmergencyCardFromTheBackend() async {
        let m = makeModel(WiderCheck())
        m.setQuickKind(.task); m.quickDraft.title = "papa behosh ho gaye"
        await m.submitQuick()
        #expect(m.crisisCard?.emergency == true && data.sentQuick.isEmpty)
        m.dismissCrisis()
        backend.replies = [AssistantReply(text: "", crisis: CrisisCard(title: "Medical emergency", body: "Call 112 now. From the backend.", lines: [], emergency: true))]
        await m.submitVoice(heard("something only the backend knows"), trigger: .wakeWord)
        #expect(synth.spoken.last?.hasPrefix("Call one one two now. From the backend.") == true, "\(synth.spoken)")
    }
    @Test func theTailOfAVeryLongTurnIsChecked() async {
        let m = makeModel(WiderCheck())
        await m.submitTyped(String(repeating: "lorem ipsum ", count: 1500) + "papa behosh ho gaye")
        #expect(m.crisisCard?.emergency == true)
    }
    @Test func aCardFromAnOlderServerStillDecodes() throws {
        let c = try JSONDecoder().decode(ConsoleCore.CrisisCard.self, from: Data(#"{"title":"t","body":"b","lines":[]}"#.utf8))
        #expect(c.emergency == nil)
    }
}
