import AppKit
import CoreAudio
import Foundation
import IOKit.ps

/// What the Mac is doing, as far as listening is concerned.
public struct SystemConditions: Equatable, Sendable {
    public var screenLocked = false
    public var otherAppUsesMicrophone = false
    public var onBattery = false
    public var headphones = false
    /// Seconds from the app to the air on the present output, as the device reports it (AirPlay: up to two).
    public var outputDelay: TimeInterval = 0
    public init() {}
    static let microphoneReason = "another app is using the microphone", onBatteryReason = "on battery"

    /// The one reason not to listen, most important first. nil = listen.
    public func pauseReason(wakeOnBattery: Bool) -> String? {
        if screenLocked { return "the screen is locked" }
        if otherAppUsesMicrophone { return Self.microphoneReason }
        if onBattery && !wakeOnBattery { return Self.onBatteryReason }
        return nil
    }
}

/// Reads the conditions every two seconds while hands-free is on. Reads only; changes nothing.
public final class SystemMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "jarvis.voice.monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private let onChange: @Sendable (SystemConditions) -> Void

    public init(onChange: @escaping @Sendable (SystemConditions) -> Void) { self.onChange = onChange }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(200))
            t.setEventHandler { [weak self] in self?.onChange(Self.read()) }
            timer = t
            t.resume()
        }
    }

    public func stop() { queue.async { [self] in timer?.cancel(); timer = nil } }

    public static func read() -> SystemConditions {
        var c = SystemConditions()
        c.screenLocked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        c.otherAppUsesMicrophone = otherInput()
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() {
            c.onBattery = type as String == kIOPMBatteryPowerKey
        }
        c.headphones = wiredHeadphones(); c.outputDelay = delay()
        return c
    }

    /// For spoken approvals, which need to know: nil = this Mac cannot tell, and then nothing is approved by voice.
    public static func approvalState() -> (screenLocked: Bool?, inCall: Bool?) {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let call: Bool?
        if #available(macOS 14.4, *) { call = otherInput() } else { call = nil }
        return (session.map { $0["CGSSessionScreenIsLocked"] as? Bool ?? false }, call)
    }

    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func number(_ o: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
        var a = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var v: UInt32 = 0, n = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v) == noErr ? v : nil
    }

    /// Is a process other than this one recording? Apple's own "Hey Siri" listener does not count: it can run all day.
    private static func otherInput() -> Bool {
        guard #available(macOS 14.4, *) else { return false }
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return false }
        return ids.contains { o in
            guard number(o, kAudioProcessPropertyIsRunningInput) == 1, let pid = number(o, kAudioProcessPropertyPID), pid != UInt32(getpid()) else { return false }
            var b = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?, n = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            let bundle = AudioObjectGetPropertyData(o, &b, 0, nil, &n, &name) == noErr ? (name?.takeRetainedValue() as String? ?? "") : ""
            return bundle != "com.apple.CoreSpeech"
        }
    }

    /// In tenths, so that a jitter of the figure is no change.
    private static func delay() -> TimeInterval {
        guard let out = number(system, kAudioHardwarePropertyDefaultOutputDevice) else { return 0 }
        let scope = kAudioObjectPropertyScopeOutput
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = 0.0, n = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(out, &a, 0, nil, &n, &rate) == noErr, rate > 0 else { return 0 }
        var frames = Double(number(out, kAudioDevicePropertyLatency, scope: scope) ?? 0) + Double(number(out, kAudioDevicePropertySafetyOffset, scope: scope) ?? 0)
        if let stream = number(out, kAudioDevicePropertyStreams, scope: scope) { frames += Double(number(stream, kAudioStreamPropertyLatency) ?? 0) }
        return min(3, (frames / rate * 10).rounded(.up) / 10)
    }

    /// Only the wired headphone jack is certain. Bluetooth may be a loudspeaker, so it counts as one (no barge-in by voice).
    private static func wiredHeadphones() -> Bool {
        guard let out = number(system, kAudioHardwarePropertyDefaultOutputDevice), number(out, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn else { return false }
        return number(out, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput) == 0x6864_706E   // 'hdpn'
    }
}
