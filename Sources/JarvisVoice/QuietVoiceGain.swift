import AVFoundation

struct QuietVoiceGain: Sendable {
    /// 12 dB.
    static let most: Float = 4
    /// The loudest sample may come up to here.
    static let top: Float = 0.35
    /// Per second, after something loud: a pause between two words must not raise the noise.
    static let recovery: Float = 1.12
    private(set) var gain: Float = most

    /// A copy; the buffer itself stays as the microphone gave it, for everything that measures it.
    mutating func louder(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        let n = Int(b.frameLength)
        guard n > 0, let from = b.int16ChannelData?[0], let out = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength), let to = out.int16ChannelData?[0] else { return b }
        var peak: Float = 0
        for i in 0..<n { peak = max(peak, abs(Float(from[i])) / 32_768) }
        let seconds = Float(n) / Float(b.format.sampleRate), before = gain
        gain = max(1, min(Self.most, before * pow(Self.recovery, seconds), Self.top / max(peak, 1e-6)))
        out.frameLength = b.frameLength
        // Down at once, up without a step.
        let start = min(before, gain), step = (gain - start) / Float(n)
        for i in 0..<n { to[i] = Int16(max(-32_768, min(32_767, (Float(from[i]) * (start + step * Float(i))).rounded()))) }
        return out
    }
}
