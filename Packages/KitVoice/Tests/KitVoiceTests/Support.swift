import Foundation
@testable import KitVoice

/// Drives a session with a scripted timeline, ticking every 0.1 s like the audio layer does.
struct Script {
    var s: WakeSession
    var now: TimeInterval = 0
    var effects: [SessionEffect] = []

    init(_ config: WakeConfig = WakeConfig(), handsFree: Bool = true) {
        s = WakeSession(config: config)
        if handsFree { send(.setHandsFree(true)) }
    }

    mutating func send(_ e: SessionEvent) { effects += s.handle(e) }

    mutating func run(to t: TimeInterval) {
        while now + 0.1 <= t + 1e-9 { now += 0.1; send(.tick(now)) }
    }

    /// Volatile text, as the recogniser sends it: a range from the last final to now, no word times.
    mutating func volatile(_ text: String, at t: TimeInterval, from start: TimeInterval = 0) {
        run(to: t)
        send(.heard(.volatile(text, start: start, end: t, receivedAt: t)))
    }

    /// A final result; each word is "text@start-end".
    mutating func final(_ words: String, at t: TimeInterval, confidence: Double = 0.9) {
        run(to: t)
        let tokens = words.split(separator: " ").map { w -> HeardToken in
            let p = w.split(separator: "@")
            let r = p[1].split(separator: "-").map { Double($0)! }
            return HeardToken(String(p[0]), start: r[0], end: r[1], confidence: confidence)
        }
        send(.heard(HeardResult(tokens: tokens, isFinal: true, start: tokens.first?.start ?? t, end: tokens.last?.end ?? t, receivedAt: t)))
    }

    mutating func say(_ text: String, from a: TimeInterval, to b: TimeInterval) {
        run(to: a)
        send(.speechBegan(at: a, text: text))
        run(to: b)
        send(.speechEnded(at: b))
    }

    var submits: [String] {
        effects.compactMap { if case .submit(let t, _, _) = $0 { return t } else { return nil } }
    }
    var triggers: [SubmitTrigger] {
        effects.compactMap { if case .submit(_, _, let t) = $0 { return t } else { return nil } }
    }
    var states: [SessionState] {
        effects.compactMap { if case .indicator(let s) = $0 { return s } else { return nil } }
    }
    func count(_ e: SessionEffect) -> Int { effects.filter { $0 == e }.count }
    var announcements: [String] {
        effects.compactMap { if case .announce(let t) = $0 { return t } else { return nil } }
    }
}
