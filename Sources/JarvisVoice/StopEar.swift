import AVFoundation
import CoreMedia
import KitVoice
import Speech

struct EchoGate {
    static let rate = 16_000, window = 320            // 20 ms
    /// So much around a loud window passes too, or the word would lose its edges. It is also the delay.
    static let margin = 10
    /// Louder than this times the usual level of the voice.
    static let factor = 2.0, least = 0.004
    /// Learned from the last four seconds of talking, across lines.
    static let memory = 200, enough = 15
    private var levels: [Double] = []
    private var pending: [Int16] = []
    private var held: [[Int16]] = [], open = 0
    private(set) var passed = 0

    /// A new stretch of talking: what is left of the last one is not part of it. The level stays known.
    mutating func begin() { pending = []; held = []; open = 0; passed = 0 }

    /// The same audio, 0.2 s later, silent wherever only Jarvis is heard.
    mutating func pass(_ samples: UnsafeBufferPointer<Int16>) -> [Int16] {
        pending += samples
        var out: [Int16] = [], at = 0
        while pending.count - at >= Self.window {
            let w = Array(pending[at..<(at + Self.window)]); at += Self.window
            let level = (w.reduce(0.0) { let x = Double($1) / 32768; return $0 + x * x } / Double(Self.window)).squareRoot()
            if levels.count >= Self.enough, level > max(Self.least, usual * Self.factor) { open = 2 * Self.margin + 1 }
            levels.append(level); if levels.count > Self.memory { levels.removeFirst() }
            held.append(w)
            if held.count > Self.margin {
                let old = held.removeFirst()
                if open > 0 { out += old; passed += 1 } else { out += [Int16](repeating: 0, count: Self.window) }
            }
            if open > 0 { open -= 1 }
        }
        pending.removeFirst(at)
        return out
    }
    /// A word of the user is a small part of four seconds and hardly moves this.
    private var usual: Double { let s = levels.sorted(); return s[min(s.count - 1, s.count * 8 / 10)] }
}

/// Listens for "stop" while Jarvis speaks, on audio without its voice, with a recogniser of its own. What it writes goes to `SessionEvent.overheard`,
/// which can end the talking and nothing else. The recognisers that take requests and hear an emergency get the same audio as before.
@available(macOS 26, *)
final class StopEar: @unchecked Sendable {
    /// Most answers are over sooner than anybody could object.
    static let patience: TimeInterval = 0.6
    private let lock = NSLock()
    private let onText: @Sendable (HeardResult) -> Void
    private let now: @Sendable () -> TimeInterval
    private var gate = EchoGate()
    private var input: AsyncStream<AnalyzerInput>.Continuation?, task: Task<Void, Never>?, id = 0, offset: TimeInterval?

    /// It should listen and cannot.
    private let onBroken: @Sendable () -> Void

    init(now: @escaping @Sendable () -> TimeInterval, onBroken: @escaping @Sendable () -> Void = {}, onText: @escaping @Sendable (HeardResult) -> Void) { self.now = now; self.onBroken = onBroken; self.onText = onText }

    static func language(for wish: Locale, installed: [String]) -> String? { [wish.identifier(.bcp47), "en-US"].first(where: installed.contains) }
    static func language(for wish: Locale) async -> String? { language(for: wish, installed: await DictationTranscriber.installedLocales.map { $0.identifier(.bcp47) }) }

    func begin(locale: Locale) {
        lock.lock(); defer { lock.unlock() }
        guard input == nil else { return }
        id += 1; offset = nil; gate.begin()
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream(), mine = id
        self.input = input
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.patience))
            guard !Task.isCancelled else { return }
            // Without it there is no spoken stop over a loudspeaker, and everything else goes on.
            do { try await self?.listen(stream, mine, locale) } catch { if !Task.isCancelled, !(error is CancellationError) { self?.onBroken() } }
        }
    }
    func end() {
        let (i, t) = lock.withLock { defer { input = nil; task = nil; id += 1 }; return (input, task) }
        i?.finish(); t?.cancel()
    }
    /// 16 kHz, one channel. `start`: capture time of the first sample.
    func take(_ b: AVAudioPCMBuffer, at start: TimeInterval) {
        guard let s = b.int16ChannelData else { return }
        let (out, to) = lock.withLock { () -> ([Int16], AsyncStream<AnalyzerInput>.Continuation?) in
            guard let input else { return ([], nil) }
            if offset == nil { offset = start }
            return (gate.pass(UnsafeBufferPointer(start: s[0], count: Int(b.frameLength))), input)
        }
        guard let to, !out.isEmpty, let c = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: AVAudioFrameCount(out.count)) else { return }
        c.frameLength = AVAudioFrameCount(out.count)
        out.withUnsafeBufferPointer { c.int16ChannelData![0].update(from: $0.baseAddress!, count: out.count) }
        to.yield(AnalyzerInput(buffer: c))
    }

    private func listen(_ stream: AsyncStream<AnalyzerInput>, _ mine: Int, _ wish: Locale) async throws {
        guard let id = await Self.language(for: wish) else { throw VoiceError.modelMissing }
        let ear = DictationTranscriber(locale: Locale(identifier: id), contentHints: [], transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        let f = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [ear])
        guard f?.sampleRate == Double(EchoGate.rate), f?.commonFormat == .pcmFormatInt16 else { throw VoiceError.unsupported }
        let analyzer = SpeechAnalyzer(modules: [ear])
        let context = AnalysisContext()
        context.contextualStrings = [.general: ["stop", "stop talking", "Jarvis stop", "be quiet", "enough"]]
        try? await analyzer.setContext(context)
        try await withTaskCancellationHandler {
            try await analyzer.start(inputSequence: stream)
            for try await r in ear.results {
                guard let from = lock.withLock({ self.id == mine ? offset : nil }) else { return }
                let a = from + r.range.start.seconds, b = from + r.range.end.seconds
                onText(HeardResult(tokens: String(r.text.characters).split(whereSeparator: \.isWhitespace).map { HeardToken(String($0), start: a, end: b) }, isFinal: false, start: a, end: b, receivedAt: now()))
            }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
    }
}
