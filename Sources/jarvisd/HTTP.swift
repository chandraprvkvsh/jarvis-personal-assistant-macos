import Foundation
import Network

struct HTTPRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]
    var body: Data
}

struct HTTPResponse {
    var status: Int = 200
    var contentType = "application/json"
    var body: Data
    var extraHeaders: [String: String] = [:]
    static func json(_ obj: Any, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, body: (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data("{}".utf8))
    }
    static func text(_ s: String, status: Int, type: String = "text/plain; charset=utf-8") -> HTTPResponse {
        HTTPResponse(status: status, contentType: type, body: Data(s.utf8))
    }
}

/// A deliberately small HTTP/1.1 server bound to the loopback interface only.
final class HTTPServer: @unchecked Sendable {
    let port: UInt16
    let handler: @Sendable (HTTPRequest) async -> HTTPResponse
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "jarvisd.http")

    /// How long a client may take to send its whole request.
    private let readLimit: TimeInterval
    init(port: UInt16, readLimit: TimeInterval = 10, handler: @escaping @Sendable (HTTPRequest) async -> HTTPResponse) { self.port = port; self.readLimit = readLimit; self.handler = handler }

    func start() throws {
        let params = NWParameters.tcp
        // Bind to 127.0.0.1 itself, not "all interfaces with a filter": nothing else on the network can even connect.
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        let settled = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: NWError?
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: settled.signal()
            case .failed(let e), .waiting(let e): failure = e; settled.signal()
            default: break
            }
        }
        l.start(queue: queue)
        let timedOut = settled.wait(timeout: .now() + 5) == .timedOut
        l.stateUpdateHandler = nil
        if timedOut || failure != nil { l.cancel(); throw failure ?? NWError.posix(.ETIMEDOUT) }
        listener = l
    }

    func stop() { listener?.cancel() }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        let late = DispatchWorkItem { c.cancel() }
        queue.asyncAfter(deadline: .now() + readLimit, execute: late)
        read(c, buffer: Data(), late)
    }

    private func read(_ c: NWConnection, buffer: Data, _ late: DispatchWorkItem) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self else { late.cancel(); c.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > 1_000_000 { late.cancel(); c.cancel(); return }
            switch Self.parse(buf) {
            case .request(let req):
                late.cancel()       // the answer may take longer
                let h = self.handler
                Task {
                    let r = await h(req)
                    self.send(r, on: c)
                }
            case .bad:
                late.cancel()
                self.send(.text("bad request", status: 400), on: c)
            case .incomplete:
                if done || err != nil { late.cancel(); c.cancel() } else { self.read(c, buffer: buf, late) }
            }
        }
    }

    /// Returns a request once the headers and the full body (Content-Length) have arrived.
    enum Parsed { case incomplete, bad, request(HTTPRequest) }
    static let maxBody = 64 * 1024

    static func parse(_ buf: Data) -> Parsed {
        guard let sep = buf.range(of: Data("\r\n\r\n".utf8)), buf.distance(from: buf.startIndex, to: sep.lowerBound) <= 16 * 1024 else {
            return buf.count > 16 * 1024 ? .bad : .incomplete
        }
        let head = String(decoding: buf[buf.startIndex..<sep.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return .bad }
        var headers: [String: String] = [:]
        for l in lines { if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
        // A negative, huge or non-numeric length is refused before anything is allocated or sliced.
        guard let len = Int(headers["content-length"] ?? "0"), len >= 0, len <= maxBody else { return .bad }
        let body = buf[sep.upperBound...]
        guard body.count >= len else { return .incomplete }
        let target = String(first[1])
        guard target.hasPrefix("/") else { return .bad }          // "?" alone splits into nothing
        let parts = target.split(separator: "?", maxSplits: 1)
        var query: [String: String] = [:]
        if parts.count > 1 {
            for kv in parts[1].split(separator: "&") {
                let p = kv.split(separator: "=", maxSplits: 1)
                guard let key = p.first else { continue }          // "=" alone splits into nothing
                query[String(key)] = p.count > 1 ? String(p[1]).removingPercentEncoding ?? "" : ""
            }
        }
        return .request(HTTPRequest(method: String(first[0]), path: String(parts[0]), query: query, headers: headers, body: Data(body.prefix(len))))
    }

    static func reason(_ status: Int) -> String {
        [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 503: "Service Unavailable"][status] ?? (status < 400 ? "OK" : "Error")
    }
    private func send(_ r: HTTPResponse, on c: NWConnection) {
        var head = "HTTP/1.1 \(r.status) \(Self.reason(r.status))\r\nContent-Type: \(r.contentType)\r\nContent-Length: \(r.body.count)\r\nConnection: close\r\n"
        head += "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nContent-Security-Policy: default-src 'self' 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'\r\n"
        for (k, v) in r.extraHeaders { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        c.send(content: Data(head.utf8) + r.body, completion: .contentProcessed { _ in c.cancel() })
    }
}
