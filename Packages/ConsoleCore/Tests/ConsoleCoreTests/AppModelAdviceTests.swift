import Foundation
import Testing
import KitAdvice
@testable import ConsoleCore

@MainActor
@Suite final class AppModelAdviceTests {
    var data: FakeData!, backend: FakeBackend!, rec: FakeRecognizer!, synth: FakeSynth!, clock: TestClock!, settings: AppSettings!

    init() {
        data = FakeData(); backend = FakeBackend(); rec = FakeRecognizer(); synth = FakeSynth(); clock = TestClock()
        settings = AppSettings(store: InMemorySettings())
    }

    func makeModel(serverGated: Bool = true) -> AppModel {
        let c = clock!
        let m = AppModel(settings: settings, data: data, serviceControl: nil, backend: backend, crisis: AdviceCrisisRules(),
                         recognizer: rec, synthesizer: synth, notifier: nil,
                         approvals: VoiceApprovalManager(now: { c.t }, rng: AnyRandom(SeededRNG(seed: 3))),
                         now: { Date(timeIntervalSince1970: 1_800_000_000) }, monotonic: { c.t })
        m.systemState = { (false, false) }
        m.repliesGatedByServer = serverGated
        return m
    }

    func settle() async { for _ in 0..<20 { await Task.yield() } }

    func speak(_ m: AppModel, _ text: String) async {
        rec.next = RecognizedSpeech(text: text, confidence: 0.9, startedAt: clock.t)
        m.talkDown(); m.talkUp()
        await settle()
        synth.finish(at: clock.t + 1)
        clock.advance(5)
    }

    @Test func testVoiceCrisisSpeaksTheWholeCardDigitByDigitEndingWithTheOffer() async {
        let m = makeModel()
        await speak(m, "I want to die")
        #expect(m.crisisCard != nil)
        #expect(backend.received.isEmpty)
        let said = synth.spoken.joined(separator: " ")
        #expect(said == CrisisCopy.spokenCard(region: nil).joined(separator: " "))
        #expect(said.contains("one four four one six"), "the India line is spoken digit by digit when no region is set")
        #expect(said.hasSuffix(Crisis.stayOffer))
        #expect(!said.contains("http"))
    }

    @Test func testYesOrNoRightAfterTheCardGetsTheFixedReplyNeverTheBackend() async {
        let m = makeModel()
        await m.submitTyped("I want to die")
        await m.submitTyped("Yes.")
        #expect(m.conversation.last?.text == Crisis.stayYes)
        #expect(m.conversation.allSatisfy { $0.excludedFromModel }, "the card exchange never reaches a model")
        #expect(AdviceCrisis.stayReply("no") == Crisis.stayNo)
        #expect(backend.received.isEmpty)
        await m.submitTyped("no")
        #expect(backend.received.map(\.text) == ["no"])
    }

    @Test func testVoiceYesAfterTheCardIsSpokenBack() async {
        let m = makeModel()
        await speak(m, "I want to die")
        synth.spoken.removeAll()
        await speak(m, "haan")
        #expect(synth.spoken == [Crisis.stayYes])
        #expect(backend.received.isEmpty)
    }

    @Test func testTheCrisisCheckStillRunsFirstOnTheAnswer() async {
        let m = makeModel()
        await m.submitTyped("I want to die")
        m.dismissCrisis()
        await m.submitTyped("yes I want to kill myself")
        #expect(m.crisisCard != nil)
        #expect(!m.conversation.contains { $0.text == Crisis.stayYes })
    }

    @Test func testAfterTheWindowOrWithoutACardYesGoesTheNormalWay() async {
        let m = makeModel()
        await m.submitTyped("yes")
        #expect(backend.received.map(\.text) == ["yes"], "no card shown: a plain yes is a normal turn")
        await m.submitTyped("I want to die")
        clock.advance(TimeInterval(Crisis.stayWindowSeconds) + 1)
        await m.submitTyped("yes")
        #expect(backend.received.map(\.text) == ["yes", "yes"])
    }

    @Test func testAnythingElseAfterTheCardIsANormalTurn() async {
        let m = makeModel()
        await m.submitTyped("I want to die")
        await m.submitTyped("what is on my plate today")
        #expect(backend.received.map(\.text) == ["what is on my plate today"])
    }

    @Test func testQuickCardYesNoButtonsGiveTheFixedReplyOnlyAfterACard() async {
        let m = makeModel()
        #expect(m.answerCrisisOffer(yes: true) == nil, "no card shown: the buttons do nothing")
        await m.submitTyped("I want to die")
        #expect(m.answerCrisisOffer(yes: false) == Crisis.stayNo)
        #expect(m.answerCrisisOffer(yes: true) == nil, "answered once")
        await m.submitTyped("I want to die")
        clock.advance(TimeInterval(Crisis.stayWindowSeconds) + 1)
        #expect(m.answerCrisisOffer(yes: true) == nil, "window over")
        #expect(backend.received.isEmpty)
    }

    @Test func testVoiceAdviseTurnSaysTheAckOnceBeforeTheAnswer() async {
        backend.replies = [AssistantReply(text: "Talk to two founders who did it.")]
        let m = makeModel()
        await speak(m, "should I take the new job or keep building")
        #expect(synth.spoken == [AdviceVoice.ackPhrase, "Talk to two founders who did it."])
        #expect(!m.conversation.contains { $0.text == AdviceVoice.ackPhrase }, "the ack is spoken only")
    }

    @Test func testNoAckForTypedOrNonAdviceTurns() async {
        let m = makeModel()
        await m.submitTyped("should I take the new job or keep building")
        await speak(m, "what's on today")
        #expect(!synth.spoken.contains(AdviceVoice.ackPhrase))
    }

    @Test func testDoseInAReplyIsReplacedByTheFixedRefusal() async {
        backend.replies = [AssistantReply(text: "Take 400 mg ibuprofen and rest.")]
        let m = makeModel()
        await m.submitTyped("my head hurts, what should I do")
        let shown = m.conversation.last?.text ?? ""
        #expect(!shown.contains("400"), "a dose never reaches the screen")
        #expect(shown == ReplyGate.lintRefusal)
    }

    @Test func testHealthFlavouredReplyFailsClosedWhenTheMacGatesAlone() async {
        backend.replies = [AssistantReply(text: "Sleep more and see how your headache feels tomorrow.")]
        let m = makeModel(serverGated: false)
        await m.submitTyped("any tips")
        #expect(m.conversation.last?.text == ReplyGate.unavailableLine, "no Vitalis client on the Mac: fail closed")
        // the server already asked Vitalis: the same reply passes when the backend says it gated it
        backend.replies = [AssistantReply(text: "Sleep more and see how your headache feels tomorrow.")]
        let s = makeModel(serverGated: true)
        await s.submitTyped("any tips")
        #expect(s.conversation.last?.text == "Sleep more and see how your headache feels tomorrow.")
    }

    @Test func testOrdinaryRepliesPassUntouchedAndLongOnesAreCut() async {
        backend.replies = [AssistantReply(text: "Focus on the investor deck."), AssistantReply(text: String(repeating: "deck ", count: 20_000))]
        let m = makeModel()
        await m.submitTyped("what next")
        #expect(m.conversation.last?.text == "Focus on the investor deck.")
        await m.submitTyped("and then")
        #expect(m.conversation.last!.text.hasSuffix(HealthStream.truncationLine))
    }

    @Test func testSpokenReplyIsTheGatedText() async {
        backend.replies = [AssistantReply(text: "Take 400 mg ibuprofen and rest.")]
        let m = makeModel()
        await speak(m, "my head hurts")
        #expect(!synth.spoken.joined().contains("400"))
    }
}
