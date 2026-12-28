import Foundation

public enum LaunchAgentError: Error, Equatable, Sendable {
    case badLabel
    case notAbsolute
    case symlinkedFolder
    case exists
}

public struct LaunchAgentSpec: Equatable, Sendable {
    public var label: String
    public var programArguments: [String]
    public init(label: String = "local.jarvis-console", programArguments: [String]) {
        self.label = label; self.programArguments = programArguments
    }

    /// The executable inside the installed bundle, e.g. ~/Applications/Jarvis Console.app/Contents/MacOS/JarvisApp.
    public static func forApp(executablePath: String) -> LaunchAgentSpec { LaunchAgentSpec(programArguments: [executablePath]) }
}

public enum LaunchAgentPlist {
    static func validLabel(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 128 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
            && !s.hasPrefix(".") && !s.contains("..")
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default: out += (u.value < 0x20 && u != "\t" && u != "\n") ? " " : String(u)
            }
        }
        return out
    }

    public static func render(_ spec: LaunchAgentSpec) throws -> String {
        guard validLabel(spec.label) else { throw LaunchAgentError.badLabel }
        guard let exe = spec.programArguments.first, exe.hasPrefix("/") else { throw LaunchAgentError.notAbsolute }
        var l: [String] = []
        l.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
        l.append(#"<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">"#)
        l.append(#"<plist version="1.0">"#)
        l.append("<dict>")
        l.append("  <key>Label</key><string>\(escape(spec.label))</string>")
        l.append("  <key>ProgramArguments</key>")
        l.append("  <array>")
        for a in spec.programArguments { l.append("    <string>\(escape(a))</string>") }
        l.append("  </array>")
        l.append("  <key>RunAtLoad</key><true/>")
        l.append("  <key>KeepAlive</key><false/>")
        l.append("  <key>ProcessType</key><string>Interactive</string>")
        l.append("  <key>LimitLoadToSessionType</key><string>Aqua</string>")
        l.append("  <key>Umask</key><integer>63</integer>")
        l.append("  <key>ThrottleInterval</key><integer>10</integer>")
        l.append("</dict>")
        l.append("</plist>")
        return l.joined(separator: "\n") + "\n"
    }

    public static func path(label: String, home: String) -> String { home + "/Library/LaunchAgents/" + label + ".plist" }

    /// Commands SHOWN to the user (never executed by Jarvis).
    public static func ownerCommands(label: String, plistPath: String, uid: UInt32) -> (load: String, unload: String, check: String) {
        ("launchctl bootstrap gui/\(uid) '\(plistPath)'",
         "launchctl bootout gui/\(uid)/\(label) ; rm '\(plistPath)'",
         "launchctl print gui/\(uid)/\(label)")
    }
}

/// Writes a plist file atomically with mode 0644 (launchd refuses group/world-WRITABLE agent files; 0644 is the usual mode).
/// Refuses a symlinked target folder, and refuses to overwrite unless `replace` is true.
public enum LaunchAgentWriter {
    public static func write(_ text: String, to path: String, replace: Bool, fm: FileManager = .default) throws {
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        if let attrs = try? fm.attributesOfItem(atPath: dir.path), (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
            throw LaunchAgentError.symlinkedFolder
        }
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }
        if fm.fileExists(atPath: path) && !replace { throw LaunchAgentError.exists }
        try Data(text.utf8).write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
    }
}
