import Foundation
import JarvisCore
import JarvisSuite
import JarvisGuard
import JarvisScheduler
import JarvisTurn
import JarvisVoice
import Security

// jarvisd: local backend for Jarvis. Loopback only, token protected, same engine and memory as the Mac app.
let parsed: DaemonArgs
do { parsed = try DaemonArgs.parse(Array(CommandLine.arguments.dropFirst()), defaultDataDir: Runtime.defaultDataDir) }
catch { FileHandle.standardError.write(Data("\((error as? DaemonArgs.Refused)?.why ?? "\(error)")\n".utf8)); exit(2) }
if parsed.help { print("jarvisd [--port 8765] [--data-dir DIR] [--offline] [--speak] [--test-mode --clock \"2026-12-20 14:00\" --tz Asia/Kolkata]"); exit(0) }
let port = parsed.port, dataDir = parsed.dataDir, testMode = parsed.testMode, offline = parsed.offline, speak = parsed.speak
let tz = parsed.tz, clockStart = parsed.clockStart

if testMode { SuiteWiring.isolateTestRun(dataDir: dataDir) }
let runtime: Runtime
do {
    runtime = try Runtime(RuntimeOptions(dataDir: dataDir, testMode: testMode, offline: offline, startClock: clockStart, timeZone: tz),
                          sink: nil, speaker: (speak && !testMode) ? SpeechOut(engine: SystemVoice(voice: VoiceChoice.pick(VoiceChoice.installed(), saved: nil)?.id)) : nil)
} catch { FileHandle.standardError.write(Data("cannot open data: \(error)\n".utf8)); exit(1) }
TurnWiring.install(on: runtime, allowLaunch: !testMode, advisor: AdviceDesk.advisor(for: runtime))
if let w = runtime.hostWarning { FileHandle.standardError.write(Data("warning: \(w)\n".utf8)) }

var bytes = [UInt8](repeating: 0, count: 24)
guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
    FileHandle.standardError.write(Data("cannot generate a random token\n".utf8)); exit(1)
}
let token = bytes.map { String(format: "%02x", $0) }.joined()
let tokenPath = (dataDir as NSString).appendingPathComponent("web-token")
try? FileManager.default.createDirectory(atPath: dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

/// Compares in constant time so the token cannot be guessed byte by byte from response timing.
func sameToken(_ a: String, _ b: String) -> Bool {
    let x = Array(a.utf8), y = Array(b.utf8)
    guard x.count == y.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<x.count { diff |= x[i] ^ y[i] }
    return diff == 0
}

func authorised(_ r: HTTPRequest) -> Bool {
    let host = (r.headers["host"] ?? "").lowercased()
    guard host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else { return false }        // blocks DNS rebinding
    // The token travels only in a header for the API (never in a URL or a cookie, which leak to logs and other local services).
    return sameToken(r.headers["x-jr-token"] ?? "", token)
}

/// A reminder needs somebody to see it: a terminal, a voice, or a page that asked within the last 20 seconds. The page asks every 2 seconds, a
/// hidden one perhaps once a minute; the check every 15 seconds always falls into the 20 after a question.
final class Page: @unchecked Sendable {
    private let lock = NSLock(); private var last = -Double.infinity
    func asked() { lock.withLock { last = ProcessInfo.processInfo.systemUptime } }
    var isOpen: Bool { lock.withLock { ProcessInfo.processInfo.systemUptime - last < 20 } }
}
let page = Page()

let server = HTTPServer(port: port) { req in
    let host = (req.headers["host"] ?? "").lowercased()
    guard host == "127.0.0.1:\(port)" || host == "localhost:\(port)" else { return .text("forbidden host", status: 403) }
    if req.method == "GET" && req.path == "/" {
        guard sameToken(req.query["token"] ?? "", token) else { return .text("Open the URL printed by jarvisd, including its token.", status: 401) }
        return HTTPResponse.text(WebPage.html(token: token), status: 200, type: "text/html; charset=utf-8")
    }
    guard authorised(req) else { return .text("unauthorised", status: 401) }
    switch (req.method, req.path) {
    case ("GET", "/api/state"):
        page.asked(); runtime.maintainRole()
        guard await runtime.dataReadable() else { return .json(["error": Pipeline.unreadableLine], status: 503) }     // not an empty list
        let tasks = await runtime.taskSnapshot()
        let snap = runtime.nagSnapshot()
        let tail = Array(snap.nags.suffix(30))
        let firstId = snap.total - tail.count
        let nags = tail.enumerated().map { ["id": firstId + $0.offset, "title": $0.element.title, "level": $0.element.level, "line": $0.element.line] as [String: Any] }
        return .json(["tasks": tasks, "nags": nags, "scheduler": runtime.holdsScheduler || testMode, "memories": await runtime.memorySnapshot(), "model": runtime.usesModel, "test_mode": testMode])
    case ("POST", "/api/utter"):
        guard let o = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any], let text = o["text"] as? String else { return .json(["error": "text required"], status: 400) }
        guard text.count <= 1000 || SafetyRouter.blocks(text) || CrisisCue.matches(text) else { return .json(["error": "too long: 1000 characters at most; nothing was saved"], status: 400) }
        let r = await runtime.handle(text, speak: speak)
        return .json(["lines": r.lines, "kinds": r.outcomes.map { $0.kind.rawValue }, "source": r.source.rawValue])
    case ("POST", "/api/clock"), ("POST", "/api/tick"):
        guard testMode, let fc = runtime.fakeClock else { return .json(["error": "test mode only"], status: 403) }
        if req.path == "/api/clock", let o = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] {
            if let s = o["advance_seconds"] as? Double { fc.advance(seconds: s) }
            if let t = o["set"] as? String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = "yyyy-MM-dd HH:mm"; if let d = f.date(from: t) { fc.set(d) } }
            return .json(["ok": true])
        }
        let n = await runtime.tick()
        return .json(["nags": n.map { ["level": $0.level, "line": $0.line] as [String: Any] }])
    default: return .json(["error": "not found"], status: 404)
    }
}
do { try server.start() } catch { FileHandle.standardError.write(Data("cannot listen on 127.0.0.1:\(port): \(error) (is jarvisd already running? try --port 8766)\n".utf8)); exit(1) }
FileManager.default.createFile(atPath: tokenPath, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
let terminal = isatty(STDOUT_FILENO) == 1
if !testMode {
    runtime.overheard = { let s = SystemMonitor.approvalState(); return s.screenLocked != false || s.inCall == true }
    // Into a log file go no words of a reminder and no token.
    runtime.onNag = { n in print("[reminder L\(n.level)]" + (terminal ? " \(n.line)" : "")); fflush(stdout) }
    runtime.onProactive = { FileHandle.standardError.write(Data("warning: \($0)\n".utf8)) }
    runtime.reaches = { terminal || speak || page.isOpen }
    if !terminal && !speak { FileHandle.standardError.write(Data("note: reminders wait until the page or the Mac app is open\n".utf8)); runtime.startTimer(every: 15) }
    else if !runtime.startTimer(every: 15) { FileHandle.standardError.write(Data("note: the Mac app or another process is firing reminders; this one is a client and will take over if it stops\n".utf8)) }
}
print("Jarvis backend listening on http://127.0.0.1:\(port)/" + (terminal ? "?token=\(token)" : " (the token for ?token= is in \(tokenPath))"))
print("model: \(runtime.usesModel ? "local model" : "rules only")   data: \(dataDir)   Ctrl+C to stop")
fflush(stdout)
// Not in the signal handler itself, which may not take a lock.
let endings = [SIGINT, SIGTERM].map { s -> DispatchSourceSignal in
    signal(s, SIG_IGN)
    let d = DispatchSource.makeSignalSource(signal: s, queue: .global(qos: .userInitiated))
    d.setEventHandler { TurnWiring.endSearches(on: runtime); exit(0) }
    d.resume(); return d
}
dispatchMain()
