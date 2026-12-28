import Foundation

public enum ListeningPhase: String, Codable, Equatable, Sendable, CaseIterable {
    case idle, listening, thinking, speaking, paused, muted, error

    /// Words shown next to the icon and read by VoiceOver. Never colour alone.
    public var label: String {
        switch self {
        case .idle: return "Idle"
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .speaking: return "Speaking"
        case .paused: return "Paused"
        case .muted: return "Muted"
        case .error: return "Voice error"
        }
    }

    /// SF Symbol names (macOS 14 set). UNVERIFIED that every name renders; all are long-standing symbols.
    public var symbolName: String {
        switch self {
        case .idle: return "mic"
        case .listening: return "waveform"
        case .thinking: return "ellipsis.circle"
        case .speaking: return "speaker.wave.2"
        case .paused: return "pause.circle"
        case .muted: return "mic.slash"
        case .error: return "exclamationmark.triangle"
        }
    }

    /// A one-line hint for the user (also the VoiceOver hint).
    public var hint: String {
        switch self {
        case .idle: return "Hold the talk key to speak."
        case .listening: return "Speak now. Release the key when you are done."
        case .thinking: return "Working on it."
        case .speaking: return "Jarvis is answering."
        case .paused: return "Voice is paused for a while. Push to talk still works."
        case .muted: return "The microphone is off. Unmute to talk."
        case .error: return "Voice is not working. See the details."
        }
    }
}

/// What opened a voice turn. Only `pushToTalk` (the talk key) can pass a class B approval.
public enum VoiceTrigger: String, Equatable, Sendable, CaseIterable {
    case pushToTalk, wakeWord
    /// Said in the hands-free follow-up window, without the wake word.
    case followUp
}

/// Inputs to the machine. Everything that happens to the voice layer is one of these.
public enum VoiceEvent: Equatable, Sendable {
    case triggerDown(VoiceTrigger)        // talk key pressed, or wake word heard
    case triggerUp                        // talk key released: end of the utterance
    case transcript(String)               // final text from the recogniser
    case heardTurn(VoiceTrigger)          // the hands-free session hands over a finished utterance (no capture of ours to stop)
    case recognitionFailed(String)        // recogniser error (reason is a short fixed phrase, never audio)
    case replyReady(String)               // text Jarvis will speak
    case speechFinished(at: TimeInterval) // synthesiser finished; monotonic seconds
    case speechCancelled
    case bargeIn                          // owner spoke over Jarvis
    case mute, unmute
    case pause(reason: String), resume
    case permissionMissing(String)
    case reset
    case tick(TimeInterval)               // monotonic seconds, for the echo tail
}

/// What the platform layer must do after a transition. The machine never touches audio itself.
public enum VoiceEffect: Equatable, Sendable {
    case startCapture
    case stopCapture
    case cancelCapture
    case submit(String)       // hand the transcript to the AppModel (crisis gate first, then routing)
    case speak(String)
    case stopSpeaking
    case announce(String)     // VoiceOver/visible status text (no audio)
}

public struct VoiceStateMachine: Equatable, Sendable {
    public private(set) var phase: ListeningPhase = .idle
    public private(set) var detail: String = ""
    /// Monotonic time before which the microphone stays closed (our own speech + echo tail).
    public private(set) var micClosedUntil: TimeInterval = 0
    public private(set) var falseBargeIns: Int = 0
    public var echoTailSeconds: TimeInterval
    public var bargeInAllowed: Bool
    public var maxFalseBargeIns: Int
    private var bargedIn = false
    private var lastNow: TimeInterval = 0

    public init(echoTailSeconds: TimeInterval = 0.4, bargeInAllowed: Bool = false, maxFalseBargeIns: Int = 3) {
        self.echoTailSeconds = echoTailSeconds
        self.bargeInAllowed = bargeInAllowed
        self.maxFalseBargeIns = maxFalseBargeIns
    }

    public var isMicOpenAllowed: Bool {
        switch phase {
        case .muted, .speaking, .thinking, .error: return false
        default: return lastNow >= micClosedUntil
        }
    }

    /// Apply one event; returns the effects for the platform layer. Unknown combinations are ignored (no effect), never a crash.
    public mutating func handle(_ event: VoiceEvent) -> [VoiceEffect] {
        switch event {
        case .tick(let now):
            lastNow = max(lastNow, now)
            return []

        case .reset:
            let wasCapturing = phase == .listening
            let wasSpeaking = phase == .speaking
            phase = .idle; detail = ""; bargedIn = false
            return (wasCapturing ? [.cancelCapture] : []) + (wasSpeaking ? [.stopSpeaking] : [])

        case .mute:
            let effects: [VoiceEffect] = phase == .listening ? [.cancelCapture] : []
            phase = .muted; detail = ""
            return effects + [.announce(ListeningPhase.muted.label)]

        case .unmute:
            guard phase == .muted else { return [] }
            phase = .idle
            return [.announce(ListeningPhase.idle.label)]

        case .pause(let reason):
            guard phase != .muted else { return [] }
            let effects: [VoiceEffect] = phase == .listening ? [.cancelCapture] : []
            phase = .paused; detail = reason
            return effects + [.announce("Paused: \(reason)")]

        case .resume:
            guard phase == .paused else { return [] }
            phase = .idle; detail = ""
            return [.announce(ListeningPhase.idle.label)]

        case .permissionMissing(let what):
            let effects: [VoiceEffect] = phase == .listening ? [.cancelCapture] : []
            phase = .error; detail = what
            return effects + [.announce("Voice error: \(what)")]

        case .triggerDown(let trigger):
            switch phase {
            case .idle:
                // Push-to-talk is an explicit owner action, so it may open the mic even in a paused-by-budget state; the wake
                // word may not (handled below). The echo tail still applies to both.
                guard lastNow >= micClosedUntil else { return [.announce("One moment.")] }
                phase = .listening; detail = ""
                return [.startCapture, .announce(ListeningPhase.listening.label)]
            case .paused:
                guard trigger == .pushToTalk, lastNow >= micClosedUntil else { return [] }
                phase = .listening; detail = ""
                return [.startCapture, .announce(ListeningPhase.listening.label)]
            case .speaking:
                // Pressing the talk key while Jarvis speaks is an explicit stop in every mode (no echo risk: it is a key).
                // Only a *heard* barge-in depends on headphone mode.
                guard trigger == .pushToTalk else { return [] }
                phase = .listening; bargedIn = false
                micClosedUntil = lastNow  // a key press is not echo
                return [.stopSpeaking, .startCapture, .announce(ListeningPhase.listening.label)]
            default:
                return []
            }

        case .triggerUp:
            guard phase == .listening else { return [] }
            phase = .thinking
            return [.stopCapture, .announce(ListeningPhase.thinking.label)]

        case .transcript(let text):
            guard phase == .thinking || phase == .listening else { return [] }
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if clean.isEmpty {
                if bargedIn { falseBargeIns += 1; if falseBargeIns >= maxFalseBargeIns { bargeInAllowed = false } }
                bargedIn = false
                phase = .idle
                return [.announce("I didn't hear anything.")]
            }
            bargedIn = false
            phase = .thinking
            return [.submit(clean)]

        case .heardTurn(let trigger):
            switch phase {
            case .idle, .listening: break
            case .paused, .speaking: guard trigger == .pushToTalk else { return [] }
            default: return []
            }
            let wasSpeaking = phase == .speaking
            phase = .thinking; detail = ""; bargedIn = false
            return (wasSpeaking ? [.stopSpeaking] : []) + [.announce(ListeningPhase.thinking.label)]

        case .recognitionFailed(let reason):
            guard phase == .listening || phase == .thinking else { return [] }
            phase = .idle; detail = reason
            return [.announce("I couldn't hear that: \(reason)")]

        case .replyReady(let text):
            // Muted: no audio out either. Listening: the microphone is open, so speaking would break half duplex and the key's release
            // would no longer end the capture. The text still shows in the window.
            guard phase != .muted, phase != .listening else { return [] }
            if text.isEmpty { phase = .idle; return [] }
            phase = .speaking
            return [.speak(text)]

        case .speechFinished(let at):
            lastNow = max(lastNow, at)
            micClosedUntil = at + echoTailSeconds
            guard phase == .speaking else { return [] }
            phase = .idle
            return [.announce(ListeningPhase.idle.label)]

        case .speechCancelled:
            micClosedUntil = lastNow + echoTailSeconds
            guard phase == .speaking else { return [] }
            phase = .idle
            return []

        case .bargeIn:
            // A heard voice over our speech. Only meaningful with headphones (no echo path); otherwise ignored.
            guard phase == .speaking, bargeInAllowed else { return [] }
            phase = .listening; bargedIn = true
            micClosedUntil = lastNow
            return [.stopSpeaking, .startCapture, .announce(ListeningPhase.listening.label)]
        }
    }
}

/// Barge-in rule: only in headphone mode, only while the output route is headphones. Speakers => half-duplex, always.
public enum BargeInPolicy {
    public static func allowed(headphoneModeOn: Bool, routeIsHeadphones: Bool?) -> Bool {
        // Unknown route counts as speakers (fail closed).
        headphoneModeOn && routeIsHeadphones == true
    }
}
