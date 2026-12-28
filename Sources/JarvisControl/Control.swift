import Foundation
import Darwin

/// JSON-lines protocol over a Unix domain socket. One request per line, one response per line.
public struct ControlRequest: Sendable {
    public var cmd: String
    public var args: [String: String]
    public init(cmd: String, args: [String: String] = [:]) { self.cmd = cmd; self.args = args }
}

public struct ControlResponse: Sendable {
    public var ok: Bool
    public var data: [String: String]
    public init(ok: Bool, data: [String: String] = [:]) { self.ok = ok; self.data = data }
    public static func fail(_ m: String) -> ControlResponse { ControlResponse(ok: false, data: ["error": m]) }
}

public enum ControlError: Error { case socket(String) }

func sockaddr(for path: String) throws -> (sockaddr_un, socklen_t) {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw ControlError.socket("socket path too long (max 103 bytes)") }
    withUnsafeMutablePointer(to: &addr.sun_path) { p in
        p.withMemoryRebound(to: UInt8.self, capacity: bytes.count + 1) { q in
            for (i, b) in bytes.enumerated() { q[i] = b }
            q[bytes.count] = 0
        }
    }
    return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
}

/// The whole of it, however many pieces the socket takes. False when the other side is gone.
func writeAll(_ fd: Int32, _ d: Data) -> Bool {
    d.withUnsafeBytes { p in
        var sent = 0
        while sent < p.count {
            let n = write(fd, p.baseAddress! + sent, p.count - sent)
            if n > 0 { sent += n } else if n < 0, errno == EINTR { continue } else { return false }
        }
        return true
    }
}

public final class ControlServer: @unchecked Sendable {
    public typealias Handler = @Sendable (ControlRequest) async -> ControlResponse
    /// How long a request may take before it is answered with a failure.
    public static let answerLimit: TimeInterval = 120
    let path: String
    let handler: Handler
    private var listenFD: Int32 = -1
    private var running = false

    public init(path: String, handler: @escaping Handler) { self.path = path; self.handler = handler }

    public func start() throws {
        var st = stat()
        if lstat(path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFSOCK else { throw ControlError.socket("\(path) exists and is not a socket; refusing to remove it") }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlError.socket("socket() failed") }
        var (addr, len) = try sockaddr(for: path)
        // No umask games: umask is process-wide and would corrupt the mode of files other threads create at the same moment.
        // The socket is chmod 0600 straight after bind; the peer uid check in the accept loop is the real guard.
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
        guard rc == 0 else { close(fd); throw ControlError.socket("bind failed: \(String(cString: strerror(errno)))") }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else { close(fd); throw ControlError.socket("listen failed") }
        listenFD = fd; running = true
        Thread.detachNewThread { [weak self] in self?.acceptLoop() }
    }

    public func stop() {
        running = false
        if listenFD >= 0 { close(listenFD); listenFD = -1 }
        unlink(path)
    }

    private func acceptLoop() {
        while running {
            let c = accept(listenFD, nil, nil)
            if c < 0 { if !running { return }; continue }
            // Only the same user may talk to the app.
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(c, &uid, &gid) == 0, uid == geteuid() else { close(c); continue }
            Thread.detachNewThread { [weak self] in self?.serve(c) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        // A client that gave up must not end the app with SIGPIPE when its answer is written.
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return }
            buffer.append(chunk, count: n)
            if buffer.count > 1_000_000 { return }
            while let nl = buffer.firstIndex(of: 10) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                let response = respond(to: line)
                var out = response; out.append(10)
                if !writeAll(fd, out) { return }
            }
        }
    }

    private func respond(to line: Data) -> Data {
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let cmd = obj["cmd"] as? String else {
            return Self.encode(.fail("bad request"))
        }
        let args = (obj["args"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result = ControlResponse.fail("no answer")
        let h = handler
        Task { result = await h(ControlRequest(cmd: cmd, args: args)); sem.signal() }
        if sem.wait(timeout: .now() + Self.answerLimit) == .timedOut { return Self.encode(.fail("handler timed out")) }
        return Self.encode(result)
    }

    static func encode(_ r: ControlResponse) -> Data {
        (try? JSONSerialization.data(withJSONObject: ["ok": r.ok, "data": r.data], options: [.sortedKeys])) ?? Data("{\"ok\":false}".utf8)
    }
}

public enum ControlClient {
    /// Longer than the server takes to give up, so that its own answer arrives and nobody repeats a request that went through.
    public static let patience = ControlServer.answerLimit + 10
    public static func send(path: String, _ req: ControlRequest, timeout: TimeInterval = patience) throws -> ControlResponse {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ControlError.socket("socket() failed") }
        defer { close(fd) }
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var (addr, len) = try sockaddr(for: path)
        let rc = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { connect(fd, $0, len) } }
        guard rc == 0 else { throw ControlError.socket("connect failed: \(String(cString: strerror(errno)))") }
        let body = try JSONSerialization.data(withJSONObject: ["cmd": req.cmd, "args": req.args], options: [.sortedKeys]) + Data([10])
        guard writeAll(fd, body) else { throw ControlError.socket("the request was not sent whole") }
        var buf = Data(); var chunk = [UInt8](repeating: 0, count: 4096)
        while !buf.contains(10) {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { throw ControlError.socket("no reply (timeout or closed)") }
            buf.append(chunk, count: n)
        }
        let line = buf.prefix(upTo: buf.firstIndex(of: 10)!)
        guard let obj = try JSONSerialization.jsonObject(with: line) as? [String: Any] else { throw ControlError.socket("bad reply") }
        let data = (obj["data"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
        return ControlResponse(ok: obj["ok"] as? Bool ?? false, data: data)
    }
}
