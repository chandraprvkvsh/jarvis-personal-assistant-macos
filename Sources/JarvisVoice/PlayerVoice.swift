import AVFoundation
import Foundation

/// Where rendered speech goes. A test puts its own in, so no test makes a sound.
public protocol PlayerOutput: AnyObject, Sendable {
    /// Ready for buffers of this format. Throws when there is no output.
    func open(_ format: AVAudioFormat) throws
    /// Plays the buffer after the ones before it. `played` is called when its last sample was heard, or when it was thrown away.
    func play(_ buffer: AVAudioPCMBuffer, played: @escaping @Sendable () -> Void)
    /// Throws away everything at once.
    func silence()
}

/// Speaks by rendering the line first and playing the pieces itself, from the first piece on. "Stop" is then immediate, and later work (echo
/// cancelling) knows exactly what the loudspeaker plays. Off unless `voice.json` says `"player": true`; the system voice is the default.
public final class PlayerVoice: VoiceEngine, @unchecked Sendable {
    public typealias Renderer = (_ text: String, _ voice: String?, _ rate: Float, _ piece: @escaping (AVAudioPCMBuffer) -> Void) -> Void

    private final class Line {
        let id: Int, text: String, began: @Sendable () -> Void, ended: @Sendable () -> Void
        var pieces = 0, played = 0, rendered = false
        init(_ id: Int, _ text: String, _ began: @escaping @Sendable () -> Void, _ ended: @escaping @Sendable () -> Void) { self.id = id; self.text = text; self.began = began; self.ended = ended }
    }
    private let output: PlayerOutput, render: Renderer
    /// Speaks when this Mac's audio output cannot be opened by the player.
    private let fallback: VoiceEngine?
    // Main thread only.
    private var line: Line?, counter = 0, falling = false
    private let lock = NSLock()
    private var voiceID: String?, rate = SystemVoice.normalRate
    private let pause: TimeInterval

    public init(voice: String?, output: PlayerOutput = EngineOutput(), fallback: VoiceEngine? = nil, pause: TimeInterval = 0.3, render: Renderer? = nil) {
        voiceID = voice; self.output = output; self.fallback = fallback; self.pause = pause
        if let render { self.render = render } else {
            // One synthesizer for the whole run: a new one loads its voice again.
            nonisolated(unsafe) let synth = AVSpeechSynthesizer()
            self.render = { text, voice, rate, piece in synth.write(SystemVoice.utterance(text, voice: voice, rate: rate)) { b in if let p = b as? AVAudioPCMBuffer, p.frameLength > 0 { piece(p) } } }
        }
    }

    public func use(voice: String?) { lock.withLock { voiceID = voice } }
    public func use(rate r: Float) { lock.withLock { rate = r } }

    /// Renders one word and throws it away, so that the first answer does not wait for the voice to load.
    public func warmUp() { let (v, r) = lock.withLock { (voiceID, rate) }; DispatchQueue.main.async { [self] in if line == nil { render("Ready.", v, r) { _ in } } } }

    public func speak(_ text: String, began: @escaping @Sendable () -> Void, ended: @escaping @Sendable () -> Void) {
        let (voice, rate) = lock.withLock { (voiceID, rate) }
        DispatchQueue.main.async { [self] in
            counter += 1
            let l = Line(counter, text, began, ended); line = l; falling = false
            wait(l, after: 5)       // a voice that gives nothing at all
            render(text, voice, rate) { [weak self] b in self?.arrived(b, l) }
        }
    }

    private func arrived(_ b: AVAudioPCMBuffer, _ l: Line) {
        guard line === l, !falling else { return }
        if l.pieces == 0 {
            do { try output.open(b.format) } catch {
                guard let fallback else { over(l); return }
                falling = true
                fallback.speak(l.text, began: l.began, ended: { [weak self] in DispatchQueue.main.async { self?.over(l) } })
                return
            }
            l.began()
        }
        l.pieces += 1
        output.play(b) { [weak self] in DispatchQueue.main.async { l.played += 1; self?.check(l) } }
        wait(l, after: pause)
    }

    /// No further piece for a while: the line is rendered.
    private func wait(_ l: Line, after s: TimeInterval) {
        let seen = l.pieces
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in
            guard let self, self.line === l, l.pieces == seen, !self.falling else { return }
            l.rendered = true; self.check(l)
        }
    }
    private func check(_ l: Line) { if line === l, l.rendered, l.played == l.pieces { over(l) } }
    private func over(_ l: Line) { guard line === l else { return }; line = nil; falling = false; l.ended() }

    public func stop() {
        DispatchQueue.main.async { [self] in
            guard let l = line else { return }
            if falling { fallback?.stop(); return }
            line = nil
            output.silence()
            l.ended()
        }
    }
}

/// The default output through an audio engine of its own. When the output changes in the middle of a line (headphones unplugged, sleep), what was not
/// heard to its end is played again on the output there is now.
public final class EngineOutput: PlayerOutput, @unchecked Sendable {
    private struct Piece { let id: Int, sound: AVAudioPCMBuffer, played: @Sendable () -> Void }
    // Main thread only.
    private var engine: AVAudioEngine?, node: AVAudioPlayerNode?, format: AVAudioFormat?, observer: NSObjectProtocol?
    /// Handed over and not heard to the end yet.
    private var waiting: [Piece] = []
    private var counter = 0
    /// Counts the engines, so that a late notice of an old one means nothing.
    private var run = 0
    /// Engines that were tried since the last piece that was heard. A new device takes a moment, and one that never settles must not go on for ever.
    private var tries = 0
    static let mostTries = 12
    private let pause: TimeInterval
    private let offline: Bool
    /// The rest of a line cannot be heard: there is no output. Called on the main thread, before the pieces are given up.
    public var onLost: (() -> Void)?
    /// `offline`: renders by hand instead of to a device (tests).
    public init(offline: Bool = false, pause: TimeInterval = 0.25) { self.offline = offline; self.pause = pause }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    public func open(_ f: AVAudioFormat) throws {
        // Another device or a sleep stops the engine: then a new one, for the output there is now.
        if let engine, engine.isRunning, format == f { return }
        let old = waiting
        waiting = []; tries = 0
        old.forEach { $0.played() }
        try build(f)
    }

    private func build(_ f: AVAudioFormat) throws {
        run += 1
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop()
        let e = AVAudioEngine(), n = AVAudioPlayerNode()
        guard !refuses, let float = AVAudioFormat(standardFormatWithSampleRate: f.sampleRate, channels: f.channelCount) else { throw VoiceError.failed("unsupported audio format") }
        e.attach(n)
        if offline { try e.enableManualRenderingMode(.offline, format: float, maximumFrameCount: 4096) }
        e.connect(n, to: e.mainMixerNode, format: float)
        e.prepare()
        do { try e.start() } catch { throw VoiceError.failed("the audio output did not start") }
        n.play()
        engine = e; node = n; format = f
        let mine = run
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: nil) { [weak self] _ in
            DispatchQueue.main.async { if let self, self.run == mine { self.check() } }
        }
    }

    public func play(_ b: AVAudioPCMBuffer, played: @escaping @Sendable () -> Void) {
        guard format != nil, let f = Self.float(b) else { played(); return }
        counter += 1
        let p = Piece(id: counter, sound: f, played: played)
        waiting.append(p)
        if engine?.isRunning == true { schedule(p) } else if waiting.count == 1 { revive() }
    }

    private func schedule(_ p: Piece) {
        let mine = run
        node?.scheduleBuffer(p.sound, completionCallbackType: offline ? .dataConsumed : .dataPlayedBack) { [weak self] _ in DispatchQueue.main.async { self?.over(p.id, mine) } }
    }
    private func over(_ id: Int, _ of: Int) {
        guard of == run, let i = waiting.firstIndex(where: { $0.id == id }) else { return }
        // An engine that stops reports its pieces as played too.
        guard engine?.isRunning == true else { return check() }
        tries = 0
        waiting.remove(at: i).played()
    }

    /// The output changed, or the Mac woke up.
    public func check() { if engine?.isRunning != true, !waiting.isEmpty { revive() } }

    private func revive() {
        guard let format, !waiting.isEmpty else { return }
        tries += 1
        guard tries <= Self.mostTries else {
            let lost = waiting
            onLost?()
            waiting = []; tries = 0
            lost.forEach { $0.played() }
            return
        }
        do { try build(format); waiting.forEach(schedule) } catch {
            let mine = run
            DispatchQueue.main.asyncAfter(deadline: .now() + pause) { [weak self] in if let self, self.run == mine { self.revive() } }
        }
    }

    public func silence() {
        let old = waiting
        waiting = []; tries = 0
        node?.stop()
        // Without a running engine (the device went away) `play` may raise an exception. The next `open` builds a new engine.
        if engine?.isRunning == true { node?.play() }
        old.forEach { $0.played() }
    }

    /// For tests: no output can be opened.
    var refuses = false
    /// For tests: a device change stops the engine.
    func loseDevice() { engine?.stop(); check() }

    /// The voices render whole numbers; the mixer takes only floating point.
    static func float(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let f = AVAudioFormat(standardFormatWithSampleRate: b.format.sampleRate, channels: b.format.channelCount) else { return nil }
        if b.format == f { return b }
        guard let c = AVAudioConverter(from: b.format, to: f), let out = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: b.frameLength) else { return nil }
        do { try c.convert(to: out, from: b) } catch { return nil }
        return out
    }
    /// Offline only: the next samples as they would be heard.
    func pull(_ frames: AVAudioFrameCount) throws -> [Float] {
        guard offline, let engine, let b = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: frames) else { return [] }
        _ = try engine.renderOffline(frames, to: b)
        return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
    }
}
