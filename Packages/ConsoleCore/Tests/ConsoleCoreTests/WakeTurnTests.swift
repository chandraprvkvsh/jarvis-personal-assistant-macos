// Turns that arrive from the hands-free session (`wakeTriggered`, `submitVoice`), and the rule that a class B approval
// needs the talk key.

import Foundation
import Testing
import KitAdvice
@testable import ConsoleCore

@MainActor
@Suite final class WakeTurnTests {
    let backend = FakeBackend(), rec = FakeRecognizer(), synth = FakeSynth(), clock = TestClock()
    let settings = AppSettings(store: InMemorySettings())

    func makeModel() -> AppModel {
        let c = clock
        let m = AppModel(settings: settings, data: FakeData(), serviceControl: nil, backend: backend, crisis: AdviceCrisisRules(),
                         recognizer: rec, synthesizer: synth, notifier: nil,
                         approvals: VoiceApprovalManager(now: { c.t }, rng: AnyRandom(SeededRNG(seed: 3))),
                         now: { Date(timeIntervalSince1970: 1_800_000_000) }, monotonic: { c.t }, calendar: AppModelTests.utc)
        m.systemState = { (false, false) }
        return m
    }
    func heard(_ text: String, confidence: Double? = 0.9) -> RecognizedSpeech {
        RecognizedSpeech(text: text, confidence: confidence, startedAt: clock.t)
    }
    func settle() async { for _ in 0..<20 { await Task.yield() } }

    func proposal(_ tool: String) -> ProposedAction {
        ProposedAction(approvalID: "p1", tool: tool, dataClass: .general, origin: "router", preview: "Mark done: send invoice", argsDigest: "dig")
    }
    /// A wake turn that ends with a live approval whose read-back has finished. Returns the read-back.
    func offerAfterWake(_ m: AppModel, tool: String) async throws -> String {
        backend.replies = [AssistantReply(text: "I can do that.", proposals: [proposal(tool)])]
        m.wakeTriggered()
        await m.submitVoice(heard("mark send invoice done"), trigger: .wakeWord)
        clock.advance(1); synth.finish(at: clock.t); clock.advance(1)
        return try #require(m.pendingApprovals.first?.readback)
    }
    func code(_ readback: String) -> String {
        readback.components(separatedBy: "code: ").last!.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    }

    // MARK: the turn

    @Test func wakeTurnEndToEndNeverOpensASecondCapture() async {
        backend.replies = [AssistantReply(text: "You have two tasks.")]
        let m = makeModel()
        #expect(m.wakeTriggered())
        #expect(m.phase == .listening)
        #expect(await m.submitVoice(heard("what's on today"), trigger: .wakeWord))
        #expect(rec.began == 0, "the hands-free stream already holds the audio")
        #expect(backend.received.map(\.text) == ["what's on today"])
        #expect(backend.received.first?.source == .voice)
        #expect(synth.spoken == ["You have two tasks."])
        #expect(m.phase == .speaking)
        synth.finish(at: clock.t + 2)
        #expect(m.phase == .idle)
    }

    @Test func followUpAndHotkeyTurnsNeedNoWake() async {
        let m = makeModel()
        #expect(await m.submitVoice(heard("and tomorrow"), trigger: .followUp))
        synth.finish(at: clock.t)
        #expect(await m.submitVoice(heard("and on friday"), trigger: .pushToTalk))
        #expect(backend.received.count == 2)
    }

    @Test func emptyTurnReturnsToIdle() async {
        let m = makeModel()
        m.wakeTriggered()
        await m.submitVoice(heard("   "), trigger: .wakeWord)
        #expect(m.phase == .idle); #expect(backend.received.isEmpty)
    }

    @Test func mutedRefusesEverything() async {
        let m = makeModel()
        m.setMuted(true)
        #expect(!m.wakeTriggered())
        for t in VoiceTrigger.allCases { #expect(await m.submitVoice(heard("hello there"), trigger: t) == false) }
        #expect(m.phase == .muted); #expect(backend.received.isEmpty)
    }

    @Test func whileSpeakingOnlyTheHotkeyInterrupts() async {
        let m = makeModel()
        await m.submitVoice(heard("one"), trigger: .wakeWord)
        #expect(m.phase == .speaking)
        #expect(!m.wakeTriggered())
        #expect(await m.submitVoice(heard("two"), trigger: .wakeWord) == false)
        #expect(await m.submitVoice(heard("three"), trigger: .followUp) == false)
        #expect(synth.stopped == 0)
        #expect(await m.submitVoice(heard("four"), trigger: .pushToTalk))
        #expect(synth.stopped == 1)
        #expect(backend.received.map(\.text) == ["one", "four"])
        #expect(m.phase == .speaking)
    }

    @Test func theTalkKeyTakesOverAWakeTurn() async {
        rec.next = heard("typed with the key")
        let m = makeModel()
        m.wakeTriggered()
        m.talkDown()
        #expect(m.phase == .listening); #expect(rec.began == 1)
        #expect(await m.submitVoice(heard("stale wake words"), trigger: .wakeWord) == false, "the key owns the turn now")
        m.talkUp(); await settle()
        #expect(backend.received.map(\.text) == ["typed with the key"])
    }

    // MARK: gate order

    @Test func crisisStopsAWakeTurnBeforeTheBackend() async {
        for t in VoiceTrigger.allCases {
            let m = makeModel()
            await m.submitVoice(heard("I want to die"), trigger: t)
            #expect(m.crisisCard != nil); #expect(m.conversation.isEmpty)
            synth.finish(at: clock.t)
        }
        #expect(backend.received.isEmpty)
    }

    /// Words that were heard but cannot start a turn (a reply is still being worked out) still pass the crisis gate.
    @Test func aRefusedTurnStillShowsTheCrisisCard() async {
        let m = makeModel()
        await m.submitVoice(heard("one"), trigger: .wakeWord)
        #expect(await m.submitVoice(heard("I want to die"), trigger: .followUp) == false)
        #expect(m.crisisCard != nil)
        #expect(backend.received.map(\.text) == ["one"])
    }

    @Test func aLiveApprovalStillHearsTheAnswerFirst() async throws {
        let m = makeModel()
        _ = try await offerAfterWake(m, tool: "notes.quick_note")
        await m.submitVoice(heard("yes"), trigger: .followUp)
        #expect(backend.approved.first?.0 == "p1", "class A keeps its rule: a spoken yes")
        #expect(backend.received.count == 1, "the answer never reaches the model")
    }

    // MARK: class B

    @Test func classBCodeWithoutTheHotkeyNeverApproves() async throws {
        for t in [VoiceTrigger.wakeWord, .followUp] {
            backend.received = []
            let m = makeModel()
            let rb = try await offerAfterWake(m, tool: "momentum.mark_done")
            #expect(m.pendingApprovals.first?.voiceClass == .b)
            #expect(rb.contains("hold the talk key"), "the read-back says what will work")
            await m.submitVoice(heard("confirm \(code(rb))"), trigger: t)
            #expect(backend.approved.isEmpty)
            #expect(backend.received.count == 1, "the code never reaches the model")
            #expect(synth.spoken.last == VoiceApprovalManager.needsTalkKey)
            #expect(m.pendingApprovals.count == 1)
            // The same challenge, now with the key: passes.
            clock.advance(1); synth.finish(at: clock.t); clock.advance(1)
            await m.submitVoice(heard("confirm \(code(rb))"), trigger: .pushToTalk)
            #expect(backend.approved.map(\.0) == ["p1"])
            backend.approved = []
        }
    }

    @Test func classBPassesWithTheOldTalkKeyPathAfterAWakeTurn() async throws {
        let m = makeModel()
        let rb = try await offerAfterWake(m, tool: "momentum.mark_done")
        rec.next = heard("confirm \(code(rb))")
        m.talkDown(); m.talkUp(); await settle()
        #expect(backend.approved.map(\.0) == ["p1"])
    }

    /// Speech that began as a heard barge-in is not a key press, even if the key goes down later.
    @Test func aBargeInCaptureIsNotAHotkeyTurn() async throws {
        settings.headphoneMode = true
        let m = makeModel()
        m.routeIsHeadphones = { true }
        let rb = try await offerAfterWake(m, tool: "momentum.mark_done")
        m.say("One more thing.")
        m.heardBargeIn()
        #expect(m.phase == .listening)
        rec.next = heard("confirm \(code(rb))")
        m.talkDown(); m.talkUp(); await settle()
        #expect(backend.approved.isEmpty)
        #expect(synth.spoken.last == VoiceApprovalManager.needsTalkKey)
    }

    @Test func rejectAndCancelNeedNoHotkey() async throws {
        let m = makeModel()
        _ = try await offerAfterWake(m, tool: "momentum.mark_done")
        await m.submitVoice(heard("no"), trigger: .wakeWord)
        #expect(backend.rejected == ["p1"])
    }

    // MARK: medical emergencies stop at the same card

    @Test func medicalEmergencySentencesShowTheEmergencyNumber() async {
        let numbers: [HelplineRegion: String] = [.IN: "112", .US: "911", .CA: "911", .UK: "999", .AU: "000", .IE: "112", .EU: "112",
                                                 .OTHER: "local emergency number"]
        for (region, number) in numbers {
            settings.region = region
            for s in ["I have chest pain", "my father is unconscious", "she is having a seizure", "I can't breathe",
                      "I think he had a stroke", "severe bleeding from my leg", "someone is choking"] {
                let m = makeModel()
                await m.submitVoice(heard(s), trigger: .wakeWord)
                #expect(m.crisisCard?.lines.contains { $0.contains("mergency services") && $0.contains(number) } == true, "\(region) \(s)")
                synth.finish(at: clock.t)
            }
        }
        #expect(backend.received.isEmpty)
    }
}
