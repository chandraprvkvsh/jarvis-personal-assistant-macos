import Foundation
import KitCore
import Darwin

public struct SummaryItem: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    /// "task", "reminder", "appointment", "followup", "deadline", "info"
    public var kind: String
    public var due: Date?
    public init(id: String, title: String, kind: String, due: Date? = nil) {
        self.id = id; self.title = SummaryItem.cleanTitle(title); self.kind = kind; self.due = due
    }

    /// Titles come from another app and may be shown or quoted, so they are one short plain line: no control characters, at most 120 characters.
    public static func cleanTitle(_ t: String) -> String {
        let noControl = t.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || $0 == "\u{2028}" || $0 == "\u{2029}" ? " " : Character($0) }
        let one = String(noControl).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmed
        return String(one.prefix(120))
    }
}

/// Contract version 1: what a sibling tells the orchestrator. Counts and a few titles, never the whole database.
/// The data class is NOT in the payload: the reader derives it from which app answered.
public struct SuiteSummary: Codable, Equatable, Sendable {
    public static let schema = 1
    public var schema: Int
    public var app: SuiteApp
    public var generatedAt: Date
    public var headline: String
    public var counts: [String: Int]
    public var pendingProposals: Int
    public var items: [SummaryItem]
    public var dataClass: DataClass { app.dataClass }
    private enum CodingKeys: String, CodingKey { case schema, app, generatedAt, headline, counts, pendingProposals, items }

    public init(app: SuiteApp, generatedAt: Date, headline: String, counts: [String: Int] = [:], pendingProposals: Int = 0, items: [SummaryItem] = []) {
        self.schema = Self.schema; self.app = app; self.generatedAt = generatedAt
        self.headline = SummaryItem.cleanTitle(headline); self.counts = counts; self.pendingProposals = pendingProposals
        self.items = Array(items.prefix(20))
    }

    static func encoder() -> JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }
    static func decoder() -> JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
    public func json() throws -> String { String(decoding: try Self.encoder().encode(self), as: UTF8.self) }
    public static func parse(_ text: String) -> SuiteSummary? {
        guard text.utf8.count <= 100_000, let s = try? decoder().decode(SuiteSummary.self, from: Data(text.utf8)), s.schema == schema else { return nil }
        // Re-clean everything: a forged file must not smuggle control characters or an over-long list through.
        return SuiteSummary(app: s.app, generatedAt: s.generatedAt, headline: s.headline, counts: s.counts, pendingProposals: s.pendingProposals,
                            items: s.items.map { SummaryItem(id: String($0.id.prefix(64)), title: $0.title, kind: String($0.kind.prefix(20)), due: $0.due) })
    }
}

public struct UserUtterance: Sendable, Equatable {
    public let verbatim: String
    public init(verbatim: String) { self.verbatim = verbatim }
}

/// The commands every sibling understands.
public enum SuiteCommand {
    public static let hello = "hello"        // -> app, contract
    public static let summary = "summary"    // -> summary (SuiteSummary JSON)
    public static let ingest = "ingest"      // args: text, origin=user, requestId -> a PROPOSAL inside the sibling
    public static let open = "open"          // brings the app forward
}

/// Server side: wraps the socket so an app only supplies a few closures.
public final class SuiteService: @unchecked Sendable {
    public static let maxIngestPerMinute = 10
    public static let ingestReplyLimit = 200
    private let server: IPCServer
    private let lock = NSLock()
    private var recent: [(id: String, reply: String)] = []
    private var ingestTimes: [Date] = []

    public init(app: SuiteApp, path: String? = nil, now: @escaping @Sendable () -> Date = { Date() },
                isEnabled: @escaping @Sendable () -> Bool = { true },
                peerCheck: (@Sendable (pid_t) -> Bool)? = nil,
                summary: @escaping @Sendable () async -> SuiteSummary,
                ingest: @escaping @Sendable (String) async -> String,
                open: @escaping @Sendable () async -> Void) {
        let p = path ?? AppPaths.socketPath(app)
        // `self` is not available yet; the closure below captures a box that is wired right after init.
        let box = Box()
        server = IPCServer(path: p, peerCheck: peerCheck) { req in
            if req.cmd == SuiteCommand.hello { return IPCResponse(ok: true, data: ["app": app.rawValue, "contract": "\(SuiteSummary.schema)"]) }
            guard isEnabled() else { return .fail("disabled") }
            switch req.cmd {
            case SuiteCommand.summary:
                guard let j = try? await summary().json() else { return .fail("summary failed") }
                return IPCResponse(ok: true, data: ["summary": j])
            case SuiteCommand.ingest:
                guard req.args["origin"] == "user" else { return .fail("only the user's own words are accepted") }
                let text = (req.args["text"] ?? "").trimmed
                guard !text.isEmpty, text.count <= 2000 else { return .fail("text must be 1 to 2000 characters") }
                let rid = String((req.args["requestId"] ?? "").prefix(64))
                guard !rid.isEmpty else { return .fail("requestId is required") }
                guard let svc = box.service else { return .fail("not ready") }
                if let cached = svc.cachedReply(rid) { return IPCResponse(ok: true, data: ["reply": cached, "duplicate": "true"]) }
                guard svc.allowIngest(at: now()) else { return .fail("too many requests, try again in a minute") }
                let reply = String((await ingest(text)).prefix(SuiteService.ingestReplyLimit))
                svc.remember(rid, reply)
                return IPCResponse(ok: true, data: ["reply": reply])
            case SuiteCommand.open:
                await open(); return IPCResponse(ok: true)
            default:
                return .fail("unknown command")
            }
        }
        box.service = self
    }

    private final class Box: @unchecked Sendable { weak var service: SuiteService? }

    func cachedReply(_ id: String) -> String? { lock.lock(); defer { lock.unlock() }; return recent.first { $0.id == id }?.reply }
    func remember(_ id: String, _ reply: String) { lock.lock(); recent.append((id, reply)); if recent.count > 64 { recent.removeFirst() }; lock.unlock() }
    func allowIngest(at t: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        ingestTimes.removeAll { t.timeIntervalSince($0) > 60 }
        guard ingestTimes.count < Self.maxIngestPerMinute else { return false }
        ingestTimes.append(t); return true
    }

    public func start() throws { try server.start() }
    public func stop() { server.stop() }
}

/// A sibling's answer and where it came from.
public struct SiblingReading: Sendable, Equatable {
    public enum Source: Sendable, Equatable { case live, snapshot(ageSeconds: Int) }
    public var summary: SuiteSummary
    public var source: Source
    public init(summary: SuiteSummary, source: Source) { self.summary = summary; self.source = source }
}

/// Atomic, owner-only snapshot file: what a sibling last said, readable while the app is not running.
public enum SnapshotStore {
    public static let maxAgeSeconds: TimeInterval = 7 * 86_400
    public static let maxFutureSeconds: TimeInterval = 300

    public static func write(_ s: SuiteSummary, path: String? = nil) throws {
        let p = path ?? AppPaths.snapshotPath(s.app)
        try AppPaths.ensureDir((p as NSString).deletingLastPathComponent)
        let tmp = p + ".tmp.\(getpid())"
        try Data(try s.json().utf8).write(to: URL(fileURLWithPath: tmp), options: [])
        chmod(tmp, 0o600)
        guard rename(tmp, p) == 0 else { unlink(tmp); throw IPCError.socket("snapshot rename failed") }
    }

    /// Opens without following links, then checks the open file itself (no gap between check and read): a regular file,
    /// owned by this user, not writable by others, small. Rejects a time in the future or older than seven days.
    public static func read(app: SuiteApp, path: String? = nil, now: Date = Date()) -> SiblingReading? {
        let p = path ?? AppPaths.snapshotPath(app)
        let fd = open(p, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)       // O_NONBLOCK: a pipe planted at this path must not hang the reader
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(), (st.st_mode & 0o022) == 0, st.st_size <= 100_000 else { return nil }
        var data = Data(); var chunk = [UInt8](repeating: 0, count: 8192)
        while true { let n = Darwin.read(fd, &chunk, chunk.count); if n <= 0 { break }; data.append(chunk, count: n) }
        guard let s = SuiteSummary.parse(String(decoding: data, as: UTF8.self)), s.app == app else { return nil }
        let age = now.timeIntervalSince(s.generatedAt)
        guard age >= -maxFutureSeconds, age <= maxAgeSeconds else { return nil }
        return SiblingReading(summary: s, source: .snapshot(ageSeconds: max(0, Int(age))))
    }
}

public enum SiblingClient {
    /// Live answer when the app is running (and is the genuine program), else its last snapshot, else nil.
    public static func summary(of app: SuiteApp, socketPath: String? = nil, snapshotPath: String? = nil, now: Date = Date(),
                               verifyIdentity: Bool = true) -> SiblingReading? {
        let sp = socketPath ?? AppPaths.socketPath(app)
        if let r = try? IPCClient.send(path: sp, IPCRequest(cmd: SuiteCommand.summary), timeout: 2, expectedIdentifier: verifyIdentity ? app.codeIdentifier : nil),
           r.ok, let j = r.data["summary"], let s = SuiteSummary.parse(j), s.app == app {
            return SiblingReading(summary: s, source: .live)
        }
        return SnapshotStore.read(app: app, path: snapshotPath, now: now)
    }

    public static func ingest(_ words: UserUtterance, into app: SuiteApp, requestId: String = UUID().uuidString,
                              socketPath: String? = nil, verifyIdentity: Bool = true) -> String? {
        let sp = socketPath ?? AppPaths.socketPath(app)
        let req = IPCRequest(cmd: SuiteCommand.ingest, args: ["text": words.verbatim, "origin": "user", "requestId": requestId])
        guard let r = try? IPCClient.send(path: sp, req, timeout: 30, expectedIdentifier: verifyIdentity ? app.codeIdentifier : nil), r.ok else { return nil }
        return r.data["reply"]
    }

    public static func isRunning(_ app: SuiteApp, socketPath: String? = nil, verifyIdentity: Bool = true) -> Bool {
        let sp = socketPath ?? AppPaths.socketPath(app)
        return (try? IPCClient.send(path: sp, IPCRequest(cmd: SuiteCommand.hello), timeout: 1, expectedIdentifier: verifyIdentity ? app.codeIdentifier : nil))?.ok == true
    }
}
