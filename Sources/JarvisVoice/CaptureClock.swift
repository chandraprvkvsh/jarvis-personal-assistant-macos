import AVFoundation

/// The one clock of the voice session: seconds since it was made, on the host clock that also stamps microphone buffers.
/// It never goes backwards and stands still while the Mac sleeps.
public struct CaptureClock: Sendable {
    private let zero: TimeInterval
    public init() { zero = AVAudioTime.seconds(forHostTime: mach_absolute_time()) }
    public var now: TimeInterval { AVAudioTime.seconds(forHostTime: mach_absolute_time()) - zero }
    public func time(host: UInt64) -> TimeInterval { AVAudioTime.seconds(forHostTime: host) - zero }
}
