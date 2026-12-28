import Foundation

public struct VoiceActivity: Sendable {
    /// Seconds per level. The floor moves once per window, so the window is part of the rule.
    public static let window: TimeInterval = 0.1
    static let onsetQuiet: TimeInterval = 0.5

    /// End of the last window with speech.
    public private(set) var lastSpeechAt: TimeInterval?
    /// Start of the first window with speech after a pause.
    public private(set) var onsetAt: TimeInterval?
    private var floor: Double?
    private var sum = 0.0, count = 0

    public init() {}

    /// The RMS (full scale = 1) of the window that ends at `end`. True when it holds speech.
    @discardableResult
    public mutating func level(_ rms: Double, endingAt end: TimeInterval) -> Bool {
        guard rms.isFinite, end.isFinite else { return false }
        let quietest = max(rms, 0.0003), f = min(quietest, (floor ?? quietest) * 1.02)
        floor = f
        guard rms > max(0.004, f * 2.2) else { return false }
        let start = end - Self.window
        if lastSpeechAt.map({ start - $0 >= Self.onsetQuiet - 0.001 }) ?? true { onsetAt = start }
        lastSpeechAt = end
        return true
    }

    /// Any amount of 16-bit audio that ends at `end`. True when a window with speech was completed.
    public mutating func feed(_ samples: UnsafeBufferPointer<Int16>, rate: Double, endingAt end: TimeInterval) -> Bool {
        let size = Int((rate * Self.window).rounded())
        guard size > 0 else { return false }
        var spoke = false
        for (i, s) in samples.enumerated() {
            let x = Double(s) / 32768
            sum += x * x; count += 1
            if count >= size {
                if level((sum / Double(count)).squareRoot(), endingAt: end - Double(samples.count - 1 - i) / rate) { spoke = true }
                sum = 0; count = 0
            }
        }
        return spoke
    }
}
