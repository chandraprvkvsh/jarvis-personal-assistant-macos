import Foundation
import Testing
@testable import ConsoleCore

@Suite final class VoiceStateMachineTests {
    @Test func testPushToTalkHappyPath() {
        var m = VoiceStateMachine()
        #expect(m.handle(.triggerDown(.pushToTalk)) == [.startCapture, .announce("Listening")])
        #expect(m.phase == .listening)
        #expect(m.handle(.triggerUp) == [.stopCapture, .announce("Thinking")])
        #expect(m.handle(.transcript("  what's on today  ")) == [.submit("what's on today")])
        #expect(m.phase == .thinking)
        #expect(m.handle(.replyReady("Two tasks.")) == [.speak("Two tasks.")])
        #expect(m.phase == .speaking)
        _ = m.handle(.speechFinished(at: 10))
        #expect(m.phase == .idle)
    }

    @Test func testEchoTailKeepsMicClosedAfterSpeech() {
        var m = VoiceStateMachine(echoTailSeconds: 0.4)
        _ = m.handle(.replyReady("hello"))
        _ = m.handle(.speechFinished(at: 10))
        _ = m.handle(.tick(10.2))
        #expect(m.handle(.triggerDown(.pushToTalk)) == [.announce("One moment.")], "mic must stay closed inside the 400 ms echo tail")
        #expect(m.phase == .idle)
        _ = m.handle(.tick(10.5))
        #expect(m.handle(.triggerDown(.pushToTalk)).first == .startCapture)
    }

    @Test func testHeardBargeInIgnoredOnSpeakers() {
        var m = VoiceStateMachine(bargeInAllowed: false)
        _ = m.handle(.replyReady("long answer"))
        #expect(m.handle(.bargeIn) == [])
        #expect(m.phase == .speaking)
    }

    @Test func testBargeInWithHeadphonesStopsSpeech() {
        var m = VoiceStateMachine(bargeInAllowed: true)
        _ = m.handle(.replyReady("long answer"))
        #expect(m.handle(.bargeIn) == [.stopSpeaking, .startCapture, .announce("Listening")])
    }

    @Test func testRepeatedFalseBargeInsDisableBargeIn() {
        var m = VoiceStateMachine(bargeInAllowed: true, maxFalseBargeIns: 2)
        for _ in 0..<2 {
            _ = m.handle(.replyReady("x"))
            _ = m.handle(.bargeIn)
            _ = m.handle(.triggerUp)
            _ = m.handle(.transcript(""))
        }
        #expect(!m.bargeInAllowed)
        _ = m.handle(.replyReady("x"))
        #expect(m.handle(.bargeIn) == [])
    }

    @Test func testTalkKeyWhileSpeakingAlwaysInterrupts() {
        var m = VoiceStateMachine(bargeInAllowed: false)
        _ = m.handle(.replyReady("long answer"))
        #expect(m.handle(.triggerDown(.pushToTalk)) == [.stopSpeaking, .startCapture, .announce("Listening")])
    }

    @Test func testMuteBlocksEverything() {
        var m = VoiceStateMachine()
        _ = m.handle(.mute)
        #expect(m.handle(.triggerDown(.pushToTalk)) == [])
        #expect(m.handle(.replyReady("x")) == [], "muted: no audio out")
        _ = m.handle(.unmute)
        #expect(m.phase == .idle)
    }

    @Test func testPausedAllowsPushToTalkButNotWakeWord() {
        var m = VoiceStateMachine()
        _ = m.handle(.pause(reason: "noisy room"))
        #expect(m.handle(.triggerDown(.wakeWord)) == [])
        #expect(m.handle(.triggerDown(.pushToTalk)).first == .startCapture)
    }

    @Test func testPermissionMissingIsAnErrorStateWithText() {
        var m = VoiceStateMachine()
        _ = m.handle(.triggerDown(.pushToTalk))
        let fx = m.handle(.permissionMissing("microphone permission is off"))
        #expect(fx.first == .cancelCapture)
        #expect(m.phase == .error)
        #expect(m.detail == "microphone permission is off")
    }

    @Test func testEveryPhaseHasTextAndSymbol() {
        for p in ListeningPhase.allCases {
            #expect(!p.label.isEmpty); #expect(!p.symbolName.isEmpty); #expect(!p.hint.isEmpty)
        }
        #expect(Set(ListeningPhase.allCases.map(\.symbolName)).count == ListeningPhase.allCases.count, "each phase looks different")
    }

    @Test func testBargeInPolicyFailsClosedOnUnknownRoute() {
        #expect(!BargeInPolicy.allowed(headphoneModeOn: true, routeIsHeadphones: nil))
        #expect(!BargeInPolicy.allowed(headphoneModeOn: false, routeIsHeadphones: true))
        #expect(BargeInPolicy.allowed(headphoneModeOn: true, routeIsHeadphones: true))
    }
}
