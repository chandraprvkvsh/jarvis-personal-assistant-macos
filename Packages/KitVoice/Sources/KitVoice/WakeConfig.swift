import Foundation

public struct WakeConfig: Equatable, Sendable {
    public var aliases: Set<String> = ["jarvis's", "jargis", "jargas", "jarbus", "yarbus", "jarways"]
    public var minWakeConfidence: Double = 0.1
    public var leadingSilence: TimeInterval = 0.5
    // Turn taking
    public var endpointSilence: TimeInterval = 0.9
    /// A turn never ends while the audio layer hears speech, but waits no longer than this for it.
    public var voiceHoldCap: TimeInterval = 1.5
    public var bareWakeCueAfter: TimeInterval = 2.0
    public var bareWakeExtra: TimeInterval = 6.0
    public var attendingCap: TimeInterval = 15
    public var dictationSilence: TimeInterval = 2.5
    public var resultCadence: TimeInterval = 1.1
    /// Also the cap while the hotkey is held.
    public var dictationCap: TimeInterval = 90
    public var followUpWindow: TimeInterval = 8
    public var thinkingTimeout: TimeInterval = 90
    /// Unfinalised text that has not changed for this long is taken as it stands (never for an unconfirmed wake).
    public var volatileStall: TimeInterval = 2.0
    // Echo
    public var speakerTail: TimeInterval = 0.6
    public var headphoneTail: TimeInterval = 0.25
    public var selfTextWindow: TimeInterval = 10
    public var selfTextOverlap: Double = 0.6
    /// Shorter commands ("yes", "the bank") are left to the audio-time guard, or nobody could answer a question.
    public var selfTextMinWords: Int = 3
    // Budget
    public var maxCandidates: Int = 6
    public var candidateWindow: TimeInterval = 60
    public var noisePause: TimeInterval = 300
    public var maxBareWakes: Int = 3
    /// Only so many within this time. The name said once a day is no noise.
    public var bareWakeWindow: TimeInterval = 300
    public var prefixRequiredFor: TimeInterval = 600
    /// This many unconfirmed wakes inside `candidateWindow` make answers without the name worthless for `nameRequiredFor`.
    public var noisyCandidates: Int = 2
    public var nameRequiredFor: TimeInterval = 600
    // Dialogue
    /// How long "that one", corrections and "undo" can look back.
    public var dialogueMemory: TimeInterval = 600
    // Recogniser upkeep
    public var recycleEvery: TimeInterval = 600
    public var maxStallRestarts: Int = 3
    public var stallWindow: TimeInterval = 300
    /// A microphone that is plugged in, unplugged or switched is no stall, but one that never settles is.
    public var maxInputChanges: Int = 10
    public var inputChangeWindow: TimeInterval = 60

    public init() {}
}
