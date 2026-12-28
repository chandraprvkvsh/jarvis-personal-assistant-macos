import Foundation

/// The name, as the second recogniser heard it. Sent when it is first heard and again whenever something about it changes; `at` stays.
public struct WakeEarHit: Equatable, Sendable {
    /// When the name was noticed.
    public var at: TimeInterval
    /// Start of the speech it belongs to.
    public var onsetAt: TimeInterval
    /// How far into the audio the recogniser was: the name ended just before.
    public var audioEnd: TimeInterval
    public var hasPrefix: Bool
    /// The words after the name so far. nil = no longer known (the recogniser started a new text).
    public var command: [String]?
    /// False once the recogniser has changed its mind: another word, or words in front of the name.
    public var standing: Bool

    public init(at: TimeInterval, onsetAt: TimeInterval, audioEnd: TimeInterval, hasPrefix: Bool, command: [String]? = [], standing: Bool = true) {
        self.at = at; self.onsetAt = onsetAt; self.audioEnd = audioEnd; self.hasPrefix = hasPrefix; self.command = command; self.standing = standing
    }
}

public struct WakeEar: Sendable {
    /// What this recogniser writes for "hey" in noise.
    static let heyMisheard = "they"
    /// A word is written about this long after it was said.
    static let lag: TimeInterval = 0.3
    static let slack: TimeInterval = 0.15
    static let fresh: TimeInterval = 0.6
    /// A name that appears later than this after speech began belongs to the middle of a sentence.
    static let latest: TimeInterval = 2.5
    static let follow: TimeInterval = 20

    private let matcher: WakeMatcher
    private var words: [String] = []
    private var bare: [String] = []
    private var seen: [TimeInterval] = []
    private var start: TimeInterval?
    private var fired: [TimeInterval] = []
    private var hit: WakeEarHit?

    public init(config: WakeConfig = WakeConfig()) { matcher = WakeMatcher(config: config) }

    /// Every result of the second recogniser. Returns a new hit, or the last one with changes.
    public mutating func heard(_ r: HeardResult, onsetAt: TimeInterval?) -> WakeEarHit? {
        guard !r.isFinal, r.start.isFinite, r.end.isFinite, r.receivedAt.isFinite else { return nil }
        // Results can arrive late and several at once; how far the recogniser was in the audio orders them better than the clock.
        let now = min(r.receivedAt, r.end + Self.lag)
        var changed: WakeEarHit?
        if let start, abs(start - r.start) > 0.001 {
            words = []; bare = []; seen = []
            if hit != nil { hit!.command = nil; changed = hit; hit = nil }
        }
        start = r.start
        take(r.tokens.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map(String.init) }, now)
        fired.removeAll { now - $0 > 120 }

        if let onset = onsetAt {
            for k in bare.indices where matcher.isWakeWord(bare[k]) && now - seen[k] <= Self.fresh && seen[k] >= onset - Self.slack && !fired.contains(seen[k]) {
                guard let prefix = isFirst(k, onset) else { continue }
                fired.append(seen[k])
                guard now - onset <= Self.latest else { continue }
                hit = WakeEarHit(at: r.receivedAt, onsetAt: onset, audioEnd: r.end, hasPrefix: prefix, command: Array(words[(k + 1)...]))
                return hit
            }
        }
        guard var h = hit else { return changed }
        if r.receivedAt - h.at > Self.follow { hit = nil; return changed }
        // Not necessarily the same word: "Jarvis Jarvis" often turns into "hey Jarvis".
        let speech = bare.indices.filter { seen[$0] >= h.onsetAt - Self.slack }
        if let k = speech.prefix(2).first(where: { matcher.isWakeWord(bare[$0]) && isFirst($0, h.onsetAt) != nil }) {
            h.standing = true
            h.command = Array(words[(k + 1)...])
        } else {
            h.standing = false
        }
        if h == hit { return changed }
        hit = h
        return h
    }

    /// nil = words of the same speech came before; else whether "hey" did.
    private func isFirst(_ k: Int, _ onset: TimeInterval) -> Bool? {
        let before = bare.indices.filter { $0 < k && seen[$0] >= onset - Self.slack }
        if before.isEmpty { return false }
        return before.count == 1 && (WakeMatcher.isPrefix(bare[before[0]]) || bare[before[0]] == Self.heyMisheard) ? true : nil
    }

    /// Takes the new text. Words that were there before keep the time at which they appeared.
    private mutating func take(_ new: [String], _ now: TimeInterval) {
        let kept = new.map { ($0, Words.bare($0)) }.filter { !$0.1.isEmpty }
        let next = kept.map(\.1)
        var times = [TimeInterval](repeating: now, count: next.count)
        align(0..<bare.count, 0..<next.count, next, &times)
        words = kept.map(\.0); bare = next; seen = times
    }

    /// Longest matching run first, then the same on both sides of it.
    private func align(_ a: Range<Int>, _ b: Range<Int>, _ next: [String], _ times: inout [TimeInterval]) {
        var a = a, b = b
        while let i = a.first, let j = b.first, bare[i] == next[j] {
            times[j] = seen[i]
            a = (i + 1)..<a.upperBound; b = (j + 1)..<b.upperBound
        }
        guard !a.isEmpty, !b.isEmpty else { return }
        var best = (i: 0, j: 0, n: 0)
        var row = [Int](repeating: 0, count: b.count + 1)
        for i in a {
            var last = 0
            for (x, j) in b.enumerated() {
                let up = row[x + 1]
                row[x + 1] = bare[i] == next[j] ? last + 1 : 0
                if row[x + 1] > best.n { best = (i + 1 - row[x + 1], j + 1 - row[x + 1], row[x + 1]) }
                last = up
            }
        }
        if best.n > 0 {
            for k in 0..<best.n { times[best.j + k] = seen[best.i + k] }
            align(a.lowerBound..<best.i, b.lowerBound..<best.j, next, &times)
            align((best.i + best.n)..<a.upperBound, (best.j + best.n)..<b.upperBound, next, &times)
        } else if a.count == b.count {
            // A word that only grew or shrank ("ja", "jarvis") is the same word.
            for (i, j) in zip(a, b) where bare[i].hasPrefix(next[j]) || next[j].hasPrefix(bare[i]) { times[j] = seen[i] }
        }
    }
}
