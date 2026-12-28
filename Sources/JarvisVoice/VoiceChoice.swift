import AVFoundation
import Foundation

/// Picks the voice: the saved choice if it is installed and female, else the best installed female English voice.
public struct VoiceCandidate: Equatable, Sendable {
    public var id: String, name: String, language: String
    public var female: Bool
    /// 1 default, 2 enhanced, 3 premium.
    public var quality: Int
    public init(id: String, name: String, language: String, female: Bool, quality: Int) {
        self.id = id; self.name = name; self.language = language; self.female = female; self.quality = quality
    }
}

public enum VoiceChoice {
    static let preferred = ["Ava", "Zoe", "Samantha", "Tara", "Allison", "Susan", "Serena", "Kate", "Karen", "Moira", "Tessa"]

    /// Asked for by the user. They exist only as downloads (Enhanced, Premium) and win as soon as one is there.
    static let wanted = ["Ava", "Zoe"]

    /// Female English voices, best first: the neural ones, the wanted ones, then quality, then name; the order is stable.
    public static func ranked(_ all: [VoiceCandidate]) -> [VoiceCandidate] {
        func place(_ v: VoiceCandidate) -> Int { preferred.firstIndex { v.name.hasPrefix($0) } ?? preferred.count }
        func first(_ v: VoiceCandidate) -> Int {
            if let i = NeuralSpeaker.allCases.firstIndex(where: { $0.id == v.id }) { return 10 - i }
            // Whatever quality macOS reports for them: it says 2 for some premium voices.
            if wanted.contains(where: { v.name.hasPrefix($0) }) { return 1 }
            // Voices of Siri come through the public interface by accident and may vanish: to choose, never by default.
            return v.id.contains(".siri.") || v.id.contains("gryphon") ? -1 : 0
        }
        return all.filter { $0.female && $0.language.hasPrefix("en") }
            .sorted { (first($0), quality($0), -place($0), $1.name) > (first($1), quality($1), -place($1), $0.name) }
    }

    static func quality(_ v: VoiceCandidate) -> Int { v.id.contains("premium") ? max(3, v.quality) : v.id.contains("enhanced") ? max(2, v.quality) : v.quality }

    public static func pick(_ all: [VoiceCandidate], saved: String?) -> VoiceCandidate? {
        let mine = ranked(all)
        return mine.first { $0.id == saved } ?? mine.first
    }

    /// The voice of the Mac that really speaks: the one asked for when it is there and female, else the best female one. Without this the system would
    /// put in its default for the language, which may be a man's.
    static func system(_ id: String?) -> AVSpeechSynthesisVoice? {
        if let v = id.flatMap(AVSpeechSynthesisVoice.init(identifier:)), v.gender == .female { return v }
        let all = installed()
        // No female English voice at all: a female one of another language before a man's.
        return (pick(all, saved: nil) ?? all.first { $0.female }).flatMap { AVSpeechSynthesisVoice(identifier: $0.id) } ?? AVSpeechSynthesisVoice(language: "en-US")
    }

    /// The voices of the Mac, listed once and kept. Listing them on the main thread while macOS reports a change of voices never returns, so a
    /// change is read by `refresh`, in the background.
    private static let kept = VoiceList {
        AVSpeechSynthesisVoice.speechVoices().map {
            VoiceCandidate(id: $0.identifier, name: $0.name, language: $0.language, female: $0.gender == .female, quality: $0.quality.rawValue)
        }
    }
    public static func installed() -> [VoiceCandidate] { kept.all }
    /// Lists them again off the main thread, then calls `done` on it.
    public static func refresh(_ done: @escaping @Sendable () -> Void) { kept.refresh(done) }
}

final class VoiceList: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [VoiceCandidate]?
    private let read: @Sendable () -> [VoiceCandidate]
    init(_ read: @escaping @Sendable () -> [VoiceCandidate]) { self.read = read }
    var all: [VoiceCandidate] {
        if let l = lock.withLock({ list }) { return l }
        let l = read()
        lock.withLock { list = l }
        return l
    }
    func refresh(_ done: @escaping @Sendable () -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let l = self.read()
            self.lock.withLock { self.list = l }
            DispatchQueue.main.async(execute: done)
        }
    }
}

/// The kinds of English that can be listened for.
public enum SpokenLanguage {
    static let known = ["en-US", "en-IN", "en-GB", "en-AU", "en-CA", "en-IE", "en-NZ", "en-SG", "en-ZA"]
    /// "en_IN" is "en-IN"; a Mac in another language, or in a kind of English nobody listens for, is "en-US".
    public static func fitting(_ identifier: String) -> String {
        let id = Locale(identifier: identifier).identifier(.bcp47).split(separator: "-").prefix(2).joined(separator: "-")
        return known.contains(id) ? id : "en-US"
    }
    public static var ofThisMac: String { fitting(Locale.current.identifier) }
}

public enum ExpectedWords {
    static let commands = ["remind me to", "snooze", "undo", "mark it as done", "delete the task", "what is overdue", "what is due today", "follow up with", "take a note", "Vitalis", "stop listening"]
    /// Apple asks for a hundred at most; the most pressing tasks come first in `titles`.
    public static func list(titles: [String]) -> [String] {
        commands + titles.map { String($0.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(60)
    }
}

/// `voice.json` in the data folder, owner-only. A missing or damaged file means the safe defaults: hands-free off.
public struct VoiceSettings: Codable, Equatable, Sendable {
    /// The user's wish. A missing microphone permission does not change it.
    public var handsFree = false
    /// Said "stop listening": the next press of the hotkey turns hands-free on again.
    public var stoppedByVoice = false
    public var wakeOnBattery = false
    /// Answer only to "hey" and the name.
    public var heyFirst = false
    /// Hears the name far more often in noise; costs more processor time and answers now and then to a similar name.
    public var secondEar = true
    public var voice: String?
    /// The language listened for. Follows the Mac until the user chooses one.
    public var locale: String { get { chosenLocale ?? SpokenLanguage.ofThisMac } set { chosenLocale = newValue } }
    /// Files written before this key existed held "en-US" without anybody having chosen it.
    private var chosenLocale: String?
    /// "Stop listening for an hour": when it ends. Outlives a restart.
    public var pausedUntil: Date?
    /// Speak through `PlayerVoice` instead of the system's own playback. Off until it was tried on real loudspeakers.
    public var player = false
    /// "Speak replies" is off. Outlives a restart: a silenced Jarvis must not talk again after the next login.
    public var muted = false
    /// Take Jarvis' own voice out of the microphone while it speaks, so that "stop" is heard over the loudspeaker. Off until it was tried on a real
    /// microphone: it is the system's voice processing, which may also make other sound quieter.
    public var echoCancel = false
    public init() {}

    enum CodingKeys: String, CodingKey { case handsFree, stoppedByVoice, wakeOnBattery, heyFirst, secondEar, voice, locale, chosenLocale, pausedUntil, player, muted, echoCancel }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        handsFree = try c.decodeIfPresent(Bool.self, forKey: .handsFree) ?? false
        stoppedByVoice = try c.decodeIfPresent(Bool.self, forKey: .stoppedByVoice) ?? false
        wakeOnBattery = try c.decodeIfPresent(Bool.self, forKey: .wakeOnBattery) ?? false
        heyFirst = try c.decodeIfPresent(Bool.self, forKey: .heyFirst) ?? false
        secondEar = try c.decodeIfPresent(Bool.self, forKey: .secondEar) ?? true
        voice = try c.decodeIfPresent(String.self, forKey: .voice)
        pausedUntil = try c.decodeIfPresent(Date.self, forKey: .pausedUntil)
        player = try c.decodeIfPresent(Bool.self, forKey: .player) ?? false
        echoCancel = try c.decodeIfPresent(Bool.self, forKey: .echoCancel) ?? false
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        chosenLocale = try c.decodeIfPresent(String.self, forKey: .chosenLocale)
        if chosenLocale == nil, let old = try c.decodeIfPresent(String.self, forKey: .locale), old != "en-US" { chosenLocale = old }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(handsFree, forKey: .handsFree); try c.encode(stoppedByVoice, forKey: .stoppedByVoice); try c.encode(wakeOnBattery, forKey: .wakeOnBattery)
        try c.encode(heyFirst, forKey: .heyFirst); try c.encode(secondEar, forKey: .secondEar); try c.encodeIfPresent(voice, forKey: .voice)
        try c.encodeIfPresent(chosenLocale, forKey: .chosenLocale); try c.encodeIfPresent(pausedUntil, forKey: .pausedUntil); try c.encode(player, forKey: .player); try c.encode(echoCancel, forKey: .echoCancel)
        try c.encode(muted, forKey: .muted)
    }

    public static func path(dataDir: String) -> String { (dataDir as NSString).appendingPathComponent("voice.json") }

    public static func load(dataDir: String) -> VoiceSettings {
        guard let d = FileManager.default.contents(atPath: path(dataDir: dataDir)), let s = try? JSONDecoder().decode(VoiceSettings.self, from: d) else { return VoiceSettings() }
        return s
    }

    public func save(dataDir: String) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try e.encode(self), target = Self.path(dataDir: dataDir), temp = target + ".\(getpid()).new"
        // Created owner-only, then moved into place: never readable by others, never half written.
        guard FileManager.default.createFile(atPath: temp, contents: data, attributes: [.posixPermissions: 0o600]) else { throw VoiceError.failed("voice.json could not be written") }
        guard rename(temp, target) == 0 else { unlink(temp); throw VoiceError.failed("voice.json could not be replaced") }
    }
}
