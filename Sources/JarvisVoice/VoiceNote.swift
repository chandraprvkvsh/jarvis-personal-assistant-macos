import Foundation

/// Why a request was thrown away as a whole, though it was meant for Jarvis.
public enum LostRequest: Equatable, Sendable {
    /// The talk key counted as held longer than a request may take.
    case heldTooLong
    /// Sound is missing in the middle of it, or recognition broke off: the rest may say the opposite of what was said.
    case soundMissing
    /// The talk key was pressed again, or the screen was locked, and its release never came.
    case releaseLost

    /// What the user reads. The words that were heard are shown with it, to be read and never sent.
    public func line(heard: String = "") -> String {
        let why: String
        switch self {
        case .heldTooLong: why = "I listened for a minute and a half and stopped. Nothing was sent. Hold the key and say it again."
        case .soundMissing: why = "A part of what you said did not reach me, so I did nothing. Please say it again."
        case .releaseLost: why = "I did not notice when you let go of the talk key, so I threw that recording away. Nothing was sent. Hold the key and say it again."
        }
        let words = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? why : why + "\n\nWhat I had heard: \"\(words.prefix(1500))\""
    }
}

/// Something the user may wonder about. It is shown in the panel and never spoken, and never holds what was heard: it may have been a guest or a film.
public enum VoiceNote: Equatable, Sendable {
    /// Said after an answer, without the name.
    case notForMe
    /// The same, but the words were too uncertain.
    case unsure
    case needsHey

    public var line: String {
        switch self {
        case .notForMe: return "I heard something, but it did not sound meant for me. Say \"Jarvis\" first if it was."
        case .unsure: return "I was not sure what I heard, so I did nothing. Say it again with \"Jarvis\" first."
        case .needsHey: return "I heard my name without \"hey\" in front of it, so I did nothing. Say \"hey Jarvis\"."
        }
    }
}

/// Trouble with hearing or speaking that the user would otherwise only notice as silence. Pure: it decides what is told, and that nothing is told again
/// and again.
public struct VoiceNotices: Sendable {
    public struct Told: Equatable, Sendable {
        public var line: String
        /// The panel comes up with it. Never when another app records: that may be a call with a shared screen.
        public var comesUp = false
        /// Said as well, where an unasked line may be said.
        public var aloud = false
    }
    static let battery = "I have stopped listening for my name, because this Mac is on battery. The talk key still works. To change that, tell me to listen on battery."
    static let microphoneTaken = "Another app is using the microphone, so I am not listening for my name until it is done. The talk key still works."
    public static let outputLost = Told(line: "The sound output went away while I was speaking. What I wanted to say is on the screen.", comesUp: true)
    static let otherVoice = "My usual voice is not ready, so the Mac's own voice speaks for now."
    static let noSpokenStop = "The speech part that hears \"stop\" while I talk is not working on this Mac. The talk key, Control+Option+J, always stops me. The menu bar item \"Download speech model\" may bring it back."

    private var toldBattery = false, toldVoice = false, toldStop = false, others = 0, pausedFor: String?
    public init() {}

    /// `reason`: why listening is paused, nil when it is not. The second value: the line about the last pause is out of date.
    public mutating func paused(_ reason: String?) -> (told: Told?, over: Bool) {
        guard reason != pausedFor else { return (nil, false) }
        let had = [SystemConditions.onBatteryReason, SystemConditions.microphoneReason].contains(pausedFor)
        pausedFor = reason
        switch reason {
        case SystemConditions.onBatteryReason?:
            defer { toldBattery = true }
            return (Told(line: Self.battery, comesUp: !toldBattery, aloud: !toldBattery), false)
        case SystemConditions.microphoneReason?: return (Told(line: Self.microphoneTaken), false)
        default: return (nil, had)       // a locked screen shows nothing, and the other pauses have lines of their own
        }
    }

    /// A line was begun by the usual voice, or the Mac's own had to take it. The first line after the launch may come before the usual voice is loaded.
    public mutating func spoke(usual: Bool, midway: Bool = false) -> Told? {
        guard !usual else { others = 0; toldVoice = false; return nil }
        others += 1
        guard !toldVoice, midway || others >= 2 else { return nil }
        toldVoice = true
        return Told(line: Self.otherVoice)
    }

    /// Whether "stop" can be heard over Jarvis' own voice. Told once until it works again.
    public mutating func spokenStop(_ works: Bool) -> Told? {
        guard !works else { toldStop = false; return nil }
        defer { toldStop = true }
        return toldStop ? nil : Told(line: Self.noSpokenStop, comesUp: true)
    }
}
