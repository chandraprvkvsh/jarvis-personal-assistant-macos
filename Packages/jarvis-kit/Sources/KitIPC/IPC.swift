import Foundation
import Darwin
import KitCore

/// JSON-lines protocol over a Unix domain socket: one request per line, one response per line.
/// The socket lives in the app's owner-only folder and the server checks the peer's user id, so only this user's processes can talk to it.
public struct IPCRequest: Sendable, Equatable {
    public var cmd: String
    public var args: [String: String]
    public init(cmd: String, args: [String: String] = [:]) { self.cmd = cmd; self.args = args }
}

public struct IPCResponse: Sendable, Equatable {
    public var ok: Bool
    public var data: [String: String]
    public init(ok: Bool, data: [String: String] = [:]) { self.ok = ok; self.data = data }
    public static func fail(_ m: String) -> IPCResponse { IPCResponse(ok: false, data: ["error": m]) }
}

public enum IPCError: Error, Equatable { case socket(String) }

func makeSockaddr(for path: String) throws -> (sockaddr_un, socklen_t) {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw IPCError.socket("socket path too long (max 103 bytes)") }
    withUnsafeMutablePointer(to: &addr.sun_path) { p in
        p.withMemoryRebound(to: UInt8.self, capacity: bytes.count + 1) { q in
            for (i, b) in bytes.enumerated() { q[i] = b }
            q[bytes.count] = 0
        }
    }
    return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
}

public final class IPCServer: @unchecked Sendable {
    public typealias Handler = @Sendable (IPCRequest) async -> IPCResponse
    let path: String
    let handler: Handler
    private var listenFD: Int32 = -1
    private var running = false
    public static let maxRequestBytes = 1_000_000
    public static let maxConnections = 4
    /// A client that sends nothing for this long is dropped, so a slow one cannot hold a thread forever.
    public static let readTimeoutSeconds = 10
    /// A request line must be complete within this long of the connection (or of the previous request), however slowly the bytes trickle in.
    nonisolated(unsafe) public static var requestDeadlineSeconds: TimeInterval = 10
    private let peerCheck: (@Sendable (pid_t) -> Bool)?
    private let countLock = NSLock()
    private var active = 0

    /// `peerCheck`, when given, must approve the connecting process (for example by code identifier) or the connection is closed.
    public init(path: String, peerCheck: (@Sendable (pid_t) -> Bool)? = nil, handler: @escaping Handler) {
        self.path = path; self.handler = handler; self.peerCheck = peerCheck
    }

    public func start() throws {
        try AppPaths.ensureDir((path as NSString).deletingLastPathComponent)
        var st = stat()
        if lstat(path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFSOCK else { throw IPCError.socket("\(path) exists and is not a socket; refusing to remove it") }
            // A live server on this path is never displaced by a late starter; only a dead socket file is removed.
            let probe = socket(AF_UNIX, SOCK_STREAM, 0)
            if probe >= 0 {
                var (pa, pl) = try makeSockaddr(for: path)
                let live = withUnsafePointer(to: &pa) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { connect(probe, $0, pl) } } == 0
                close(probe)
                if live { throw IPCError.socket("another program is already serving \(path); refusing to replace it") }
            }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCError.socket("socket() failed") }
        var (addr, len) = try makeSockaddr(for: path)
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        guard rc == 0 else { close(fd); throw IPCError.socket("bind failed: \(String(cString: strerror(errno)))") }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else { close(fd); throw IPCError.socket("listen failed") }
        listenFD = fd; running = true
        Thread.detachNewThread { [weak self] in self?.acceptLoop() }
    }

    /// Test hook: behaves like a crashed process (listener gone, socket file left behind).
    func stopKeepingFileForTest() { running = false; if listenFD >= 0 { close(listenFD); listenFD = -1 } }

    public func stop() {
        running = false
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
        unlink(path)
    }

    private func acceptLoop() {
        while running {
            let c = accept(listenFD, nil, nil)
            if c < 0 { if !running { return }; continue }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(c, &uid, &gid) == 0, uid == geteuid() else { close(c); continue }
            if let check = peerCheck {
                guard let pid = CodeIdentity.peerPID(c), check(pid) else { close(c); continue }
            }
            countLock.lock()
            if active >= Self.maxConnections { countLock.unlock(); close(c); continue }
            active += 1; countLock.unlock()
            var one: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))   // a client that hangs up must not kill the app
            var tv = timeval(tv_sec: Self.readTimeoutSeconds, tv_usec: 0)
            setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            Thread.detachNewThread { [weak self] in
                self?.serve(c)
                self?.countLock.lock(); self?.active -= 1; self?.countLock.unlock()
            }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var deadline = Date().addingTimeInterval(Self.requestDeadlineSeconds)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return }
            buffer.append(chunk, count: n)
            if buffer.count > Self.maxRequestBytes { return }
            if !buffer.contains(10) && Date() > deadline { return }          // trickling client: drop it
            while let nl = buffer.firstIndex(of: 10) {
                deadline = Date().addingTimeInterval(Self.requestDeadlineSeconds)
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                var out = respond(to: line); out.append(10)
                _ = out.withUnsafeBytes { write(fd, $0.baseAddress, out.count) }
            }
        }
    }

    private func respond(to line: Data) -> Data {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let cmd = obj["cmd"] as? String else {
            return Self.encode(.fail("bad request"))
        }
        let args = (obj["args"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result = IPCResponse.fail("no answer")
        let h = handler
        Task { result = await h(IPCRequest(cmd: cmd, args: args)); sem.signal() }
        if sem.wait(timeout: .now() + 120) == .timedOut { return Self.encode(.fail("handler timed out")) }
        return Self.encode(result)
    }

    static func encode(_ r: IPCResponse) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["ok": r.ok, "data": r.data], options: [.sortedKeys])) ?? Data("{\"ok\":false}".utf8)
    }
}

public enum IPCClient {
    /// `expectedIdentifier`, when given, is the code-signing identifier the server process must carry; a squatter on the socket is refused.
    public static func send(path: String, _ req: IPCRequest, timeout: TimeInterval = 10, expectedIdentifier: String? = nil) throws -> IPCResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw IPCError.socket("socket() failed") }
        defer { close(fd) }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var (addr, len) = try makeSockaddr(for: path)
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { connect(fd, $0, len) } }
        guard rc == 0 else { throw IPCError.socket("connect failed: \(String(cString: strerror(errno)))") }
        if let id = expectedIdentifier {
            guard let pid = CodeIdentity.peerPID(fd), CodeIdentity.matches(pid: pid, identifier: id) else { throw IPCError.socket("the process on the socket is not \(id)") }
        }
        let body = try JSONSerialization.data(withJSONObject: ["cmd": req.cmd, "args": req.args], options: [.sortedKeys]) + Data([10])
        _ = body.withUnsafeBytes { write(fd, $0.baseAddress, body.count) }
        var buf = Data(); var chunk = [UInt8](repeating: 0, count: 4096)
        while !buf.contains(10) {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { throw IPCError.socket("no reply (timeout or closed)") }
            buf.append(chunk, count: n)
        }
        let line = buf.prefix(upTo: buf.firstIndex(of: 10)!)
        guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw IPCError.socket("bad reply") }
        let data = (obj["data"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
        return IPCResponse(ok: obj["ok"] as? Bool ?? false, data: data)
    }
}
