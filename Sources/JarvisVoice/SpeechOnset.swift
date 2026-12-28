import Foundation

struct SpeechOnset: Sendable {
    static let window: TimeInterval = 0.1, quiet: TimeInterval = 0.5
    /// Power over the noise, averaged over the bands. Steady noise stays under 1.5.
    static let least = 2.0
    /// A whisper of the device itself, full scale = 1.
    static let faintest = 0.0012
    static let bands: [(low: Double, high: Double)] = [(120, 300), (300, 700), (700, 1_800), (1_800, 5_000)]

    private(set) var onsetAt: TimeInterval?
    private(set) var lastSpeechAt: TimeInterval?
    private var filters: [Band] = []
    private var floors: [Double] = []
    private var power = [Double](repeating: 0, count: bands.count), all = 0.0, count = 0

    /// Two poles up, two down.
    private struct Band: Sendable {
        var high: Biquad, low: Biquad
        init(_ b: (low: Double, high: Double), _ rate: Double) { high = Biquad(b.low, rate, high: true); low = Biquad(b.high, rate, high: false) }
        mutating func run(_ x: Double) -> Double { low.run(high.run(x)) }
    }
    private struct Biquad: Sendable {
        var b0, b1, b2, a1, a2: Double, z1 = 0.0, z2 = 0.0
        init(_ f: Double, _ rate: Double, high: Bool) {
            let w = 2 * Double.pi * f / rate, c = cos(w), a = sin(w) / 2.0.squareRoot(), n = 1 + a
            b0 = (high ? 1 + c : 1 - c) / 2 / n; b1 = (high ? -(1 + c) : 1 - c) / n; b2 = b0; a1 = -2 * c / n; a2 = (1 - a) / n
        }
        mutating func run(_ x: Double) -> Double { let y = b0 * x + z1; z1 = b1 * x - a1 * y + z2; z2 = b2 * x - a2 * y; return y }
    }

    mutating func feed(_ samples: UnsafeBufferPointer<Int16>, rate: Double, endingAt end: TimeInterval) {
        let size = Int((rate * Self.window).rounded())
        guard size > 0 else { return }
        if filters.isEmpty { filters = Self.bands.map { Band($0, rate) } }
        for (i, s) in samples.enumerated() {
            let x = Double(s) / 32_768
            for k in filters.indices { let y = filters[k].run(x); power[k] += y * y }
            all += x * x; count += 1
            if count >= size {
                level(power.map { $0 / Double(size) }, (all / Double(size)).squareRoot(), endingAt: end - Double(samples.count - 1 - i) / rate)
                power = power.map { _ in 0 }; all = 0; count = 0
            }
        }
    }

    private mutating func level(_ p: [Double], _ rms: Double, endingAt end: TimeInterval) {
        let p = p.map { max($0, 1e-9) }
        // The first window only settles the filters.
        guard !floors.isEmpty else { floors = p; return }
        for k in p.indices { floors[k] = p[k] < floors[k] ? 0.7 * floors[k] + 0.3 * p[k] : min(p[k], floors[k] * 1.03) }
        let over = zip(p, floors).map { min($0 / $1, 20) }.reduce(0, +) / Double(p.count)
        guard over >= Self.least, rms >= Self.faintest else { return }
        let start = end - Self.window
        if lastSpeechAt.map({ start - $0 >= Self.quiet - 0.001 }) ?? true { onsetAt = start }
        lastSpeechAt = end
    }

    /// Where the speech began that a word belongs to which was written at `t`: the fine ear knows best, unless it has been hearing something for long
    /// (music, a talk in the next room). Then the loud voice in front of it counts, as before.
    static func best(fine: TimeInterval?, loud: TimeInterval?, at t: TimeInterval) -> TimeInterval? {
        guard let fine else { return loud }
        return t - fine <= latest ? fine : loud ?? fine
    }
    /// The same as `WakeEar.latest`, which is not public.
    static let latest: TimeInterval = 2.5
}
