import AVFoundation
import CoreMedia
import KitVoice
import Speech

public protocol Recognizing: AnyObject, Sendable {
    func open()
    func close()
    /// Fresh analyzer, same input.
    func restart()
    /// Called about ten times a second while voice is active.
    func check()
    /// Jarvis begins or ends to speak: from now on the microphone hears it.
    func expectEcho(_ on: Bool)
}
public extension Recognizing { func expectEcho(_ on: Bool) {} }

public enum RecognizerEvent: Sendable {
    case heard(HeardResult)
    /// Audio goes in and nothing is being processed, or no audio arrives.
    case stalled
    case failed(VoiceError)
    /// Speech, by loudness, up to this capture time.
    case voice(TimeInterval)
    /// The second recogniser heard the name, or changed its mind about it.
    case earHeard(WakeEarHit)
    /// All that the second recogniser wrote. It can only bring up a safety card (`VoiceController.urgent`).
    case earWords(HeardResult)
    /// What was heard over Jarvis' own voice (`StopEar`). It can only end what Jarvis is saying.
    case overheard(HeardResult)
    /// No sound arrived for this stretch. The recogniser goes on over it, but words may be missing.
    case soundLost(from: TimeInterval, to: TimeInterval)
    /// So much was missing that the recogniser had to begin anew: what was being said is gone.
    case cut
    /// Whether this analyzer runs with the second recogniser.
    case secondEar(Bool)
    /// Whether "stop" can be heard over Jarvis' own voice (`StopEar`).
    case spokenStop(Bool)
}

struct Watchdog: Sendable {
    var maxLag: TimeInterval = 15
    var maxAudioGap: TimeInterval = 5
    private(set) var fed: TimeInterval = 0
    private(set) var processed: TimeInterval = 0
    private var lastAudio: TimeInterval

    init(openedAt: TimeInterval) { lastAudio = openedAt }
    mutating func audio(fed: TimeInterval, at now: TimeInterval) { self.fed = fed; lastAudio = now }
    mutating func progress(_ t: TimeInterval) { if t.isFinite { processed = max(processed, t) } }
    /// Audio arrives and is not being worked through.
    var isBehind: Bool { fed - processed > maxLag }
    func stalled(at now: TimeInterval) -> Bool { isBehind || now - lastAudio > maxAudioGap }
}

/// Audio input -> on-device SpeechAnalyzer -> `HeardResult` on the capture clock. Audio and text exist in memory only.
///
/// Two recognisers share one analyzer: `SpeechTranscriber` writes the requests, `DictationTranscriber` (the second ear) only listens for the
/// name. Without the second one's model, or after an analyzer with it failed, the first one works alone, as it always did.
@available(macOS 26, *)
public final class StreamRecognizer: Recognizing, @unchecked Sendable {
    private final class Run {
        let id: Int
        let input: AsyncStream<AnalyzerInput>.Continuation
        var task: Task<Void, Never>?
        var resampler: Resampler?
        /// Capture time of the first sample; the analyzer counts from there.
        var offset: TimeInterval?
        var frames = 0.0
        var watchdog: Watchdog
        var reported = false
        var voice = VoiceActivity(), onset = SpeechOnset(), gain = QuietVoiceGain()
        /// nil = the first recogniser works alone.
        var ear: WakeEar?
        init(id: Int, input: AsyncStream<AnalyzerInput>.Continuation, now: TimeInterval) { self.id = id; self.input = input; watchdog = Watchdog(openedAt: now) }
    }

    /// What `SpeechAnalyzer.bestAvailableAudioFormat` answers on 27.3; checked again at every start.
    static let analyzerFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    private let source: AudioInput
    private let clock: CaptureClock
    private var locale: Locale
    private var hints: [String] = []
    private let onEvent: @Sendable (RecognizerEvent) -> Void
    private let lock = NSRecursiveLock()
    /// Starting and stopping the audio engine can take long; it never happens on the caller's thread or under the lock.
    private let device = DispatchQueue(label: "jarvis.voice.device", qos: .userInitiated)
    private var run: Run?
    private var counter = 0
    private let wantsEar: Bool
    /// After trouble the second ear stays off for a while; the analyzer is renewed often enough to bring it back.
    private var earOffUntil: TimeInterval = 0
    static let earPause: TimeInterval = 600
    /// Missing sound shorter than the first is the jitter of the clock. Up to the second silence takes its place, and the sentence before it is kept.
    static let jitter: TimeInterval = 0.3, longestHole: TimeInterval = 2
    static let fadeIn: TimeInterval = 0.45
    private let stopEar: StopEar

    public init(source: AudioInput, clock: CaptureClock, locale: Locale = Locale(identifier: "en-US"), secondEar: Bool = true, onEvent: @escaping @Sendable (RecognizerEvent) -> Void) {
        self.source = source; self.clock = clock; self.locale = locale; wantsEar = secondEar; self.onEvent = onEvent
        stopEar = StopEar(now: { clock.now }, onBroken: { onEvent(.spokenStop(false)) }) { onEvent(.overheard($0)) }
    }

    public static func modelInstalled(_ locale: Locale) async -> Bool {
        let id = locale.identifier(.bcp47)
        return await SpeechTranscriber.installedLocales.contains { $0.identifier(.bcp47) == id }
    }

    /// Only from the user's click: downloads Apple's speech model, and the one that hears "stop" over Jarvis' own voice.
    public static func downloadModel(_ locale: Locale) async throws {
        try await AssetInventory.assetInstallationRequest(supporting: [transcriber(locale)])?.downloadAndInstall()
        let ears = await DictationTranscriber.supportedLocales.map { $0.identifier(.bcp47) }
        guard let id = StopEar.language(for: locale, installed: ears), await StopEar.language(for: locale) == nil else { return }
        let ear = DictationTranscriber(locale: Locale(identifier: id), contentHints: [], transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        try await AssetInventory.assetInstallationRequest(supporting: [ear])?.downloadAndInstall()
    }

    private static func transcriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                          attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    private static func ear(_ locale: Locale) async -> DictationTranscriber? {
        let id = locale.identifier(.bcp47)
        guard await DictationTranscriber.installedLocales.contains(where: { $0.identifier(.bcp47) == id }) else { return nil }
        return DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [], reportingOptions: [.volatileResults],
                                    attributeOptions: [.audioTimeRange, .transcriptionConfidence])
    }

    public func open() {
        lock.lock(); defer { lock.unlock() }
        guard run == nil else { return }
        begin()
        device.async { [self] in
            guard lock.withLock({ run != nil }) else { return }
            do {
                try source.start(handler: { [weak self] in self?.take($0, at: $1) },
                                 failed: { [weak self] in self?.fail(nil, .failed($0)) })
            } catch { fail(nil, error as? VoiceError ?? .failed("the microphone did not start")) }
        }
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard run != nil else { return }
        end()
        stopEar.end()
        device.async { [self] in if lock.withLock({ run == nil }) { source.stop() } }
    }

    /// Another language, also in the middle of listening.
    public func use(locale new: Locale) {
        lock.lock(); defer { lock.unlock() }
        locale = new
        if run != nil { restart() }
    }

    public func expect(_ words: [String]) { lock.withLock { hints = words } }

    public func restart() {
        close()
        open()
    }

    public func expectEcho(_ on: Bool) {
        source.expectEcho(on)
        // With the microphone closed (hands-free off) nobody listens.
        if on, lock.withLock({ run != nil }) { stopEar.begin(locale: lock.withLock { locale }) } else { stopEar.end() }
    }

    public func check() {
        lock.lock()
        let stalled = run.map { !$0.reported && $0.watchdog.stalled(at: clock.now) } ?? false
        if stalled { run?.reported = true }
        if stalled, let r = run, r.ear != nil, r.watchdog.isBehind { earOffUntil = clock.now + Self.earPause }
        lock.unlock()
        if stalled { onEvent(.stalled) }
    }

    // MARK: one analyzer

    private func begin() {
        counter += 1
        let id = counter
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        let r = Run(id: id, input: input, now: clock.now)
        run = r
        r.task = Task { [weak self, locale] in
            do { try await self?.analyze(stream, id: id, locale: locale) } catch is CancellationError {} catch {
                if self?.goOnWithoutEar(id) == true { return }
                self?.fail(id, error as? VoiceError ?? .failed("speech recognition stopped"))
            }
        }
    }

    private func end() {
        run?.input.finish()
        run?.task?.cancel()
        run = nil
    }

    private func analyze(_ stream: AsyncStream<AnalyzerInput>, id: Int, locale wish: Locale) async throws {
        var locale = wish
        // The language of the Mac may have no model here; American English does the same job.
        if await !Self.modelInstalled(locale) { locale = Locale(identifier: "en-US") }
        guard await Self.modelInstalled(locale) else { throw VoiceError.modelMissing }
        let transcriber = Self.transcriber(locale)
        var modules: [any SpeechModule] = [transcriber, SpeechDetector()]
        guard await Self.takesOurFormat(modules) else { throw VoiceError.unsupported }
        var ear: DictationTranscriber?
        if wantsEar, lock.withLock({ clock.now >= earOffUntil }), let e = await Self.ear(locale), await Self.takesOurFormat([transcriber, e, SpeechDetector()]) {
            ear = e
            modules.insert(e, at: 1)
        }
        lock.withLock { if run?.id == id { run?.ear = ear == nil ? nil : WakeEar() } }
        onEvent(.secondEar(ear != nil))
        onEvent(.spokenStop(await StopEar.language(for: wish) != nil))
        let analyzer = SpeechAnalyzer(modules: modules)
        // Helps both of them to spell the name; they work without it too.
        let context = AnalysisContext()
        context.contextualStrings = [.general: ["Jarvis", "Hey Jarvis"] + lock.withLock { hints }]
        try? await analyzer.setContext(context)
        // Its own end or trouble ends the analyzer as well, and that is noticed below.
        let earTask = ear.map { e in Task { [weak self] in for try await r in e.results { self?.deliver(ear: r, id: id) } } }
        defer { earTask?.cancel() }
        await analyzer.setVolatileRangeChangedHandler { [weak self] range, _, _ in self?.progress(id, range.end.seconds) }
        try await withTaskCancellationHandler {
            try await analyzer.start(inputSequence: stream)
            for try await r in transcriber.results { deliver(r, id: id) }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
        try Task.checkCancellation()
        throw VoiceError.failed("speech recognition ended")
    }

    private static func takesOurFormat(_ modules: [any SpeechModule]) async -> Bool {
        let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: modules)
        return f?.sampleRate == analyzerFormat.sampleRate && f?.commonFormat == analyzerFormat.commonFormat
    }

    /// An analyzer with the second ear failed: a new one without it, on the same input. False = it was not there, or this is an old analyzer.
    func goOnWithoutEar(_ id: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let r = run, r.id == id, r.ear != nil, !r.reported else { return false }
        earOffUntil = clock.now + Self.earPause
        end(); begin()
        return true
    }

    private func progress(_ id: Int, _ t: TimeInterval) {
        lock.withLock { if run?.id == id { run?.watchdog.progress(t) } }
    }

    private func deliver(_ r: SpeechTranscriber.Result, id: Int) {
        guard let offset = lock.withLock({ run?.id == id ? run?.offset : nil }) else { return }
        onEvent(.heard(heard(r.text, r.range, isFinal: r.isFinal, offset)))
    }

    private func deliver(ear r: DictationTranscriber.Result, id: Int) {
        lock.lock()
        var hit: WakeEarHit?, words: HeardResult?
        if let run, run.id == id, let offset = run.offset { words = heard(r.text, r.range, isFinal: r.isFinal, offset) }
        if !r.isFinal, let words, let run, let offset = run.offset { hit = run.ear?.heard(words, onsetAt: SpeechOnset.best(fine: run.onset.onsetAt, loud: run.voice.onsetAt, at: offset + r.range.end.seconds)) }
        lock.unlock()
        if let words { onEvent(.earWords(words)) }
        if let hit { onEvent(.earHeard(hit)) }
    }

    private func heard(_ text: AttributedString, _ whole: CMTimeRange, isFinal: Bool, _ offset: TimeInterval) -> HeardResult {
        let tokens = text.runs.flatMap { part -> [HeardToken] in
            let range = part.audioTimeRange ?? whole
            return String(text[part.range].characters).split(whereSeparator: \.isWhitespace).map {
                HeardToken(String($0), start: offset + range.start.seconds, end: offset + range.end.seconds, confidence: part.transcriptionConfidence)
            }
        }
        return HeardResult(tokens: tokens, isFinal: isFinal, start: offset + whole.start.seconds, end: offset + whole.end.seconds, receivedAt: clock.now)
    }

    private func take(_ b: AVAudioPCMBuffer, at start: TimeInterval) {
        var problem: VoiceError?, voice: TimeInterval?, missing: RecognizerEvent?
        lock.lock()
        // Lost audio would shift every later word time, and with it the echo guard: fill it, or start again at the right time.
        if let r = run, let offset = r.offset {
            let from = offset + r.watchdog.fed, hole = start - from
            if hole > Self.jitter, hole <= Self.longestHole, let quiet = Self.silence(hole) {
                r.frames += hole * b.format.sampleRate
                r.input.yield(AnalyzerInput(buffer: quiet))
                missing = .soundLost(from: from, to: start)
            } else if hole > Self.jitter { end(); begin(); missing = .cut }
        }
        if let r = run {
            if r.offset == nil { r.offset = start }
            do {
                if r.resampler == nil { r.resampler = try Resampler(from: b.format, to: Self.analyzerFormat) }
                let out = try r.resampler!.convert(b)
                r.frames += Double(b.frameLength)
                r.watchdog.audio(fed: r.frames / b.format.sampleRate, at: clock.now)
                if out.frameLength > 0, let samples = out.int16ChannelData {
                    // The microphone fades in: quiet that is not the quiet of the room would make the room count as speech for seconds.
                    if start - r.offset! >= Self.fadeIn {
                        let s = UnsafeBufferPointer(start: samples[0], count: Int(out.frameLength)), end = start + Double(b.frameLength) / b.format.sampleRate
                        if r.voice.feed(s, rate: Self.analyzerFormat.sampleRate, endingAt: end) { voice = r.voice.lastSpeechAt }
                        r.onset.feed(s, rate: Self.analyzerFormat.sampleRate, endingAt: end)
                    }
                    stopEar.take(out, at: start)
                    r.input.yield(AnalyzerInput(buffer: r.gain.louder(out)))
                }
            } catch { problem = error as? VoiceError ?? .failed("audio conversion failed") }
        }
        lock.unlock()
        if let missing { onEvent(missing) }
        if let voice { onEvent(.voice(voice)) }
        if let problem { fail(nil, problem) }
    }

    private static func silence(_ seconds: TimeInterval) -> AVAudioPCMBuffer? {
        let n = AVAudioFrameCount(seconds * analyzerFormat.sampleRate)
        guard let b = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: n), let s = b.int16ChannelData else { return nil }
        b.frameLength = n
        s[0].update(repeating: 0, count: Int(n))
        return b
    }

    /// Reports a problem once per run. `id` nil = whatever run is current.
    private func fail(_ id: Int?, _ e: VoiceError) {
        lock.lock()
        let current = run.map { (id == nil || $0.id == id) && !$0.reported } ?? false
        if current { run?.reported = true }
        lock.unlock()
        if current { onEvent(.failed(e)) }
    }
}
