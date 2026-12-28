import Foundation

/// The only source of time in an app. A model is never the clock.
public protocol Clock: Sendable {
    func now() -> Date
}

public struct SystemClock: Clock {
    public init() {}
    public func now() -> Date { Date() }
}

/// A clock tests and headless drivers can move by hand.
public final class FakeClock: Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    public init(_ start: Date) { current = start }
    public func now() -> Date { lock.lock(); defer { lock.unlock() }; return current }
    public func set(_ date: Date) { lock.lock(); current = date; lock.unlock() }
    public func advance(seconds: TimeInterval) { lock.lock(); current = current.addingTimeInterval(seconds); lock.unlock() }
}

public extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Removes secrets from text before it is logged or shown.
public enum Redact {
    public static func scrub(_ text: String, secret: String = "") -> String {
        var t = text
        if !secret.isEmpty { t = t.replacingOccurrences(of: secret, with: "[redacted]") }
        return t.replacingOccurrences(of: #"(?i)bearer\s+[A-Za-z0-9._\-]+"#, with: "Bearer [redacted]", options: .regularExpression)
            .replacingOccurrences(of: #"sk-[A-Za-z0-9_\-]{8,}"#, with: "sk-[redacted]", options: .regularExpression)
    }
}

public enum JSONExtract {
    /// First balanced {...} object in the text, ignoring braces inside strings; code fences are stripped first.
    public static func firstObject(in text: String) -> String? {
        let t = text.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        let chars = Array(t)
        guard let start = chars.firstIndex(of: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        for i in start..<chars.count {
            let c = chars[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            if c == "\"" { inString = true }
            else if c == "{" { depth += 1 }
            else if c == "}" { depth -= 1; if depth == 0 { return String(chars[start...i]) } }
        }
        return nil
    }
}

/// What kind of data an app holds. The orchestrator fixes this from the app's identity and never trusts a sibling's own claim.
public enum DataClass: String, Codable, Sendable { case general, health }

/// The apps of the suite. Names, folders, socket files and code identifiers are defined once, here, so every app finds its siblings the same way.
public enum SuiteApp: String, CaseIterable, Sendable, Codable {
    case jarvis, vitalis

    /// Folder name under ~/Library/Application Support.
    public var supportDirName: String {
        switch self {
        case .jarvis: return "JarvisReminder"      // the existing app keeps its folder, so no data moves
        case .vitalis: return "VitalisMac"
        }
    }
    public var displayName: String { switch self { case .jarvis: return "Jarvis"; case .vitalis: return "Vitalis" } }
    public var bundleName: String { switch self { case .jarvis: return "JarvisReminder"; case .vitalis: return "Vitalis" } }
    /// The code-signing identifier a genuine copy of the app carries (checked on the other end of the socket).
    public var codeIdentifier: String { switch self { case .jarvis: return "dev.local.jarvis-reminder"; case .vitalis: return "dev.local.vitalis-mac" } }
    public var dataClass: DataClass { switch self { case .jarvis: return .general; case .vitalis: return .health } }
}

public enum AppPaths {
    /// ~/Library/Application Support/<app>, or the override used by tests (JARVIS_SUITE_HOME replaces ~/Library/Application Support).
    public static func supportDir(_ app: SuiteApp, environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        let base: String
        if let o = environment["JARVIS_SUITE_HOME"], !o.isEmpty { base = (o as NSString).expandingTildeInPath }
        else { base = ("~/Library/Application Support" as NSString).expandingTildeInPath }
        return (base as NSString).appendingPathComponent(app.supportDirName)
    }
    public static func socketPath(_ app: SuiteApp, environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        (supportDir(app, environment: environment) as NSString).appendingPathComponent("ipc.sock")
    }
    public static func snapshotPath(_ app: SuiteApp, environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        (supportDir(app, environment: environment) as NSString).appendingPathComponent("snapshot.json")
    }
    /// Creates the folder with owner-only permissions.
    @discardableResult
    public static func ensureDir(_ path: String) throws -> String {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(path, 0o700)
        return path
    }
}
