import Foundation
import os

/// How long each stage of a turn took. Stage names and times only: there is no field that could hold a word of the user or of an answer.
public enum TurnStage: String, CaseIterable, Sendable {
    /// The sentence reached the turn controller.
    case submit
    /// The gates and rule routers are done and the model is asked.
    case modelAsked
    /// The first visible text of the model.
    case firstText
    /// The first sentence of the answer passed the checks of the answer; the output gate comes right after (not streamed: the whole reply).
    case answerReady
    /// The first sound of anything, for example "Let me look at that."
    case firstSound
    /// The first sound of the answer itself.
    case answerSound
    /// The turn is over; speech may still go on.
    case done
}

/// What became of a sentence that was heard while a question waited for a spoken yes. Fixed words, so that a refused yes can be told from a lost one.
public enum TurnAnswer: String, Sendable {
    /// The yes, no or cancel counted.
    case counted
    /// Heard with too little certainty.
    case unclear
    case noMatch
    /// The question went back to the screen.
    case onScreen
    /// Early, or an echo: nothing was said.
    case ignored
    /// Taken for a new request.
    case other
}

public struct TraceEntry: Equatable, Sendable {
    public enum Kind: String, Sendable { case typed, spoken }
    public let kind: Kind
    /// Seconds since the turn began. A stage that never came is missing.
    public let at: [TurnStage: TimeInterval]
    public let streamed: Bool
    /// The least certain word of a spoken sentence, 0 to 1.
    public let heard: Double?, answer: TurnAnswer?
    public init(kind: Kind, at: [TurnStage: TimeInterval], streamed: Bool, heard: Double? = nil, answer: TurnAnswer? = nil) { self.kind = kind; self.at = at; self.streamed = streamed; self.heard = heard; self.answer = answer }
    /// "spoken streamed submit=0.000 modelAsked=0.012"
    public var line: String {
        kind.rawValue + (streamed ? " streamed" : "") + TurnStage.allCases.compactMap { s in at[s].map { " \(s.rawValue)=" + String(format: "%.3f", $0) } }.joined()
            + (heard.map { " heard=" + String(format: "%.2f", $0) } ?? "") + (answer.map { " answer=" + $0.rawValue } ?? "")
    }
}

/// One turn. Found by a task-local, so turns never mark each other's stages. Only the first time of a stage counts.
public final class TurnTrace: @unchecked Sendable {
    @TaskLocal public static var current: TurnTrace?
    private let lock = NSLock()
    private let kind: TraceEntry.Kind, clock: @Sendable () -> TimeInterval, began: TimeInterval
    private var at: [TurnStage: TimeInterval] = [:], streamed = false, heard: Double?, answer: TurnAnswer?

    public init(_ kind: TraceEntry.Kind, clock: @escaping @Sendable () -> TimeInterval = { TurnTrace.seconds }) {
        self.kind = kind; self.clock = clock; began = clock(); at[.submit] = 0
    }
    /// Never goes backwards.
    public static var seconds: TimeInterval { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    public func mark(_ s: TurnStage) { let t = clock() - began; lock.withLock { if at[s] == nil { at[s] = t } } }
    public func has(_ s: TurnStage) -> Bool { lock.withLock { at[s] != nil } }
    public func note(heard h: Double?, answer a: TurnAnswer?) { lock.withLock { heard = h; answer = a } }
    public func markStreamed() { lock.withLock { streamed = true } }
    public var entry: TraceEntry { lock.withLock { TraceEntry(kind: kind, at: at, streamed: streamed, heard: heard, answer: answer) } }

    public static func mark(_ s: TurnStage) { current?.mark(s) }
    private static let logger = Logger(subsystem: "jarvis.turn", category: "timing")
    /// One line of stage names and seconds in the log of this Mac (`log show --predicate 'subsystem == "jarvis.turn"'`).
    public static func log(_ e: TraceEntry) { logger.notice("\(e.line, privacy: .public)") }
}

/// The last turns of this process. Memory only.
public final class TraceLog: @unchecked Sendable {
    public static let size = 200
    private let lock = NSLock()
    private var turns: [TurnTrace] = [], spoken = 0
    public init() {}
    public func begin(_ kind: TraceEntry.Kind, clock: @escaping @Sendable () -> TimeInterval = { TurnTrace.seconds }) -> TurnTrace {
        let t = TurnTrace(kind, clock: clock); add(t); return t
    }
    public func add(_ t: TurnTrace) { lock.withLock { if t.entry.kind == .spoken { spoken += 1 }; turns.append(t); if turns.count > Self.size { turns.removeFirst() } } }
    public var entries: [TraceEntry] { lock.withLock { turns }.map(\.entry) }

    /// Nearest rank; nil when no turn has the stage.
    public static func percentile(_ p: Double, of values: [TimeInterval]) -> TimeInterval? {
        guard !values.isEmpty else { return nil }
        let v = values.sorted()
        return v[min(v.count - 1, max(0, Int((p * Double(v.count)).rounded(.up)) - 1))]
    }
    /// For the control command `voice.trace`.
    public var report: [String: String] {
        let all = entries
        // `spoken`: all spoken turns since the start, also those that are no longer kept.
        var out = ["spoken": String(lock.withLock { spoken }), "count": String(all.count), "turns": all.suffix(50).map(\.line).joined(separator: "|")]
        for (name, some) in [("", all), ("typed.", all.filter { $0.kind == .typed }), ("spoken.", all.filter { $0.kind == .spoken })] {
            for s in TurnStage.allCases where s != .submit {
                let v = some.compactMap { $0.at[s] }
                if let a = Self.percentile(0.5, of: v), let b = Self.percentile(0.95, of: v) { out[name + s.rawValue] = String(format: "n=%d p50=%.3f p95=%.3f", v.count, a, b) }
            }
            if !name.isEmpty, let (s, t) = Self.slowest(some) { out[name + "slowest"] = s.rawValue + String(format: " p50=%.3f", t) }
        }
        // Over without an answer of its own. A yes or no to a question is answered by the app itself.
        out["unanswered"] = String(all.filter { $0.at[.done] != nil && $0.at[.answerReady] == nil && $0.answer == nil }.count)
        out["unfinished"] = String(all.filter { $0.at[.done] == nil }.count)
        return out
    }
    /// The stage that turns wait for longest: the middle value of the time since the stage before it. Finished turns only.
    static func slowest(_ turns: [TraceEntry]) -> (TurnStage, TimeInterval)? {
        var gaps: [TurnStage: [TimeInterval]] = [:]
        for t in turns where t.at[.done] != nil {
            // In the order of their times: the sound may come after the turn is over.
            let steps = TurnStage.allCases.enumerated().compactMap { i, s in t.at[s].map { (order: i, stage: s, at: $0) } }.sorted { ($0.at, $0.order) < ($1.at, $1.order) }
            for (before, s) in zip(steps, steps.dropFirst()) { gaps[s.stage, default: []].append(s.at - before.at) }
        }
        return TurnStage.allCases.compactMap { s in percentile(0.5, of: gaps[s] ?? []).map { (s, $0) } }.max { $0.1 < $1.1 }
    }
}
