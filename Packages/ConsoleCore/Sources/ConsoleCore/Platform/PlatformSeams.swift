import Foundation

// MARK: secrets

public enum SecretKey: String, CaseIterable, Sendable {
    case modelAPIKey = "model-api-key"        // the user's LAN model key (OpenAI-compatible)
    case consoleSession = "console-session"   // the console login token (pa_session value)
}

public enum SecretError: Error, Equatable, Sendable {
    case notFound
    case denied            // keychain locked / user denied access
    case unexpected(Int32) // OSStatus; never the secret
}

public protocol SecretStoring: Sendable {
    func read(_ key: SecretKey) throws -> String
    func write(_ key: SecretKey, value: String) throws
    func delete(_ key: SecretKey) throws
    func exists(_ key: SecretKey) -> Bool
}

/// Removes known secret values from any text before it is shown, logged or spoken (defence in depth; nothing should contain them).
public struct Redactor: Sendable {
    let secrets: [String]
    public init(secrets: [String]) { self.secrets = secrets.filter { $0.count >= 8 } }
    public func redact(_ text: String) -> String {
        var t = text
        for s in secrets { t = t.replacingOccurrences(of: s, with: "[redacted]") }
        return t
    }
}

// MARK: permissions

public enum PermissionKind: String, CaseIterable, Sendable, Identifiable {
    case microphone, speechRecognition, notifications, accessibility
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .microphone: return "Microphone"
        case .speechRecognition: return "Speech recognition"
        case .notifications: return "Notifications"
        case .accessibility: return "Accessibility (optional)"
        }
    }

    /// Plain words, shown BEFORE the system prompt appears (explain first, then ask).
    public var explanation: String {
        switch self {
        case .microphone:
            return "Jarvis listens only while you hold the talk key. The sound stays in memory on this Mac and is never saved or sent anywhere."
        case .speechRecognition:
            return "Turns what you say into text. Jarvis uses on-device recognition only; if your Mac cannot do that for your language, voice input stays off rather than sending audio to Apple."
        case .notifications:
            return "Lets Jarvis show your reminders and one daily digest. Quiet hours and a daily limit keep it calm."
        case .accessibility:
            return "Not needed for the talk key. Only needed later if you turn on desktop actions. You can skip it."
        }
    }

    public var isOptional: Bool { self == .accessibility }

    /// System Settings deep link (UNVERIFIED on macOS 15+; Apple changes these anchors between releases. Fallback: open the
    /// Privacy & Security pane and tell the user which row to find).
    public var settingsURL: String {
        switch self {
        case .microphone: return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .speechRecognition: return "x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
        case .notifications: return "x-apple.systempreferences:com.apple.preference.notifications"
        case .accessibility: return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        }
    }

    /// What to do when it was denied (shown with an "Open System Settings" button). Jarvis never retries the prompt by itself.
    public var deniedHelp: String {
        switch self {
        case .microphone: return "Microphone access is off, so voice input is off. Typing still works. To turn it on: System Settings > Privacy & Security > Microphone > Jarvis."
        case .speechRecognition: return "Speech recognition is off, so voice input is off. Typing still works. To turn it on: System Settings > Privacy & Security > Speech Recognition > Jarvis."
        case .notifications: return "Notifications are off, so reminders show only inside the app. To turn them on: System Settings > Notifications > Jarvis."
        case .accessibility: return "Accessibility is off. Nothing in the voice experience needs it."
        }
    }
}

public enum PermissionStatus: String, Equatable, Sendable { case notDetermined, granted, denied, restricted, unavailable }

@MainActor
public protocol PermissionProviding: AnyObject {
    func status(_ kind: PermissionKind) async -> PermissionStatus
    /// Shows the system prompt (only when notDetermined). Never called without the user pressing "Continue" on our explanation.
    func request(_ kind: PermissionKind) async -> PermissionStatus
    func openSettings(_ kind: PermissionKind)
}

// MARK: notifications

public struct LocalNotification: Equatable, Sendable {
    public enum Level: String, Sendable { case passive, active, timeSensitive }
    public var id: String
    public var title: String
    public var body: String
    public var fireDate: Date?
    public var level: Level
    public var silent: Bool
    public init(id: String, title: String, body: String, fireDate: Date?, level: Level = .active, silent: Bool = false) {
        self.id = id; self.title = title; self.body = body; self.fireDate = fireDate; self.level = level; self.silent = silent
    }
}

@MainActor
public protocol Notifying: AnyObject {
    func schedule(_ n: LocalNotification) async throws
    func cancel(id: String)
}

// MARK: settings (non-secret)

public protocol SettingsStoring: AnyObject {
    func string(_ key: String) -> String?
    func set(_ value: String?, for key: String)
    func data(_ key: String) -> Data?
    func setData(_ value: Data?, for key: String)
}

public enum SettingsKeyGuard {
    static let forbidden = ["key", "token", "secret", "password", "session", "cookie", "credential"]
    /// True when a settings key name looks like it would hold a secret. Such keys are refused by `AppSettings`.
    public static func looksSecret(_ name: String) -> Bool {
        let n = name.lowercased()
        return forbidden.contains { n.contains($0) }
    }
}

public final class InMemorySettings: SettingsStoring {
    var strings: [String: String] = [:]
    var blobs: [String: Data] = [:]
    public init() {}
    public func string(_ key: String) -> String? { strings[key] }
    public func set(_ value: String?, for key: String) { strings[key] = value }
    public func data(_ key: String) -> Data? { blobs[key] }
    public func setData(_ value: Data?, for key: String) { blobs[key] = value }
}

/// Typed view over SettingsStoring. Every key is checked against SettingsKeyGuard (a test walks all of them).
public final class AppSettings {
    public static let allKeys = ["voiceIdentifier", "region", "consoleBaseURL", "serviceMode", "quietHours", "budget",
                                 "headphoneMode", "voiceApprovals", "firstRunDone", "reminderQuietMode", "muted",
                                 "modelURL", "modelLANAcknowledged", "adviceSeen"]
    let store: SettingsStoring
    public init(store: SettingsStoring) { self.store = store }

    func get(_ k: String) -> String? { precondition(!SettingsKeyGuard.looksSecret(k)); return store.string(k) }
    func put(_ k: String, _ v: String?) { precondition(!SettingsKeyGuard.looksSecret(k)); store.set(v, for: k) }

    public var voiceIdentifier: String? { get { get("voiceIdentifier") } set { put("voiceIdentifier", newValue) } }
    public var region: HelplineRegion? { get { get("region").flatMap(HelplineRegion.init(rawValue:)) } set { put("region", newValue?.rawValue) } }
    public var consoleBaseURL: String? { get { get("consoleBaseURL") } set { put("consoleBaseURL", newValue) } }
    /// The model endpoint URL (no key in it: userinfo is refused by the policy). The key lives in the Keychain.
    public var modelURL: String? { get { get("modelURL") } set { put("modelURL", newValue) } }
    public var modelLANAcknowledged: String? { get { get("modelLANAcknowledged") } set { put("modelLANAcknowledged", newValue) } }
    public var adviceSeen: Bool { get { get("adviceSeen") == "1" } set { put("adviceSeen", newValue ? "1" : "0") } }
    public var serviceMode: String { get { get("serviceMode") ?? "local" } set { put("serviceMode", newValue) } }
    public var headphoneMode: Bool { get { get("headphoneMode") == "1" } set { put("headphoneMode", newValue ? "1" : "0") } }
    /// Voice approvals default ON for class A/B only after first run; health is physical whatever this says.
    public var voiceApprovals: Bool { get { get("voiceApprovals") != "0" } set { put("voiceApprovals", newValue ? "1" : "0") } }
    public var firstRunDone: Bool { get { get("firstRunDone") == "1" } set { put("firstRunDone", newValue ? "1" : "0") } }
    public var muted: Bool { get { get("muted") == "1" } set { put("muted", newValue ? "1" : "0") } }
    public var reminderQuietMode: ReminderQuietMode {
        get { get("reminderQuietMode").flatMap(ReminderQuietMode.init(rawValue:)) ?? .silentNotification }
        set { put("reminderQuietMode", newValue.rawValue) }
    }
    public var quietHours: QuietHours {
        get { store.data("quietHours").flatMap { try? JSONDecoder().decode(QuietHours.self, from: $0) } ?? QuietHours() }
        set { store.setData(try? JSONEncoder().encode(newValue), for: "quietHours") }
    }
    public var budget: InterruptionBudget {
        get { store.data("budget").flatMap { try? JSONDecoder().decode(InterruptionBudget.self, from: $0) } ?? InterruptionBudget() }
        set { store.setData(try? JSONEncoder().encode(newValue), for: "budget") }
    }
}
