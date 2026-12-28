import Foundation
import AVFoundation
import Speech
import JarvisCore

public enum SpeechError: Error { case notAuthorized(String), unavailable, noOnDevice, failed(String) }

public enum AudioSource { case file(URL) }

public protocol Transcriber: Sendable {
    func transcribe(_ source: AudioSource) async throws -> String
}

public struct SpeechStatus: Sendable {
    public var speech: String
    public var microphone: String
    public var onDevice: Bool
    public var available: Bool
}

/// Apple Speech, on device only. Server recognition is refused so audio never leaves the Mac.
public final class AppleTranscriber: Transcriber, @unchecked Sendable {
    let recognizer: SFSpeechRecognizer?
    public init(locale: Locale = Locale(identifier: "en-US")) { recognizer = SFSpeechRecognizer(locale: locale) }

    static func name(_ s: SFSpeechRecognizerAuthorizationStatus) -> String {
        switch s { case .authorized: return "authorized"; case .denied: return "denied"; case .restricted: return "restricted"; default: return "notDetermined" }
    }

    public static func status() -> SpeechStatus {
        let r = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        let mic: String
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: mic = "authorized"; case .denied: mic = "denied"; case .restricted: mic = "restricted"; default: mic = "notDetermined"
        }
        return SpeechStatus(speech: name(SFSpeechRecognizer.authorizationStatus()), microphone: mic,
                            onDevice: r?.supportsOnDeviceRecognition ?? false, available: r?.isAvailable ?? false)
    }

    /// Shows the system permission dialogs (once). Only call from the user-facing app, never from a test.
    public static func requestAuthorization() async -> String {
        let s = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        return name(s)
    }

    public func transcribe(_ source: AudioSource) async throws -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw SpeechError.notAuthorized(Self.name(SFSpeechRecognizer.authorizationStatus())) }
        guard let r = recognizer, r.isAvailable else { throw SpeechError.unavailable }
        guard r.supportsOnDeviceRecognition else { throw SpeechError.noOnDevice }
        guard case .file(let url) = source else { throw SpeechError.unavailable }
        let req = SFSpeechURLRecognitionRequest(url: url)
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = false
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<String, Error>) in
            var done = false
            r.recognitionTask(with: req) { result, error in
                if done { return }
                if let result, result.isFinal { done = true; c.resume(returning: result.bestTranscription.formattedString) }
                else if let error { done = true; c.resume(throwing: SpeechError.failed(error.localizedDescription)) }
            }
        }
    }
}

/// What one recording heard. Each has its own, so a late callback or time limit of an old one cannot touch the next.
public final class HeldRecording: @unchecked Sendable {
    private let lock = NSLock()
    private var latest = "", least: Double?, over = false, waiting: CheckedContinuation<String, Never>?
    private var cancel: (() -> Void)?
    init() {}
    /// The least certain part of the final result, 0 to 1. nil while there is no final result, or when it gave none.
    public var confidence: Double? { lock.withLock { least } }
    var words: String { lock.withLock { latest } }
    func onCancel(_ f: @escaping () -> Void) { lock.withLock { cancel = f } }
    /// false = this recording is over, and the words count no more.
    @discardableResult func heard(_ text: String, confidence: Double?) -> Bool { lock.withLock { guard !over else { return false }; latest = text; if let confidence { least = confidence }; return true } }
    func settle() {
        let (c, text) = lock.withLock { () -> (CheckedContinuation<String, Never>?, String) in over = true; defer { waiting = nil }; return (waiting, latest) }
        c?.resume(returning: text)
    }
    /// Nobody will ask for its text.
    func discard() { settle(); let f = lock.withLock { () -> (() -> Void)? in defer { cancel = nil }; return cancel }; f?() }
    /// The final text; waits at most `limit` for the recogniser. Called once.
    public func text(within limit: TimeInterval = 2) async -> String {
        let text: String = await withCheckedContinuation { c in
            let done = lock.withLock { () -> String? in if over { return latest }; waiting = c; return nil }
            if let done { c.resume(returning: done); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { [weak self] in self?.settle() }
        }
        let f = lock.withLock { () -> (() -> Void)? in defer { cancel = nil }; return cancel }
        f?()
        return text
    }
}

protocol HeldCapture: AnyObject {
    /// `changed`: the audio device changed, and this run hears nothing any more. Called on any thread.
    func start(into recording: HeldRecording, locale: String, hints: [String], partial: (@Sendable (String) -> Void)?, changed: @escaping @Sendable () -> Void) throws
    /// Whether audio still comes in. False after the engine stopped by itself.
    var isRunning: Bool { get }
    /// Closes the microphone at once; no more audio.
    func stop()
}

/// Why a recording was thrown away. Nothing of it is sent.
public enum HeldDrop: Equatable, Sendable { case tooLong, microphoneChanged }

/// Hold-to-talk capture from the microphone. Audio stays in memory buffers and is never written to disk. Main thread only.
public final class PushToTalk: @unchecked Sendable {
    /// As long as the hands-free session takes a request with the key held.
    static let longest: TimeInterval = 90
    /// A change of device this soon, with nothing heard, is the device settling: a Bluetooth headset switches its mode when its microphone opens.
    static let restartWithin: TimeInterval = 3, mostRestarts = 8
    /// Between two tries. The first one comes at once.
    static let pause: TimeInterval = 0.25
    private let make: () -> HeldCapture
    private let now: () -> TimeInterval
    private let later: (TimeInterval, @escaping @Sendable () -> Void) -> Void
    private var capture: HeldCapture?
    private var recording: HeldRecording?
    public var listening: Bool { recording != nil }
    public var onPartial: (@Sendable (String) -> Void)?
    /// The recording ended without the key being released. With the words heard so far, which are no request: only an emergency in them counts. Main thread.
    public var onDropped: ((HeldDrop, String) -> Void)?

    public convenience init() {
        self.init(capture: { AppleCapture() }, now: { ProcessInfo.processInfo.systemUptime },
                  later: { seconds, work in DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work) })
    }
    init(capture: @escaping () -> HeldCapture, now: @escaping () -> TimeInterval, later: @escaping (TimeInterval, @escaping @Sendable () -> Void) -> Void) {
        make = capture; self.now = now; self.later = later
    }

    private var asked = (locale: "en-US", hints: [String]())
    /// Counts presses and ends, so that a late limit or notice of an old one does nothing.
    private var press = 0
    private var startedAt: TimeInterval = 0, restarts = 0

    public func start(locale: String = "en-US", hints: [String] = []) throws {
        stop()?.discard()     // never two at once, and never old words under a new start time
        asked = (locale, hints); restarts = 0
        try run()
        startedAt = now()
        // A release can be lost (sleep, a locked screen). The microphone does not stay open for that.
        let mine = press
        later(Self.longest) { [weak self] in if let self, self.press == mine { self.drop(.tooLong) } }
    }

    private func run() throws {
        let rec = HeldRecording(), one = make()
        try one.start(into: rec, locale: asked.locale, hints: asked.hints, partial: onPartial) { [weak self, weak one] in
            self?.later(0) { if let self, let one, self.capture === one { self.deviceChanged() } }
        }
        capture = one; recording = rec
    }

    /// With nothing heard yet it starts again; otherwise words would be missing from the middle of a request.
    private func deviceChanged() {
        // The notice alone means nothing: an engine that a change really touched has stopped.
        guard capture?.isRunning == false else { return }
        guard recording?.words.isEmpty == true else { return drop(.microphoneChanged) }
        capture?.stop(); recording?.discard()
        capture = nil       // `recording` stays: the key is still held
        again(after: restarts == 0 ? 0 : Self.pause)
    }

    private func again(after wait: TimeInterval) {
        guard restarts < Self.mostRestarts, now() - startedAt <= Self.restartWithin else { return drop(.microphoneChanged) }
        restarts += 1
        let mine = press
        // In the middle of the switch there may be no microphone at all.
        let go: @Sendable () -> Void = { [weak self] in if let self, self.press == mine { do { try self.run() } catch { self.again(after: Self.pause) } } }
        if wait == 0 { go() } else { later(wait, go) }
    }

    private func drop(_ why: HeldDrop) {
        let words = recording?.words ?? ""
        stop()?.discard()
        onDropped?(why, words)
    }

    /// The release of the key never came. Nothing of this recording counts; returns what was heard, to be shown.
    public func loseRelease() -> String {
        let words = recording?.words ?? ""
        stop()?.discard()
        return words
    }

    /// Closes the microphone at once. Ask the returned recording for its text. nil: nothing was being recorded.
    public func stop() -> HeldRecording? {
        press += 1
        guard let rec = recording else { return nil }
        capture?.stop()
        capture = nil; recording = nil
        return rec
    }
}

/// The real microphone and Apple's recogniser. A new audio engine for every run: one that lived through a change of device keeps the old format.
final class AppleCapture: HeldCapture {
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var observer: NSObjectProtocol?

    var isRunning: Bool { engine?.isRunning == true }

    func start(into rec: HeldRecording, locale: String, hints: [String], partial: (@Sendable (String) -> Void)?, changed: @escaping @Sendable () -> Void) throws {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw SpeechError.notAuthorized("speech") }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw SpeechError.notAuthorized("microphone") }
        let usable = [locale, "en-US"].lazy.compactMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) }.first { $0.isAvailable && $0.supportsOnDeviceRecognition }
        guard let r = usable else { throw SpeechError.noOnDevice }
        let engine = AVAudioEngine()
        let input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechError.failed("no microphone") }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.contextualStrings = hints
        req.requiresOnDeviceRecognition = true; req.shouldReportPartialResults = true
        // The headset may switch between the line that read the format and this one. The old call then ends the whole app; the new one only fails.
        if #available(macOS 27, *) { try input.__installTap(onBus: 0, bufferSize: 1024, format: format, error: (), block: { buf, _ in req.append(buf) }) } else {
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buf, _ in req.append(buf) }
        }
        self.engine = engine; request = req
        // Device plugged, unplugged or switched. Before the start, which can cause the change itself.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in changed() }
        engine.prepare()
        // A tap that stays would end the app at the next press.
        do { try engine.start() } catch { stop(); throw error }
        let task = r.recognitionTask(with: req) { result, error in
            if let result {
                let text = result.bestTranscription.formattedString
                let least = result.isFinal ? result.bestTranscription.segments.map(\.confidence).min().flatMap { $0 > 0 ? Double($0) : nil } : nil
                if rec.heard(text, confidence: least) { partial?(text) }
            }
            if result?.isFinal == true || error != nil { rec.settle() }
        }
        rec.onCancel { task.cancel() }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop(); engine?.inputNode.removeTap(onBus: 0); request?.endAudio()
        // AVAudioEngine.h: it must not go away inside its own notice, or it can hang. A notice that is still being delivered may hold it last.
        if let old = engine { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { withExtendedLifetime(old) {} } }
        engine = nil; request = nil
    }
}
