import Foundation
import AppKit
import AVFoundation
import JarvisCore
import JarvisSpeech
import JarvisVoice
import JarvisSuite
import JarvisScheduler
import JarvisLLM

enum Probes {
    static func run(hotKeyStatus: Int32?, testMode: Bool, offline: Bool) async -> [String: String] {
        let sp = AppleTranscriber.status(), checked = LLMConfig.loadChecked(testMode: testMode, offline: offline)
        var out: [String: String] = [
            "bundle_id": Bundle.main.bundleIdentifier ?? "none",
            "bundle_is_app": String(Bundle.main.bundlePath.hasSuffix(".app")),
            "speech_auth": sp.speech, "mic_auth": sp.microphone,
            "speech_on_device": String(sp.onDevice), "speech_available": String(sp.available),
            "notifications": await UNNotificationSink.authorizationStatus(),
            "suite_folder": (SuiteWiring.switchesPath() as NSString).deletingLastPathComponent,
            "voice": VoiceChoice.pick(VoiceChoice.installed(), saved: nil)?.name ?? "none",
            "model_configured": String(checked.config != nil),
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
        ]
        if let h = hotKeyStatus { out["hotkey_status"] = h == 0 ? "registered" : "error \(h)" }
        if let cfg = checked.config { out["model_host_warning"] = cfg.hostWarning ?? "none"; out["model"] = cfg.model }
        if let n = checked.note, checked.config == nil { out["model_refused"] = n }
        return out
    }
}
