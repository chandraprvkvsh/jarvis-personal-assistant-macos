import Foundation
import JarvisCommands

/// What a listed name opens. Fixed in the user's file; no spoken word is ever passed on.
public enum LaunchTarget: Equatable, Sendable {
    case app(bundleID: String), link(URL)
    /// `safe`: the user wrote that it may run without a question.
    case shortcut(name: String, safe: Bool)
}

public struct LaunchEntry: Equatable, Sendable {
    /// Spoken names, in the form commands are compared in.
    public var names: [String]
    public var target: LaunchTarget
}

public struct LaunchList: Equatable, Sendable {
    public var entries: [LaunchEntry]
    public static let fileName = "launch.json"
    static let maxBytes = 65_536, maxEntries = 100

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case notYours, openToOthers, tooLarge, notUnderstood(String)
        public var description: String {
            switch self {
            case .notYours: return "it has to be an ordinary file that belongs to you, not a link"
            case .openToOthers: return "other accounts can open it; set its permissions to 600"
            case .tooLarge: return "it is too large"
            case .notUnderstood(let what): return what
            }
        }
    }

    /// No file is an empty list. The checks are made on the file that was opened, so it cannot be exchanged in between.
    public static func load(path: String) throws -> LaunchList {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { if errno == ENOENT { return LaunchList(entries: []) }; throw Problem.notYours }
        defer { close(fd) }
        var s = stat()
        guard fstat(fd, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG, s.st_uid == geteuid(), s.st_nlink == 1 else { throw Problem.notYours }
        guard s.st_mode & 0o077 == 0 else { throw Problem.openToOthers }
        guard s.st_size <= maxBytes else { throw Problem.tooLarge }
        let data = FileHandle(fileDescriptor: fd, closeOnDealloc: false).readData(ofLength: maxBytes + 1)
        guard data.count <= maxBytes else { throw Problem.tooLarge }
        return try parse(data)
    }

    public static func parse(_ data: Data) throws -> LaunchList {
        guard let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], Set(top.keys) == ["entries"], let raw = top["entries"] as? [[String: Any]] else {
            throw Problem.notUnderstood("it must be {\"entries\": [ ... ]}")
        }
        guard raw.count <= maxEntries else { throw Problem.tooLarge }
        var out: [LaunchEntry] = [], seen: Set<String> = []
        for (i, e) in raw.enumerated() {
            func bad(_ why: String) -> Problem { .notUnderstood("entry \(i + 1): \(why)") }
            guard Set(e.keys).isSubset(of: ["say", "app", "link", "shortcut", "safe"]) else { throw bad("only say, app, link, shortcut and safe are allowed") }
            guard let say = e["say"] as? [String], (1...5).contains(say.count) else { throw bad("say must be a list of one to five names") }
            var names: [String] = []
            for s in say {
                let n = name(s)
                guard n.range(of: #"^[\p{L}\p{N}][\p{L}\p{N}' -]{1,39}$"#, options: .regularExpression) != nil, !n.contains("jarvis") else { throw bad("a name needs 2 to 40 letters or digits, and not mine") }
                guard seen.insert(n).inserted else { throw bad("the name \"\(n)\" is there twice") }
                names.append(n)
            }
            guard ["app", "link", "shortcut"].filter({ e[$0] != nil }).count == 1 else { throw bad("it needs exactly one of app, link and shortcut") }
            guard e["safe"] == nil || (e["shortcut"] != nil && isBool(e["safe"])) else { throw bad("safe is true or false, for a shortcut only") }
            let target: LaunchTarget
            if let id = e["app"] as? String {
                guard id.range(of: #"^[A-Za-z0-9-]+(?:\.[A-Za-z0-9_-]+)+$"#, options: .regularExpression) != nil, id.count <= 155 else { throw bad("app must be a bundle id such as com.apple.iCal") }
                target = .app(bundleID: id)
            } else if let l = e["link"] as? String {
                guard let u = link(l) else { throw bad("link must begin with https://, or http:// on this Mac, without a password") }
                target = .link(u)
            } else if let s = e["shortcut"] as? String {
                // A name that begins with a dash would be read as an option.
                guard (1...100).contains(s.count), !s.hasPrefix("-"), s == s.trimmingCharacters(in: .whitespaces), s.rangeOfCharacter(from: .controlCharacters) == nil else { throw bad("that is no name of a shortcut") }
                target = .shortcut(name: s, safe: e["safe"] as? Bool ?? false)
            } else { throw bad("app, link and shortcut are texts") }
            out.append(LaunchEntry(names: names, target: target))
        }
        return LaunchList(entries: out)
    }
    private static func isBool(_ x: Any?) -> Bool { (x as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false }

    /// https anywhere; http only to this Mac.
    static func link(_ s: String) -> URL? {
        guard s.count <= 2000, s.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 && $0.value != 127 && $0 != "\\" }), let c = URLComponents(string: s), let host = c.host?.lowercased(), !host.isEmpty,
              c.user == nil, c.password == nil, let scheme = c.scheme?.lowercased() else { return nil }
        guard scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)) else { return nil }
        return c.url
    }

    /// The form both the file and the spoken words are brought into: small letters, single spaces, no "the" or "my" in front.
    static func name(_ s: String) -> String {
        CommandText.plain("open " + s).replacingOccurrences(of: #"^open (?:(?:the|my) )?"#, with: "", options: .regularExpression)
    }
    /// Equal to a listed name, nothing less.
    func entry(named n: String) -> LaunchEntry? { let n = Self.name(n); return entries.first { $0.names.contains(n) } }
}
