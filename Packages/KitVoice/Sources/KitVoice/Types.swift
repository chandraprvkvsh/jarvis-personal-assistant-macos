import Foundation

// The contract between the audio layer (JarvisVoice.StreamRecognizer, SpeechOut) and the pure session logic.
//
// ONE CLOCK. Every TimeInterval here is seconds on the capture-stream clock: 0 when capture first opened, never going backwards.
// The audio layer must keep that clock running across analyzer restarts (add the offset of the new analyzer session to its times)
// and must report speaking intervals on the same clock.

public struct HeardToken: Equatable, Sendable {
    /// As the recogniser wrote it, punctuation included ("Jarvis,"). Surrounding spaces do not matter.
    public var text: String
    public var start: TimeInterval
    public var end: TimeInterval
    /// `transcriptionConfidence` when the recogniser reports one. Volatile results do not.
    public var confidence: Double?

    public init(_ text: String, start: TimeInterval, end: TimeInterval, confidence: Double? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
    }
}

public struct HeardResult: Equatable, Sendable {
    public var tokens: [HeardToken]
    public var isFinal: Bool
    /// `Result.range`.
    public var start: TimeInterval
    public var end: TimeInterval
    /// Capture-clock time at which the result reached the app.
    public var receivedAt: TimeInterval

    public init(tokens: [HeardToken], isFinal: Bool, start: TimeInterval, end: TimeInterval, receivedAt: TimeInterval) {
        self.tokens = tokens
        self.isFinal = isFinal
        self.start = start
        self.end = end
        self.receivedAt = receivedAt
    }

    /// Convenience for a volatile result: plain text over a range.
    public static func volatile(_ text: String, start: TimeInterval, end: TimeInterval, receivedAt: TimeInterval) -> HeardResult {
        let words = text.split(whereSeparator: \.isWhitespace).map { HeardToken(String($0), start: start, end: end) }
        return HeardResult(tokens: words, isFinal: false, start: start, end: end, receivedAt: receivedAt)
    }
}

public enum SessionEvent: Equatable, Sendable {
    case heard(HeardResult)
    /// Now, on the capture clock. Send about every 0.1 s, also while the microphone is closed.
    case tick(TimeInterval)
    /// Jarvis started to speak (`SpeechOut` only). `text` is what is spoken.
    case speechBegan(at: TimeInterval, text: String)
    case speechEnded(at: TimeInterval)
    /// A line was handed to the voice and may sound from now on. `speechBegan` can come late, after the first word was heard already; from here
    /// on everything heard counts as Jarvis' own. Always followed by `speechEnded`, also when the line never sounds.
    case speechPlanned(at: TimeInterval, text: String)
    /// How much later than `speechEnded` the loudspeaker is really quiet (AirPlay, Bluetooth). 0 when never sent.
    case setOutputDelay(TimeInterval)
    case hotkeyDown
    case hotkeyUp
    case setHandsFree(Bool)
    /// Screen locked, call in progress, on battery... Reasons do not stack: send `systemResume` only when none is left.
    case systemPause(String)
    case systemResume
    /// A spoken approval is waiting for an answer: opens the follow-up window after the read-back.
    case approvalLive(Bool)
    /// Jarvis asked a yes, a no or a choice, and nothing has answered it. Unlike `approvalLive` never sent for the open window after a statement.
    /// It lets "cancel", said with the talk key over a line, answer the question. Any submitted request ends it; the host sends it again if need be.
    case questionWaits(Bool)

    case turnFinished
    case setMuted(Bool)
    /// Headphones allow "Jarvis, stop" while speaking. Unknown route = false.
    case setHeadphones(Bool)
    /// The audio layer's watchdog saw speech but no results. Answered with `restartRecognizer`, or state `error` after too many.
    case recognizerStalled
    /// The microphone was plugged in, unplugged or switched, or is not there yet. Answered with `restartRecognizer`; too many count as stalls.
    case inputChanged
    /// Speech, by loudness (`VoiceActivity`), up to this time. Optional: without it a turn ends on the recogniser's word alone.
    case voice(lastSpeechAt: TimeInterval)
    /// Unfinished text of a recogniser that listens only while Jarvis talks. It can only end what Jarvis is saying (`SpokenStop`); it never starts a turn.
    case overheard(HeardResult)
    /// The second recogniser heard the name (`WakeEar`). Optional: without it only the first one wakes.
    case earHeard(WakeEarHit)
    /// The time on the wall, now. Send it at start, after the Mac wakes and when the clock or zone changes. Without it "stop listening
    /// until five" turns hands-free off for good, and a timed pause gets longer by the time the capture clock stood still.
    case localTime(Date, TimeZone)
    /// Continue a timed pause after a restart (send after `setHandsFree(true)`). Silent. The host stores `WakeSession.pausedUntilDate`.
    case pauseListening(for: TimeInterval)
}

public enum SubmitTrigger: String, Equatable, Sendable {
    case wakeWord
    case hotkey
    /// Said in the follow-up window without the wake word. Not a hotkey turn: class B approvals must refuse it.
    case followUp
}

public enum SessionState: Equatable, Sendable {
    case off, armed, attending, dictating, thinking, speaking, followUp
    case paused(String)
    /// Neither depends on the microphone being open: ask `WakeSession.wantsMicrophone`.
    case muted, error
}

/// Earcons. The host decides whether they sound (quiet hours).
public enum Cue: String, Equatable, Sendable, CaseIterable {
    /// Bare "Jarvis" heard, or dictation started: go on.
    case listening
    /// The turn was submitted.
    case accepted
    /// The turn was dropped ("never mind", nothing followed).
    case dismissed
}

public enum SessionEffect: Equatable, Sendable {
    /// Hand the text to the turn controller. `startedAt` = audio time of the first word that counts.
    case submit(text: String, startedAt: TimeInterval, trigger: SubmitTrigger)
    case stopSpeaking
    case cue(Cue)
    /// Sent on every state change.
    case indicator(SessionState)
    /// A line for the HUD (and, if the host wants, `SpeechOut`): a `FixedLine`, or the confirmation of a timed pause, which names its
    /// length or end. Never contains heard text.
    case announce(String)
    case restartRecognizer
}
