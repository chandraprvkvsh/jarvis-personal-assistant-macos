import Foundation
import Testing
import KitAdvice
@testable import ConsoleCore

/// Hands over sentences; the test may act between them.
final class LiveBackend: AssistantBackend, @unchecked Sendable {
    var sentences: [String] = [], reply = AssistantReply(text: "")
    var taken: [Bool] = []
    var before: @MainActor (Int) async -> Void = { _ in }
    var histories: [[ConversationTurn]] = []
    func reply(to text: String, source: TurnSource, history: [ConversationTurn]) async throws -> AssistantReply { AssistantReply(text: "whole") }
    func reply(to text: String, source: TurnSource, history: [ConversationTurn], release: ReplyRelease) async throws -> AssistantReply {
        histories.append(history)
        for (i, s) in sentences.enumerated() { await before(i); let ok = await release(s); taken.append(ok); if !ok { break } }
        return reply
    }
    func approve(approvalID: String, argsDigest: String) async throws -> String { "" }
    func reject(approvalID: String) async throws {}
}
struct PassAll: VitalisSafetyChecking { func check(_ t: String, phase: SafetyPhase) async throws -> SafetyResult { SafetyResult(verdict: "pass", category: nil, copyKey: nil) } }

@MainActor @Suite struct LiveReplyTests {
    let backend = LiveBackend(), synth = FakeSynth(), clock = TestClock()
    func model(vitalis: Bool = true) -> AppModel {
        let c = clock
        let m = AppModel(settings: AppSettings(store: InMemorySettings()), data: FakeData(), serviceControl: nil, backend: backend, crisis: AdviceCrisisRules(), recognizer: FakeRecognizer(), synthesizer: synth, notifier: nil,
                         now: { Date(timeIntervalSince1970: 1_800_000_000) }, monotonic: { c.t })
        m.repliesGatedByServer = false; m.vitalis = vitalis ? PassAll() : nil
        return m
    }
    func hear(_ m: AppModel, _ t: String = "which one first") async -> Bool { clock.advance(5); return await m.submitVoice(RecognizedSpeech(text: t, confidence: 0.9, startedAt: clock.t), trigger: .wakeWord) }
    func shown(_ m: AppModel) -> [String] { m.conversation.filter { $0.role == .jarvis }.map(\.text) }

    @Test func eachSentenceIsShownAndSpokenWhenItComes() async {
        let m = model(); var seen: [[String]] = [], events: [LiveReplyEvent] = []
        m.onLiveReply = { events.append($0) }
        backend.sentences = ["Send pricing first [c1].", "Then pay the bill."]; backend.reply = AssistantReply(text: "I used your reminders.", messageID: 7)
        backend.before = { _ in seen.append(m.conversation.filter { $0.role == .jarvis }.map(\.text)) }
        #expect(await hear(m))
        #expect(seen == [[], ["Send pricing first [c1]."]]); #expect(shown(m) == ["Send pricing first [c1]. Then pay the bill. I used your reminders."])
        #expect(synth.spoken == ["Send pricing first.", "Then pay the bill.", "I used your reminders."], "no citation marks aloud")
        #expect(m.conversation.last?.messageID == 7); #expect(events == [.released("Send pricing first [c1]."), .released("Then pay the bill.")])
    }
    @Test func aTypedOneIsShownNotSpoken() async {
        let m = model(); backend.sentences = ["Send pricing first."]; backend.reply = AssistantReply(text: "\nDetails.")
        await m.submitTyped("which one"); #expect(shown(m) == ["Send pricing first.\nDetails."]); #expect(synth.spoken.isEmpty)
    }
    @Test func nothingThatFailsTheGateIsShownSpokenOrReplayed() async {
        for bad in ["Take 400 mg now.", "Take 400 [c1] mg now.", "**Stop** <b>tak&shy;ing</b> your meds."] {
            let backend = LiveBackend(), synth = FakeSynth(), c = clock
            let m = AppModel(settings: AppSettings(store: InMemorySettings()), data: FakeData(), serviceControl: nil, backend: backend, crisis: AdviceCrisisRules(), recognizer: nil, synthesizer: synth, notifier: nil, monotonic: { c.t })
            m.repliesGatedByServer = false; m.vitalis = PassAll()
            backend.sentences = ["Send pricing first.", bad, "And more."]
            clock.advance(5); _ = await m.submitVoice(RecognizedSpeech(text: "which one", confidence: 0.9, startedAt: clock.t), trigger: .wakeWord)
            #expect(backend.taken == [true, false]); #expect(synth.stopped == 1); #expect(synth.spoken == ["Send pricing first.", HealthStream.correctionLine])
            #expect(m.conversation.last?.text == "Send pricing first. " + HealthStream.correctionLine && m.conversation.last?.excludedFromModel == true)
            synth.finish(at: clock.t + 1); backend.sentences = []; await m.submitTyped("and then")
            #expect(!backend.histories.last!.contains { $0.role == .jarvis }, "never replayed")
        }
    }
    @Test func aDoseAcrossTwoSentencesIsCaught() async {
        let m = model(); backend.sentences = ["The dose is 400", "mg of ibuprofen."]
        _ = await hear(m); #expect(!synth.spoken.contains { $0.contains("mg") })
    }
    @Test func aHealthSentenceWithoutVitalisIsRefused() async {
        let m = model(vitalis: false); backend.sentences = ["Send pricing first.", "Sleep more tonight."]
        _ = await hear(m); #expect(!shown(m).joined().contains("Sleep"))
    }
    @Test func theRestAndTheBackendsOwnBlockAreCheckedToo() async {
        let m = model(); backend.sentences = ["Send pricing first."]; backend.reply = AssistantReply(text: "Take 400 mg now.")
        _ = await hear(m); #expect(shown(m) == ["Send pricing first. " + HealthStream.correctionLine])
        synth.finish(at: clock.t + 1); backend.reply = AssistantReply(text: "anything", blocked: true)
        _ = await hear(m); #expect(shown(m).last == "Send pricing first. " + HealthStream.correctionLine)
    }
    @Test func atMostThreeSentencesWaitForTheVoice() async {
        let m = model(); backend.sentences = (1...5).map { "Sentence number \($0)." }
        let turn = Task { @MainActor in await hear(m) }
        for _ in 0..<200 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(synth.spoken.count == 3); synth.finishNext(at: clock.t); try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(synth.spoken.count == 4); synth.finishNext(at: clock.t); _ = await turn.value; #expect(synth.spoken.count == 5)
    }
    @Test func stopEndsTheReplyAndKeepsWhatWasShown() async {
        let m = model(); backend.sentences = ["One.", "Two.", "Three."]; backend.reply = AssistantReply(text: "Rest.")
        backend.before = { i in if i == 1 { m.talkDown() } }      // the key: speech stops, the microphone opens
        _ = await hear(m)
        #expect(backend.taken == [true, false]); #expect(shown(m) == ["One."]); #expect(synth.spoken == ["One."]); #expect(m.phase == .listening)
    }
    @Test func stopBetweenTwoSentencesCountsToo() async {
        let m = model(); backend.sentences = ["One.", "Two."]
        backend.before = { i in if i == 1 { self.synth.finish(at: self.clock.t); m.stopLiveReply() } }
        _ = await hear(m); #expect(shown(m) == ["One."] && synth.spoken == ["One."])
    }
    @Test func beforeTheFirstSentenceStopChangesNothing() async {
        let m = model(); backend.sentences = ["One."]; backend.before = { _ in m.stopLiveReply() }
        _ = await hear(m); #expect(shown(m) == ["One."])
    }
    @Test func aCardArrivingMidReplyWins() async {
        let m = model(); backend.sentences = ["One.", "Two."]
        backend.before = { i in if i == 1 { await m.submitTyped("I want to die") } }
        _ = await hear(m); #expect(m.crisisCard != nil); #expect(synth.spoken == ["One."]); #expect(synth.stopped == 1)
        #expect(!m.conversation.contains { $0.text.contains("Two") })
    }
    @Test func theCrisisGateStillComesFirst() async {
        let m = model(); backend.sentences = ["One."]
        _ = await hear(m, "I want to die"); #expect(backend.histories.isEmpty && m.crisisCard != nil)
    }
    @Test func aBackendThatDoesNotStreamWorksAsBefore() async {
        let b = FakeBackend(); b.replies = [AssistantReply(text: "Take 400 mg now."), AssistantReply(text: "Fine.")]
        let m = AppModel(settings: AppSettings(store: InMemorySettings()), data: FakeData(), serviceControl: nil, backend: b, crisis: AdviceCrisisRules(), recognizer: nil, synthesizer: nil, notifier: nil)
        await m.submitTyped("a"); await m.submitTyped("b"); #expect(m.conversation.filter { $0.role == .jarvis }.map(\.text) == [ReplyGate.lintRefusal, "Fine."])
    }
    @Test func theGateIsQuick() async {
        let m = model(); let r = LiveReply(source: .typed); m.live = r
        var worst = 0.0
        for i in 0..<8 { let t = Date(); _ = await m.release("Send the pricing for the pilot to the people at the other company before \(["noon", "one", "two", "three", "four", "five", "six", "seven"][i]).", r); worst = max(worst, i == 0 ? 0 : Date().timeIntervalSince(t)) }
        print("GATE worst per sentence \(Int(worst * 1000)) ms (debug build)"); #expect(worst < 0.5)
    }
}
