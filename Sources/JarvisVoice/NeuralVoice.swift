import AVFoundation
import Foundation
import NaturalLanguage

/// Speaks with the neural voice, one sentence after the other: the first is heard while the next is rendered. Stopping is immediate. The system
/// voice takes over whenever the neural one is missing, fails or is slow, so a line is never lost.
public final class NeuralVoice: VoiceEngine, @unchecked Sendable {
    private final class Line {
        let pieces: [String], began: @Sendable () -> Void, ended: @Sendable () -> Void
        let speaker: NeuralSpeaker, speed: Double, at = Date()
        /// `next`: the piece that is being rendered. `out`: buffers that were handed to the output and not played yet.
        var next = 0, out = 0, started = false, rendered = false
        /// From this piece on the system voice speaks, after what is still playing.
        var hand: Int?, falling = false
        init(_ p: [String], _ s: NeuralSpeaker, _ v: Double, _ b: @escaping @Sendable () -> Void, _ e: @escaping @Sendable () -> Void) { pieces = p; speaker = s; speed = v; began = b; ended = e }
    }

    private let renderer: NeuralRendering, output: PlayerOutput, fallback: VoiceEngine
    /// How long the first sound may take.
    private let patience: TimeInterval
    /// How long the system voice speaks after the neural one was late `maxLate` times in a row.
    private let rest: TimeInterval
    static let maxLate = 2
    /// What the helper renders. Another format only costs a second `open`.
    nonisolated(unsafe) static let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: false)
    private let lock = NSLock()
    private var chosen: NeuralSpeaker?, speed = 1.0
    private var _firstSound: TimeInterval?
    // Main thread only.
    private var line: Line?, late = 0, restingUntil = Date.distantPast
    public var onSpeaker: ((_ usual: Bool, _ midway: Bool) -> Void)?

    public init(speaker: NeuralSpeaker?, renderer: NeuralRendering, output: PlayerOutput = EngineOutput(), fallback: VoiceEngine, patience: TimeInterval = 1.5, rest: TimeInterval = 300) {
        chosen = speaker; self.renderer = renderer; self.output = output; self.fallback = fallback; self.patience = patience; self.rest = rest
        if speaker != nil { renderer.start() }
    }

    public func use(_ s: NeuralSpeaker?) { lock.withLock { chosen = s }; if s != nil { renderer.start() } }
    public func use(rate: Float) { lock.withLock { speed = min(1.25, max(0.8, Double(rate / SystemVoice.normalRate))) } }
    /// Seconds from the last line to its first sound.
    public var firstSound: TimeInterval? { lock.withLock { _firstSound } }

    public func speak(_ text: String, began: @escaping @Sendable () -> Void, ended: @escaping @Sendable () -> Void) {
        let (speaker, speed) = lock.withLock { (chosen, self.speed) }
        let asked = Date()
        DispatchQueue.main.async { [self] in
            let l = Line(SpokenPieces.split(text), speaker ?? .heart, speed, { [weak self] in self?.lock.withLock { self?._firstSound = Date().timeIntervalSince(asked) }; began() }, ended)
            line = l
            guard speaker != nil, renderer.isReady, Date() >= restingUntil, !l.pieces.isEmpty else {
                if speaker != nil { renderer.start() }
                return fall(l, text, told: speaker != nil)
            }
            render(l)
            DispatchQueue.main.asyncAfter(deadline: .now() + patience) { [weak self] in
                guard let self, self.line === l, !l.started, !l.falling else { return }
                self.wasLate()
                self.fall(l, text)
            }
            // After the timer, which it must not delay: the output starts while the first sentence is rendered. If it cannot, `arrived` tries again and hands the line over, as before.
            if let f = Self.format { try? output.open(f) }
        }
    }

    private func wasLate() {
        late += 1
        if late >= Self.maxLate { late = 0; restingUntil = Date().addingTimeInterval(rest) }
    }

    private func render(_ l: Line) {
        let i = l.next
        renderer.render(l.pieces[i], voice: l.speaker, speed: l.speed) { [weak self] b in
            nonisolated(unsafe) let b = b
            DispatchQueue.main.async { self?.arrived(b, i, l) }
        }
    }

    private func arrived(_ b: AVAudioPCMBuffer?, _ i: Int, _ l: Line) {
        guard line === l, !l.falling, l.hand == nil else { return }
        guard let b, let b = Self.paused(b, after: l.pieces[i]) else { return handOver(l, from: i) }
        if !l.started {
            do { try output.open(b.format) } catch { return handOver(l, from: i) }
            l.started = true; late = 0
            onSpeaker?(true, false)
            l.began()
        }
        l.out += 1
        output.play(b) { [weak self] in DispatchQueue.main.async { l.out -= 1; self?.check(l) } }
        l.next = i + 1
        if l.next < l.pieces.count { render(l) } else { l.rendered = true }
    }

    /// The rest is said by the system voice: a changed voice is better than half an answer.
    private func handOver(_ l: Line, from i: Int) { l.hand = i; renderer.start(); check(l) }
    private func check(_ l: Line) {
        guard line === l, l.out == 0, !l.falling else { return }
        if let i = l.hand { fall(l, l.pieces[i...].joined(separator: " ")) } else if l.rendered { over(l) }
    }
    private func fall(_ l: Line, _ text: String, told: Bool = true) {
        l.falling = true
        let heard = l.started
        if told { onSpeaker?(false, heard) }
        fallback.speak(text, began: { if !heard { l.began() } }, ended: { [weak self] in DispatchQueue.main.async { self?.over(l) } })
    }
    private func over(_ l: Line) { guard line === l else { return }; line = nil; l.ended() }

    public func stop() {
        DispatchQueue.main.async { [self] in
            guard let l = line else { return }
            if l.falling { return fallback.stop() }
            line = nil
            output.silence()
            l.ended()
        }
    }

    /// The rendered sentences have no silence at their ends.
    static func paused(_ b: AVAudioPCMBuffer, after piece: String) -> AVAudioPCMBuffer? {
        let gap = AVAudioFrameCount(b.format.sampleRate * (piece.last.map { ".!?".contains($0) } == true ? 0.25 : 0.1))
        guard let from = b.int16ChannelData, let out = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength + gap), let to = out.int16ChannelData else { return nil }
        out.frameLength = out.frameCapacity
        memset(to[0], 0, Int(out.frameLength) * 2)
        memcpy(to[0], from[0], Int(b.frameLength) * 2)
        return out
    }
}

/// Cuts a line into what is rendered at once: sentences, long ones at a comma, so that the first sound comes early. Very short ones go with their
/// neighbour, because the voice is weak on a word or two.
enum SpokenPieces {
    static let short = 20, long = 110

    static func split(_ text: String) -> [String] {
        let t = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        guard t.contains(where: { $0.isLetter || $0.isNumber }) else { return [] }
        let k = NLTokenizer(unit: .sentence); k.string = t; k.setLanguage(.english)
        var out: [String] = []
        k.enumerateTokens(in: t.startIndex..<t.endIndex) { r, _ in
            let s = t[r].trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty else { return true }
            if let last = out.last, last.count < short || s.count < short, last.count + s.count < long { out[out.count - 1] = last + " " + s } else { out.append(s) }
            return true
        }
        return out.flatMap(clauses)
    }

    private static func clauses(_ s: String) -> [String] {
        var out: [String] = [], rest = Substring(s)
        while rest.count > long {
            let head = rest.prefix(long), from = head.index(head.startIndex, offsetBy: short)
            // A comma inside a number has no space behind it.
            let marks = head.indices.filter { i in i >= from && ",;:".contains(head[i]) && rest.index(after: i) < rest.endIndex && rest[rest.index(after: i)] == " " }
            guard let cut = marks.last.map({ rest.index(after: $0) }) ?? head.lastIndex(of: " "), cut > rest.startIndex else {
                out.append(String(head)); rest = rest.dropFirst(long); continue
            }
            out.append(String(rest[..<cut])); rest = rest[cut...].drop { $0 == " " }
        }
        if !rest.isEmpty { out.append(String(rest)) }
        return out
    }
}
