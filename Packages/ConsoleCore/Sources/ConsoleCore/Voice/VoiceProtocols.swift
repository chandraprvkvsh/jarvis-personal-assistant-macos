import Foundation

public enum RecognizerError: Error, Equatable, Sendable {
    case notAuthorized(String)   // "microphone" or "speech recognition"
    case onDeviceUnavailable     // the locale has no on-device model: we refuse server recognition
    case unavailable
    case failed(String)
}

/// One final recognition result. `confidence` is 0...1 (nil = the engine gave none: spoken approvals then fail closed).
public struct RecognizedSpeech: Equatable, Sendable {
    public var text: String
    public var confidence: Double?
    /// Monotonic seconds when capture began (the approval window check needs it).
    public var startedAt: TimeInterval
    public init(text: String, confidence: Double?, startedAt: TimeInterval) { self.text = text; self.confidence = confidence; self.startedAt = startedAt }
}

/// Push-to-talk recogniser: `begin()` opens the mic, `finish()` closes it and returns the final transcript.
@MainActor
public protocol SpeechRecognizing: AnyObject {
    var isOnDevice: Bool { get }
    var onPartial: ((String) -> Void)? { get set }
    func begin() throws
    /// Stops capture and returns the best final transcript (text "" when nothing was heard).
    func finish() async -> RecognizedSpeech
    /// Stops capture and drops everything heard (mute, reset).
    func cancel()
}

public struct VoiceDescriptor: Equatable, Hashable, Codable, Sendable {
    public enum Quality: Int, Codable, Comparable, Sendable {
        case standard = 1, enhanced = 2, premium = 3
        public static func < (a: Quality, b: Quality) -> Bool { a.rawValue < b.rawValue }
    }
    public enum Gender: String, Codable, Sendable { case female, male, unspecified }

    public var identifier: String
    public var name: String
    public var language: String   // BCP-47, e.g. en-US, en-IN, en-GB, hi-IN
    public var quality: Quality
    public var gender: Gender

    public init(identifier: String, name: String, language: String, quality: Quality, gender: Gender) {
        self.identifier = identifier; self.name = name; self.language = language; self.quality = quality; self.gender = gender
    }
}

@MainActor
public protocol SpeechSynthesizing: AnyObject {
    /// True while any utterance is playing or queued.
    var isSpeaking: Bool { get }
    /// Called on the main actor when ONE utterance finished playing: (token returned by `speak`, monotonic seconds).
    /// Per-utterance, so a spoken approval window opens only when the read-back itself has finished, not an earlier reply.
    var onFinished: ((Int, TimeInterval) -> Void)? { get set }
    var onCancelled: (() -> Void)? { get set }
    func availableVoices() -> [VoiceDescriptor]
    /// Select by identifier; false when the identifier is not installed (the caller then falls back to the ranked list).
    @discardableResult func selectVoice(identifier: String) -> Bool
    /// Queue `text`; returns a token identifying this utterance in `onFinished`.
    @discardableResult func speak(_ text: String) -> Int
    func stop()
}

public enum VoiceRanking {
    public static let preferredNames = ["Ava", "Zoe", "Samantha", "Allison", "Susan", "Serena", "Kate", "Isha", "Veena", "Lekha"]
    public static let preferredLanguages = ["en-IN", "en-US", "en-GB", "en-AU", "en-IE"]

    public static func ranked(_ voices: [VoiceDescriptor], preferredLanguages langs: [String] = preferredLanguages) -> [VoiceDescriptor] {
        let english = voices.filter { $0.language.lowercased().hasPrefix("en") }
        func nameRank(_ v: VoiceDescriptor) -> Int {
            // "Ava (Premium)" and "Ava" both match "Ava".
            let base = v.name.split(separator: "(").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? v.name
            return preferredNames.firstIndex(of: base) ?? preferredNames.count
        }
        func langRank(_ v: VoiceDescriptor) -> Int { langs.firstIndex(of: v.language) ?? langs.count }
        func genderRank(_ v: VoiceDescriptor) -> Int {
            switch v.gender { case .female: return 0; case .unspecified: return nameRank(v) < preferredNames.count ? 0 : 1; case .male: return 2 }
        }
        return english.filter { $0.gender != .male }.sorted { a, b in
            if genderRank(a) != genderRank(b) { return genderRank(a) < genderRank(b) }
            if a.quality != b.quality { return a.quality > b.quality }
            if nameRank(a) != nameRank(b) { return nameRank(a) < nameRank(b) }
            if langRank(a) != langRank(b) { return langRank(a) < langRank(b) }
            return a.identifier < b.identifier
        }
    }

    /// The user's saved choice if installed, else the best ranked voice, else nil (the system default voice is then used and the
    /// Settings view says so).
    public static func choose(saved: String?, installed: [VoiceDescriptor]) -> VoiceDescriptor? {
        if let saved, let v = installed.first(where: { $0.identifier == saved }) { return v }
        return ranked(installed).first
    }

    /// Hindi-capable voices for a later Hinglish option. Listed, not auto-selected.
    public static func hindiCapable(_ voices: [VoiceDescriptor]) -> [VoiceDescriptor] {
        voices.filter { $0.language == "hi-IN" || $0.language == "en-IN" }.sorted { $0.quality > $1.quality }
    }
}
