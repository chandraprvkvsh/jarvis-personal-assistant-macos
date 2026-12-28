import AVFoundation
import Foundation
import JarvisCore
import JarvisTrace
import KitVoice

/// Something that can say one line. `began` and `ended` are each called once, `ended` also after `stop`.
public protocol VoiceEngine: AnyObject, Sendable {
    func speak(_ text: String, began: @escaping @Sendable () -> Void, ended: @escaping @Sendable () -> Void)
    func stop()
}

public final class SpeechOut: Speaker, @unchecked Sendable {
    public enum Event: Equatable, Sendable { case planned(String), began(String), ended }

    private let engine: VoiceEngine
    private let lock = NSLock()
    /// `done` hears once whether the line was spoken to its end (false: stopped, or never started because of a stop).
    private typealias Line = (id: Int, text: String, done: (@Sendable (Bool) -> Void)?, sounds: [@Sendable () -> Void])
    private var queue: [(text: String, done: (@Sendable (Bool) -> Void)?, sounds: [@Sendable () -> Void])] = []
    private var current: Int?
    /// The line that was told to stop.
    private var stopped: Int?
    private var counter = 0
    private var began = false
    /// The talk key is held: lines wait. Counts the holds, so that an old time limit does not end a new one.
    private var held = false, holds = 0
    private var activity: NSObjectProtocol?
    private var handler: (@Sendable (Event) -> Void)?
    private var log: [String] = []
    private var stopHandler: (@Sendable () -> Void)?
    /// Longest time a line may take before it counts as over (the synthesizer sometimes never reports the end).
    private let limit: @Sendable (String) -> TimeInterval

    public init(engine: VoiceEngine, limit: @escaping @Sendable (String) -> TimeInterval = { 10 + Double($0.count) * 0.2 }) {
        self.engine = engine; self.limit = limit
    }

    public func onEvent(_ h: @escaping @Sendable (Event) -> Void) { lock.withLock { handler = h } }

    /// Told whenever speech is stopped, from wherever. A reply that is still being written must stop too.
    public func onStop(_ h: @escaping @Sendable () -> Void) { lock.withLock { stopHandler = h } }

    /// A line sounds or is just about to. Lines that only wait do not count.
    public var isSounding: Bool { lock.withLock { current != nil } }
    public var isBusy: Bool { lock.withLock { current != nil || !queue.isEmpty } }
    /// The last lines as they were really spoken (memory only).
    public var recent: [String] { lock.withLock { log } }
    /// How many lines were begun since the start; `recent` keeps only the last ones.
    public var total: Int { lock.withLock { counter } }

    /// Returns at once; the line is spoken after the ones before it.
    public func say(_ text: String) async { enqueue(text) }

    /// Stored amounts read "1200 INR", which a voice spells out. Only what is heard changes; the screen keeps the code.
    static func money(_ s: String) -> String {
        [("INR", "rupee"), ("USD", "dollar"), ("EUR", "euro"), ("GBP", "pound")].reduce(s) { out, c in
            out.replacingOccurrences(of: "(?<![\\d.,])1 \(c.0)\\b", with: "1 \(c.1)", options: .regularExpression)
                .replacingOccurrences(of: "(?<=\\d) \(c.0)\\b", with: " \(c.1)s", options: .regularExpression)
        }
    }

    /// `done` may be called on any thread, also before this returns.
    public func enqueue(_ text: String, done: (@Sendable (Bool) -> Void)? = nil) {
        let t = Self.money(SpokenTextPolicy.scrub(text).trimmed)
        guard !t.isEmpty else { done?(true); return }
        // The turn is known here, and whether its answer has begun; the sound comes later, on another thread.
        var sounds: [@Sendable () -> Void] = []
        if let turn = TurnTrace.current {
            sounds.append { turn.mark(.firstSound) }
            if turn.has(.answerReady) { sounds.append { turn.mark(.answerSound) } }
        }
        lock.lock()
        queue.append((t, done, sounds))
        let start = current == nil ? takeNext() : nil
        lock.unlock()
        if let start { play(start) }
    }

    /// Lines wait until `letGo`, so that a recording made meanwhile holds nothing Jarvis says. `atMost`: a release that never comes.
    public func hold(atMost: TimeInterval = 100) {
        let mine = lock.withLock { held = true; holds += 1; return holds }
        DispatchQueue.global().asyncAfter(deadline: .now() + atMost) { [weak self] in
            if let self, self.lock.withLock({ self.held && self.holds == mine }) { self.letGo() }
        }
    }
    public func letGo() {
        lock.lock()
        held = false
        let start = current == nil ? takeNext() : nil
        lock.unlock()
        if let start { play(start) }
    }

    public func stop() async { stopNow() }
    public func stopNow() {
        lock.lock()
        let dropped = queue
        queue = []; stopped = current
        let speaking = current != nil, told = stopHandler
        // Lines that only waited: nobody else will report that they are over.
        if !speaking, !dropped.isEmpty { handler?(.ended) }
        lock.unlock()
        told?()
        dropped.forEach { $0.done?(false) }
        if speaking { engine.stop() }
    }

    private func takeNext() -> Line? {
        guard !held, !queue.isEmpty else { return nil }
        counter += 1; current = counter; began = false
        let (t, done, sounds) = queue.removeFirst()
        log.append(t); if log.count > 50 { log.removeFirst() }
        if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "speaking") }
        handler?(.planned(t))
        return (counter, t, done, sounds)
    }

    private func play(_ line: Line) {
        engine.speak(line.text, began: { [weak self] in self?.started(line) }, ended: { [weak self] in self?.finished(line) })
        DispatchQueue.global().asyncAfter(deadline: .now() + limit(line.text)) { [weak self] in
            guard let self, self.lock.withLock({ self.current == line.id }) else { return }
            self.engine.stop()
            self.finished(line)
        }
    }

    // Events are sent under the lock, so their order is the order of the speech. The handler must not call back in synchronously.
    private func started(_ line: Line) {
        lock.lock(); defer { lock.unlock() }
        guard current == line.id, !began else { return }
        began = true
        line.sounds.forEach { $0() }
        handler?(.began(line.text))
    }

    private func finished(_ line: Line) {
        lock.lock()
        guard current == line.id else { lock.unlock(); return }
        let whole = began && stopped != line.id        // nobody heard a line that never sounded
        let next = takeNext()
        if next == nil {
            handler?(.ended)
            current = nil
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
        }
        lock.unlock()
        line.done?(whole)
        if let next { play(next) }
    }
}

/// The Mac's own voices, on the default output.
public final class SystemVoice: NSObject, VoiceEngine, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    // Main thread only.
    private let synth = AVSpeechSynthesizer()
    private let warmer = AVSpeechSynthesizer()
    private var line: (utterance: AVSpeechUtterance, began: @Sendable () -> Void, ended: @Sendable () -> Void)?
    private let lock = NSLock()
    private var voiceID: String?
    private var rate = SystemVoice.normalRate
    public static let normalRate: Float = 0.48

    public init(voice: String?) { voiceID = voice; super.init(); synth.delegate = self }

    public func use(voice: String?) { lock.withLock { voiceID = voice } }

    public func use(rate r: Float) { lock.withLock { rate = r } }

    static func utterance(_ text: String, voice: String?, rate: Float = normalRate) -> AVSpeechUtterance {
        let u = AVSpeechUtterance(string: text)
        u.voice = VoiceChoice.system(voice)
        u.rate = rate
        return u
    }

    public func speak(_ text: String, began: @escaping @Sendable () -> Void, ended: @escaping @Sendable () -> Void) {
        let (id, rate) = lock.withLock { (voiceID, rate) }
        DispatchQueue.main.async { [self] in
            let u = Self.utterance(text, voice: id, rate: rate)
            line = (u, began, ended)
            synth.speak(u)
        }
    }

    public func stop() {
        DispatchQueue.main.async { [self] in
            if !synth.stopSpeaking(at: .immediate), let l = line { line = nil; l.ended() }
        }
    }

    /// Renders one word and throws it away, so that the first answer does not wait for the voice to load. Makes no sound.
    public func warmUp() {
        let (id, rate) = lock.withLock { (voiceID, rate) }
        DispatchQueue.main.async { [self] in if line == nil { warmer.write(Self.utterance("Ready.", voice: id, rate: rate)) { _ in } } }
    }

    public func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) { DispatchQueue.main.async { [self] in if line?.utterance === u { line?.began() } } }
    public func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) { over(u) }
    public func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) { over(u) }
    private func over(_ u: AVSpeechUtterance) {
        DispatchQueue.main.async { [self] in
            guard let l = line, l.utterance === u else { return }
            line = nil
            l.ended()
        }
    }
}

/// Test voice: renders the line with the real synthesizer and plays it into the pretend microphone, like a loudspeaker next to it.
/// Makes no sound. While the pretend microphone is closed a line takes no time.
public final class LoopbackVoice: VoiceEngine, @unchecked Sendable {
    private let input: FileInput
    private var voice: String?
    private var rate = SystemVoice.normalRate
    private let lock = NSLock()
    private var synth: AVSpeechSynthesizer?
    private var generation = 0
    private var headphones = false

    /// With headphones the microphone does not hear the voice; the line still takes its time.
    public func use(headphones on: Bool) { lock.withLock { headphones = on } }

    public func use(voice id: String?) { lock.withLock { voice = id } }
    public func use(rate r: Float) { lock.withLock { rate = r } }

    public init(input: FileInput, voice: String?) { self.input = input; self.voice = voice }

    public func speak(_ text: String, began: @escaping @Sendable () -> Void, ended: @escaping @Sendable () -> Void) {
        guard input.isOpen else { began(); ended(); return }
        let (mine, voice, rate) = lock.withLock { generation += 1; return (generation, voice, rate) }
        DispatchQueue.main.async { [self] in
            let s = AVSpeechSynthesizer()
            synth = s
            nonisolated(unsafe) var parts: [AVAudioPCMBuffer] = []
            nonisolated(unsafe) var last = 0
            let finish: @Sendable () -> Void = { [self] in
                guard lock.withLock({ mine == generation }), let samples = try? FileInput.samples(parts), !samples.isEmpty,
                      input.play(lock.withLock({ headphones }) ? samples.map { _ in 0 } : samples, done: ended) != nil else { ended(); return }
                began()
            }
            s.write(SystemVoice.utterance(text, voice: voice, rate: rate)) { b in
                if let p = b as? AVAudioPCMBuffer, p.frameLength > 0 { parts.append(p) }
                last += 1
                let seen = last
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { if seen == last { finish() } }
            }
        }
    }

    public func stop() {
        lock.withLock { generation += 1 }
        input.silence()
    }
}
