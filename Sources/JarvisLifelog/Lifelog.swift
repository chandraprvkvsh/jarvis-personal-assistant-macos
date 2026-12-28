import Foundation
import JarvisTrust

/// lifelog could not do it. `code` is lifelog's own word for it ("conflict", "needs_physical_approval").
public enum LifelogError: Error, Equatable, Sendable {
    /// Not installed, too slow, or it broke off. Whether a write went through is then unknown.
    case unreachable
    case refused(code: String)
}

public struct LifelogCall: Sendable {
    let method: String, path: String, body: JSON, key: String
    /// `key` must be the same when the same write is tried again; lifelog then does it once.
    public init(_ method: String, _ path: String, _ body: [String: JSON] = [:], key: String = UUID().uuidString) { self.method = method; self.path = path; self.body = .object(body); self.key = key }
}

public protocol LifelogCalling: Sendable { func call(_ c: LifelogCall) async throws -> JSON }

public struct LifelogProcess: LifelogCalling {
    /// lifelog's own environment. Not configurable by a file or a sentence.
    public static let python = ("~/.local/share/jarvis/lifelog/venv/bin/python" as NSString).expandingTildeInPath
    let python: String, folder: String, limit: TimeInterval

    /// `folder` belongs to the user alone; the database is `lifelog.db` in it.
    public init(folder: String, python: String = LifelogProcess.python, limit: TimeInterval = 5) { self.folder = folder; self.python = python; self.limit = limit }
    /// False too when somebody else could have changed the program.
    public var isInstalled: Bool { FileManager.default.isExecutableFile(atPath: python) && TrustedPath.isOurs(python) }

    static let bridge = """
    import json, os, secrets, sys
    os.umask(0o077)
    from lifelog.web import App, HttpError
    from lifelog.store import StoreError
    req = json.load(sys.stdin)
    token = secrets.token_urlsafe(32)
    app = App(req["db"], token, 1)
    head = {"Host": "127.0.0.1:1", "Authorization": "Bearer " + token, "Content-Type": "application/json", "Idempotency-Key": req["key"]}
    body = b"" if req["method"] == "GET" else json.dumps(req["body"]).encode()
    try:
        status, out = app.handle(req["method"], req["path"], head, body)
    except (HttpError, StoreError) as e:
        status, out = e.status, {"error": e.code}
    except ValueError:
        status, out = 400, {"error": "bad_request"}
    json.dump({"status": status, "out": out}, sys.stdout)
    """

    public func call(_ c: LifelogCall) async throws -> JSON {
        guard isInstalled, prepareFolder() else { throw LifelogError.unreachable }
        let request = JSON.object(["db": .string((folder as NSString).appendingPathComponent("lifelog.db")), "method": .string(c.method), "path": .string(c.path), "body": c.body, "key": .string(c.key)])
        let input = try JSONEncoder().encode(request), python = python, folder = folder, limit = limit
        let out: Data = try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: Result { try Self.run(python, folder, input, limit) }) }
        }
        guard let r = try? JSONDecoder().decode(JSON.self, from: out), let status = r["status"].number else { throw LifelogError.unreachable }
        guard status < 400 else { throw LifelogError.refused(code: r["out"]["error"].string ?? "unknown") }
        return r["out"]
    }

    /// Owner only, and a real folder: a link could point the log anywhere.
    private func prepareFolder() -> Bool {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var s = stat()
        guard lstat(folder, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, s.st_uid == getuid() else { return false }
        return s.st_mode & 0o077 == 0 || chmod(folder, 0o700) == 0
    }

    private static func run(_ python: String, _ folder: String, _ input: Data, _ limit: TimeInterval) throws -> Data {
        let p = Process(), into = Pipe(), from = Pipe()
        p.executableURL = URL(fileURLWithPath: python)
        // -I: no user packages, no PYTHON* variables, nothing from the working folder.
        p.arguments = ["-I", "-B", "-c", bridge]
        p.environment = ["PATH": "/usr/bin:/bin", "HOME": folder, "LANG": "en_US.UTF-8", "TZ": TimeZone.current.identifier]
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        p.standardInput = into; p.standardOutput = from; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw LifelogError.unreachable }
        let late = DispatchWorkItem { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: late)
        defer { late.cancel() }
        _ = fcntl(into.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? into.fileHandleForWriting.write(contentsOf: input)
        try? into.fileHandleForWriting.close()
        let out = (try? from.fileHandleForReading.readToEnd()) ?? Data()
        p.waitUntilExit()
        guard p.terminationReason == .exit, p.terminationStatus == 0 else { throw LifelogError.unreachable }
        return out
    }
}

/// lifelog's API with the user's time and zone. No rule about what may be logged is here: lifelog decides that.
public struct Lifelog: Sendable {
    let link: LifelogCalling, zone: TimeZone, now: @Sendable () -> Date
    public init(link: LifelogCalling, zone: TimeZone, now: @escaping @Sendable () -> Date) { self.link = link; self.zone = zone; self.now = now }

    private var when: [String: JSON] {
        let f = ISO8601DateFormatter(); f.timeZone = zone; f.formatOptions = [.withInternetDateTime]
        return ["now": .string(f.string(from: now()).replacingOccurrences(of: "Z", with: "+00:00")), "tz": .string(zone.identifier)]
    }
    private func post(_ path: String, _ body: [String: JSON]) async throws -> JSON { try await link.call(LifelogCall("POST", "/api/v1/" + path, body)) }

    /// Reads a sentence by rules. Stores nothing.
    public func read(_ text: String, spoken: Bool, prior: [JSON] = []) async throws -> JSON {
        try await post("extract", when.merging(["text": .string(text), "channel": .string(spoken ? "voice" : "typed"), "prior": .list(prior.map(Self.short))]) { a, _ in a })
    }
    /// What a correction needs of an entry: a request may be 16 KB.
    private static func short(_ e: JSON) -> JSON {
        .object(e.object.filter { ["id", "type", "date", "qty", "unit", "at", "part", "attrs", "approx", "status"].contains($0.key) && $0.value != .null })
    }
    /// A model's reading, checked by lifelog against the sentence. Stores nothing.
    public func normalise(_ text: String, _ candidate: [String: JSON]) async throws -> JSON {
        try await post("normalise", when.merging(["text": .string(text), "candidates": .list([.object(candidate)])]) { a, _ in a })
    }
    public func propose(_ drafts: [JSON], utterance: JSON = .null) async throws -> LogBatch {
        LogBatch(try await post("batches", when.merging(["drafts": .list(drafts), "utterance": utterance, "channel": .string("api")]) { a, _ in a }))
    }
    public func batch(_ id: String) async throws -> LogBatch { LogBatch(try await link.call(LifelogCall("GET", "/api/v1/batches/" + id))) }
    /// Those with a health entry that still waits for a click.
    public func waiting() async throws -> [LogBatch] { try await link.call(LifelogCall("GET", "/api/v1/batches"))["batches"].list.map(LogBatch.init) }
    public func commit(_ id: String, _ channel: LogApproval, only: [String], again: Bool = false) async throws -> LogBatch {
        LogBatch(try await post("batches/\(id)/commit", ["channel": .string(channel.rawValue), "entry_ids": .list(only.map(JSON.string)), "allow_duplicates": .bool(again)]))
    }
    /// What is logged for the last days, today included.
    public func entries(days: Int) async throws -> [LogEntry] {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "yyyy-MM-dd"
        return try await link.call(LifelogCall("GET", "/api/v1/entries?from=" + f.string(from: now().addingTimeInterval(-Double(days) * 86400))))["entries"].list.map(LogEntry.init)
    }
    public func undo(_ id: String) async throws { _ = try await post("batches/\(id)/undo", [:]) }
    public func remove(_ entry: String) async throws { _ = try await link.call(LifelogCall("DELETE", "/api/v1/entries/" + entry)) }
    public func correct(_ entry: String, _ changes: [String: JSON], _ channel: LogApproval) async throws -> LogBatch {
        LogBatch(try await post("entries/\(entry)/supersede", when.merging(["changes": .object(changes), "channel": .string(channel.rawValue)]) { a, _ in a }.filter { $0.key != "tz" }))
    }
    public func answer(_ query: JSON) async throws -> JSON { try await post("query", ["query": query])["result"] }
    /// The id it got, for undo.
    @discardableResult public func addRule(_ rule: JSON) async throws -> String? {
        let r = try await post("rules", ["rule": rule]); return r["id"].string ?? r["rule"]["id"].string
    }
    /// "retired" ends a rule and keeps what was logged for it; "active" brings it back.
    public func setRule(_ id: String, _ status: String) async throws { _ = try await post("rules/\(id)/status", ["status": .string(status)]) }
    public func rules() async throws -> [JSON] { try await link.call(LifelogCall("GET", "/api/v1/rules"))["rules"].list }
    public func counts() async throws -> JSON { try await link.call(LifelogCall("GET", "/api/status"))["counts"] }
}

/// How the user agreed. Health needs one of the last two. `statement`: nobody asked, because the user plainly said it; lifelog then takes
/// work, exercise, habits and errands and nothing else.
public enum LogApproval: String, Sendable { case statement, spokenYes = "voice_yes", typedYes = "typed_yes", click, terminal = "cli" }

public struct LogEntry: Equatable, Sendable {
    public let json: JSON
    public init(_ j: JSON) { json = j }
    public var id: String { json["id"].string ?? "" }
    public var type: String { json["type"].string ?? "" }
    public var date: String { json["date"].string ?? "" }
    public var isHealth: Bool { json["approval"].string == "PHYSICAL" || json["category"].string == "health" }
    /// Neither health nor about a relationship.
    public var isGeneral: Bool { json["category"].string == "general" }
    public var isLive: Bool { json["status"].string == "live" }
    public var isDraft: Bool { json["status"].string == "draft" }
}

public struct LogBatch: Equatable, Sendable {
    public let id: String, entries: [LogEntry], duplicates: Int, committed: Int
    public init(_ j: JSON) {
        id = j["id"].string ?? ""; entries = j["entries"].list.map(LogEntry.init)
        func n(_ k: String) -> Int { Int(j["result"][k].number ?? Double(j["result"][k].list.count)) }
        duplicates = n("duplicates"); committed = n("committed")
    }
    public var health: [LogEntry] { entries.filter { $0.isDraft && $0.isHealth } }
    public var general: [LogEntry] { entries.filter { $0.isDraft && !$0.isHealth } }
}
