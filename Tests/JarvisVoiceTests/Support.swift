import AVFoundation
import Foundation
import TestTemp
import KitVoice
@testable import JarvisVoice

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
    func update(_ f: (inout T) -> Void) { lock.withLock { f(&v) } }
}

final class FakeRecognizer: Recognizing, @unchecked Sendable {
    let calls = Box<[String]>([])
    func open() { calls.update { $0.append("open") } }
    func close() { calls.update { $0.append("close") } }
    func restart() { calls.update { $0.append("restart") } }
    func check() {}
}

/// Speaks only when the test says so.
final class FakeEngine: VoiceEngine, @unchecked Sendable {
    let spoken = Box<[String]>([])
    let stops = Box(0)
    private let current = Box<(began: @Sendable () -> Void, ended: @Sendable () -> Void)?>(nil)
    func speak(_ text: String, began: @escaping @Sendable () -> Void, ended: @escaping @Sendable () -> Void) {
        spoken.update { $0.append(text) }
        current.value = (began, ended)
    }
    func begin() { current.value?.began() }
    func end() { let c = current.value; current.value = nil; c?.ended() }
    func stop() { stops.update { $0 += 1 }; end() }
}

struct Rig {
    let clock = Box(0.0)
    let engine = FakeEngine()
    let recognizer = FakeRecognizer()
    let submitted = Box<[String]>([])
    let turns = Box<[SpokenTurn]>([])
    let states = Box<[SessionState]>([])
    let lines = Box<[FixedLine]>([])
    let unavailable = Box<[VoiceError]>([])
    /// Answers that are no fixed line, and the ends of timed pauses.
    let said = Box<[String]>([]), ends = Box<[Date?]>([])
    /// Seconds the Mac slept: the wall clock went on, the capture clock did not.
    let slept = Box(0.0)
    /// Requests that were thrown away because a part of them is missing or the key was held too long, with their words.
    let lost = Box<[(why: LostRequest, words: String)]>([])
    var tooLong: Int { lost.value.filter { $0.why == .heldTooLong }.count }
    let notes = Box<[VoiceNote]>([])
    let speech: SpeechOut
    let voice: VoiceController

    init(wall: Date = Date(timeIntervalSince1970: 1_798_000_000), zone: TimeZone = .current, hush: @escaping @Sendable (TimeInterval) -> Void = { _ in }) {
        speech = SpeechOut(engine: engine)
        voice = VoiceController(speech: speech, host: VoiceHost(isUrgent: { $0.contains("chest") },
            submit: { [submitted, turns] t in submitted.update { $0.append("\(t.trigger.rawValue): \(t.text)") }; turns.update { $0.append(t) } }, cue: { _ in },
            announce: { [lines] l in lines.update { $0.append(l) } }, state: { [states] s in states.update { $0.append(s) } },
            unavailable: { [unavailable] e in unavailable.update { $0.append(e) } },
            say: { [said] l in said.update { $0.append(l) } }, pausedUntil: { [ends] d in ends.update { $0.append(d) } }, hush: hush, lost: { [lost] why, words in lost.update { $0.append((why, words)) } }, note: { [notes] n in notes.update { $0.append(n) } }), retryDelay: 0.01, automaticTicks: false,
            wall: { [clock, slept] in (wall.addingTimeInterval(clock.value + slept.value), zone) }, now: { [clock] in clock.value })
        voice.attach(recognizer)
    }

    var state: SessionState { voice.snapshot.state }

    /// Moves the clock on in tenths, ticking.
    func wait(_ s: Double) {
        for _ in 0..<Int((s * 10).rounded()) { clock.update { $0 += 0.1 }; voice.tick(); voice.settle() }
    }

    /// A final result for words said from `at` on, arriving now.
    func hear(_ text: String, at: Double, confidence: Double? = 0.9) {
        var t = at
        let tokens = text.split(separator: " ").map { w -> HeardToken in defer { t += 0.4 }; return HeardToken(String(w), start: t, end: t + 0.35, confidence: confidence) }
        clock.value = max(clock.value, t + 0.3)
        voice.recognizer(.heard(HeardResult(tokens: tokens, isFinal: true, start: at, end: t, receivedAt: clock.value)))
        voice.settle()
    }
}

func temporaryFolder() throws -> URL {
    let u = URL(fileURLWithPath: TestTemp.root).appendingPathComponent("jv-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// Speech made by macOS into a file. Nothing is played.
enum Say {
    static func clip(_ voice: String, _ text: String, rate: Int? = nil, in d: URL) throws -> URL {
        let u = d.appendingPathComponent("\(UUID().uuidString).aiff"), p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", voice] + (rate.map { ["-r", String($0)] } ?? []) + ["-o", u.path, text]
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw VoiceError.failed("say: \(voice)") }
        return u
    }
}
