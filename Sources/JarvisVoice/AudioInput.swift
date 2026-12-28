import AVFoundation

/// Where audio comes from: the microphone, or generated clips in tests. Everything after `handler` is the same code for both.
public protocol AudioInput: AnyObject, Sendable {
    /// Calls `handler` with each buffer and the capture-clock time of its first sample. `failed` = the input stopped by itself.
    func start(handler: @escaping @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void, failed: @escaping @Sendable (String) -> Void) throws
    func stop()
    /// Jarvis begins or ends to speak.
    func expectEcho(_ on: Bool)
}
public extension AudioInput { func expectEcho(_ on: Bool) {} }

struct EchoCancelling: Equatable, Sendable {
    /// A run that ends sooner than this for a device change was ended by the cancelling itself, not by a plug.
    static let short: TimeInterval = 3, mostShort = 2
    /// Without one buffer for so long it delivers nothing.
    static let silent: TimeInterval = 3
    var wanted = false { didSet { if wanted != oldValue { gaveUp = false; shorts = 0 } } }
    private(set) var gaveUp = false
    private var shorts = 0, startedAt: TimeInterval?, heard = false

    /// Whether the run that begins now is to use it.
    mutating func begin(at t: TimeInterval) -> Bool { heard = false; startedAt = wanted && !gaveUp ? t : nil; return startedAt != nil }
    mutating func buffer() { heard = true }
    /// The engine did not start with it.
    mutating func refused() { gaveUp = true; startedAt = nil }
    mutating func deviceChanged(at t: TimeInterval) {
        guard let s = startedAt else { return }
        shorts = t - s < Self.short ? shorts + 1 : 0
        if shorts >= Self.mostShort { gaveUp = true }
    }
    mutating func ended(at t: TimeInterval) {
        if let s = startedAt, !heard, t - s >= Self.silent { gaveUp = true }
        startedAt = nil
    }
}

/// The microphone. Buffers are handed on and dropped; nothing is written anywhere.
public final class MicrophoneInput: AudioInput, @unchecked Sendable {
    static let changed = "the audio device changed", missing = "no microphone"
    /// The device went away, came back or is not ready yet. That is no fault of the recogniser.
    static func isDeviceChange(_ e: VoiceError) -> Bool { e == .failed(changed) || e == .failed(missing) }

    private let clock: CaptureClock
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private let lock = NSLock()
    private var cancelling = EchoCancelling(), echo = false

    public init(clock: CaptureClock, cancelsEcho: Bool = false) { self.clock = clock; cancelling.wanted = cancelsEcho }

    /// Counts from the next `start`.
    public func use(echoCancelling on: Bool) { lock.withLock { cancelling.wanted = on } }

    /// The cancelling works on the sound only while Jarvis speaks; at all other times the recognisers get the plain microphone.
    public func expectEcho(_ on: Bool) { lock.withLock { echo = on; if let n = engine?.inputNode, n.isVoiceProcessingEnabled { n.isVoiceProcessingBypassed = !on } } }

    public func start(handler: @escaping @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void, failed: @escaping @Sendable (String) -> Void) throws {
        stop()
        // Never let a missing permission show a system prompt from here: only the user's click on the menu asks.
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw VoiceError.noPermission }
        if lock.withLock({ cancelling.begin(at: clock.now) }) {
            do { return try run(cancelsEcho: true, handler, failed) } catch { lock.withLock { cancelling.refused() } }
        }
        try run(cancelsEcho: false, handler, failed)
    }

    private func run(cancelsEcho: Bool, _ handler: @escaping @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void, _ failed: @escaping @Sendable (String) -> Void) throws {
        let engine = AVAudioEngine()
        if cancelsEcho {
            try engine.inputNode.setVoiceProcessingEnabled(true)
            engine.inputNode.isVoiceProcessingAGCEnabled = false
            // Music and calls stay as loud as they can.
            engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            engine.inputNode.isVoiceProcessingBypassed = !lock.withLock { echo }
        }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceError.failed(Self.missing) }
        let clock = self.clock
        let size = AVAudioFrameCount(format.sampleRate / 10)
        let tap: AVAudioNodeTapBlock = { [weak self] buffer, time in
            if cancelsEcho { self?.lock.withLock { self?.cancelling.buffer() } }
            let start = time.isHostTimeValid ? clock.time(host: time.hostTime) : clock.now - Double(buffer.frameLength) / buffer.format.sampleRate
            handler(buffer, start)
        }
        // The device may switch between the line that read the format and this one. The old call then ends the whole app; the new one only fails.
        if #available(macOS 27, *) {
            do { try engine.inputNode.__installTap(onBus: 0, bufferSize: size, format: format, error: (), block: tap) } catch { throw VoiceError.failed(Self.missing) }
        } else { engine.inputNode.installTap(onBus: 0, bufferSize: size, format: format, block: tap) }
        // Device plugged, unplugged or switched: the engine has stopped and its format may be wrong.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { [weak self] _ in
            self?.lock.withLock { self?.cancelling.deviceChanged(at: clock.now) }
            failed(Self.changed)
        }
        engine.prepare()
        do { try engine.start() } catch {
            engine.inputNode.removeTap(onBus: 0)
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            throw VoiceError.failed("the microphone did not start")
        }
        lock.withLock { self.engine = engine }
    }

    public func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        let old = lock.withLock { () -> AVAudioEngine? in defer { engine = nil }; cancelling.ended(at: clock.now); return engine }
        old?.inputNode.removeTap(onBus: 0)
        old?.stop()
    }
}

/// A pretend microphone for tests: silence in real time, with clips mixed in when they are fed. Never opens an audio device.
public final class FileInput: AudioInput, @unchecked Sendable {
    public static let rate = 48_000.0
    static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
    private static let chunk = 4_800

    private struct Track { var samples: [Float]; var position = 0; var done: (@Sendable () -> Void)? }
    private let clock: CaptureClock
    private let lock = NSLock()
    private var tracks: [Track] = []
    private var timer: DispatchSourceTimer?
    private var next: TimeInterval = 0

    public init(clock: CaptureClock) { self.clock = clock }

    public var isOpen: Bool { lock.withLock { timer != nil } }

    public func start(handler: @escaping @Sendable (AVAudioPCMBuffer, TimeInterval) -> Void, failed: @escaping @Sendable (String) -> Void) throws {
        stop()
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "jarvis.voice.file-input", qos: .userInteractive))
        lock.withLock { next = clock.now; timer = t }
        t.schedule(deadline: .now() + 0.1, repeating: 0.1, leeway: .milliseconds(2))
        t.setEventHandler { [weak self] in
            guard let self else { return }
            // A buffer exists when its last sample does. Catches up after a late timer.
            while let (b, at, done) = self.due() { handler(b, at); done.forEach { $0() } }
        }
        t.resume()
    }

    private func due() -> (AVAudioPCMBuffer, TimeInterval, [@Sendable () -> Void])? {
        lock.lock(); defer { lock.unlock() }
        let length = Double(Self.chunk) / Self.rate
        guard timer != nil, next + length <= clock.now else { return nil }
        let at = next
        next += length
        let (samples, done) = mix(Self.chunk)
        return (Self.buffer(samples), at, done)
    }

    private func mix(_ n: Int) -> ([Float], [@Sendable () -> Void]) {
        var out = [Float](repeating: 0, count: n)
        for i in tracks.indices {
            let take = min(n, tracks[i].samples.count - tracks[i].position)
            for k in 0..<take { out[k] += tracks[i].samples[tracks[i].position + k] }
            tracks[i].position += take
        }
        let done = tracks.filter { $0.position >= $0.samples.count }.compactMap(\.done)
        tracks.removeAll { $0.position >= $0.samples.count }
        return (out.map { max(-1, min(1, $0)) }, done)
    }

    public func stop() {
        lock.lock()
        timer?.cancel(); timer = nil
        let done = tracks.compactMap(\.done)
        tracks = []
        lock.unlock()
        done.forEach { $0() }
    }

    /// Mixes samples in from the next buffer on. Returns the capture time of the first one, or nil when the input is closed.
    @discardableResult
    public func play(_ samples: [Float], done: (@Sendable () -> Void)? = nil) -> TimeInterval? {
        lock.lock(); defer { lock.unlock() }
        guard timer != nil else { return nil }
        tracks.append(Track(samples: samples, done: done))
        return next
    }

    /// Drops what is still playing (used for Jarvis' own rendered voice when it is told to stop).
    public func silence() {
        lock.lock()
        let done = tracks.compactMap(\.done)
        tracks.removeAll { $0.done != nil }
        lock.unlock()
        done.forEach { $0() }
    }

    /// Feeds a clip. Returns when its speech starts and ends (the quiet edges of the file do not count).
    public func feed(_ url: URL) throws -> (start: TimeInterval, end: TimeInterval) {
        let s = try Self.load(url)
        guard let first = s.firstIndex(where: { abs($0) > 0.01 }), let last = s.lastIndex(where: { abs($0) > 0.01 }) else { throw VoiceError.failed("the clip is silent") }
        guard let at = play(s) else { throw VoiceError.failed("the microphone is closed (hands-free off, paused or muted)") }
        return (at + Double(first) / Self.rate, at + Double(last) / Self.rate)
    }

    static func load(_ url: URL) throws -> [Float] {
        let f = try AVAudioFile(forReading: url)
        guard f.length > 0, Double(f.length) / f.processingFormat.sampleRate <= 600,
              let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)) else { throw VoiceError.failed("empty or too long") }
        try f.read(into: b)
        return try samples([b])
    }

    /// Any PCM buffers as mono samples at `rate`.
    static func samples(_ buffers: [AVAudioPCMBuffer]) throws -> [Float] {
        guard let first = buffers.first else { return [] }
        let r = try Resampler(from: first.format, to: format)
        let out = try (buffers.map { try r.convert($0) } + [r.flush()])
        return out.flatMap { b in Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength))) }
    }

    static func buffer(_ s: [Float]) -> AVAudioPCMBuffer {
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(s.count))!
        b.frameLength = AVAudioFrameCount(s.count)
        s.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: s.count) }
        return b
    }
}

/// Sample-rate and format conversion that keeps its filter state between buffers.
final class Resampler {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat

    init(from: AVAudioFormat, to: AVAudioFormat) throws {
        guard let c = AVAudioConverter(from: from, to: to) else { throw VoiceError.failed("unsupported audio format") }
        // Microphone arrays: the first channel. There is no defined way to mix more than two down.
        if from.channelCount > 2 { c.channelMap = [0] }
        converter = c
        output = to
    }

    func convert(_ b: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer { try run(b) }
    func flush() throws -> AVAudioPCMBuffer { try run(nil) }

    private func run(_ b: AVAudioPCMBuffer?) throws -> AVAudioPCMBuffer {
        let frames = b.map { Double($0.frameLength) * output.sampleRate / $0.format.sampleRate } ?? 0
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(frames) + 4_096) else { throw VoiceError.failed("no buffer") }
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let input = b
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, s in
            guard let input, !given else { s.pointee = input == nil ? .endOfStream : .noDataNow; return nil }
            given = true
            s.pointee = .haveData
            return input
        }
        if status == .error { throw VoiceError.failed("audio conversion failed") }
        return out
    }
}

public enum VoiceError: Error, Equatable {
    case noPermission
    case modelMissing
    case unsupported
    case failed(String)
}
