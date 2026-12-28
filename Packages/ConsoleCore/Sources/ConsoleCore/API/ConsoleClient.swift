import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    public var url: URL
    public var headers: [String: String]
    public var body: Data?
    public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method; self.url = url; self.headers = headers; self.body = body
    }
}

public struct HTTPResponse: Equatable, Sendable {
    public var status: Int
    public var headers: [String: String]     // lower-cased names; multiple Set-Cookie values joined with "\n"
    public var body: Data
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) { self.status = status; self.headers = headers; self.body = body }
}

public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> HTTPResponse
}

public enum ConsoleClientError: Error, Equatable, Sendable {
    case urlRefused(String)          // EndpointPolicy said no (reason code only)
    case notLoggedIn
    case http(Int, String)           // status + server's short message (never the request body)
    case decode(String)
    case transport(String)
}

public struct SessionCookies: Equatable, Sendable {
    public var session: String?
    public var csrf: String?
    public init(session: String? = nil, csrf: String? = nil) { self.session = session; self.csrf = csrf }

    var headerValue: String? {
        var parts: [String] = []
        if let session { parts.append("pa_session=\(session)") }
        if let csrf { parts.append("pa_csrf=\(csrf)") }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    mutating func absorb(setCookie: String?) {
        guard let setCookie else { return }
        if let v = Self.value(of: "pa_session", in: setCookie) { session = v }
        if let v = Self.value(of: "pa_csrf", in: setCookie) { csrf = v }
    }

    static func value(of name: String, in text: String) -> String? {
        let chars = Array(text)
        let key = Array(name + "=")
        var i = 0
        while i + key.count <= chars.count {
            let atBoundary = i == 0 || [" ", ",", "\n", ";"].contains(chars[i - 1])
            if atBoundary && Array(chars[i..<i + key.count]) == key {
                var j = i + key.count
                var v = ""
                while j < chars.count, chars[j].isASCII, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" || chars[j] == "-" {
                    v.append(chars[j]); j += 1
                }
                return (v.isEmpty || v.count > 256) ? nil : v
            }
            i += 1
        }
        return nil
    }
}

public final class ConsoleClient: @unchecked Sendable {   // mutable cookie state guarded by `lock`
    public let base: URL
    public let decision: EndpointDecision
    private let transport: HTTPTransport
    private let lock = NSLock()
    private var cookies: SessionCookies

    /// Throws `urlRefused` unless `policy` allows the base URL. Paths are appended by the client; the user never types a path.
    public init(baseURL: String, policy: EndpointPolicy, transport: HTTPTransport, cookies: SessionCookies = SessionCookies()) throws {
        let d = policy.check(baseURL)
        guard case .allow = d else {
            if case .deny(let why) = d { throw ConsoleClientError.urlRefused(why) }
            throw ConsoleClientError.urlRefused("invalid_url")
        }
        let trimmed = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        guard let u = URL(string: trimmed) else { throw ConsoleClientError.urlRefused("invalid_url") }
        base = u; decision = d; self.transport = transport; self.cookies = cookies
    }

    public var currentCookies: SessionCookies { lock.lock(); defer { lock.unlock() }; return cookies }

    /// Synchronous critical section (callable from async code without holding the lock across a suspension).
    private func withCookies(_ body: (inout SessionCookies) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&cookies)
    }
    public var origin: String {
        var o = "\(base.scheme ?? "http")://\(base.host ?? "")"
        if let p = base.port { o += ":\(p)" }
        return o
    }

    // MARK: login

    /// Exchange a one-time login token (from `pa open`-style token file, typed or pasted by the user) for a session.
    /// Returns the new session value so the caller can store it in the Keychain.
    @discardableResult
    public func login(oneTimeToken token: String) async throws -> String {
        guard token.count <= 128, token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw ConsoleClientError.http(401, "That login token does not look right.")
        }
        let r = try await raw("GET", "/auth?t=\(token)", body: nil, headers: ["Sec-Fetch-Site": "none"])
        guard r.status == 303 || r.status == 200 else { throw ConsoleClientError.http(r.status, "Login link invalid or expired.") }
        guard let s = currentCookies.session else { throw ConsoleClientError.notLoggedIn }
        _ = try? await raw("GET", "/", body: nil, headers: [:])   // sets pa_csrf
        return s
    }

    public func logout() async {
        _ = try? await raw("POST", "/api/v1/session/revoke", body: Data("{}".utf8), headers: [:])
        withCookies { $0 = SessionCookies() }
    }

    // MARK: API

    public func services() async throws -> [ServiceRow] { try await get("/api/v1/console/services") }
    public func start(_ id: String) async throws -> ServiceOpResult { try await post("/api/v1/console/services/\(try Self.pathID(id))/start", Data("{}".utf8)) }
    public func stop(_ id: String) async throws -> ServiceOpResult { try await post("/api/v1/console/services/\(try Self.pathID(id))/stop", Data("{}".utf8)) }
    public func overview() async throws -> Overview { try await get("/api/v1/console/overview") }
    public func adviceStatus() async throws -> AdviceStatus { try await get("/api/v1/advice/status") }
    public func models() async throws -> ModelsCheck { try await get("/api/v1/console/models") }
    public func messageContext(_ id: Int) async throws -> MessageContext { try await get("/api/v1/messages/\(id)/context") }

    public func quick(_ a: QuickAction) async throws -> QuickResult {
        let r = try await raw("POST", "/api/v1/console/quick/\(a.kind.rawValue)", body: try a.jsonBody(), headers: ["Content-Type": "application/json"])
        if let q = try? JSONDecoder().decode(QuickResult.self, from: r.body) { return q }
        throw ConsoleClientError.http(r.status, "The server's answer could not be read.")
    }

    // MARK: plumbing

    static func pathID(_ id: String) throws -> String {
        // Service ids: ^[a-z][a-z0-9_-]{0,31}$
        guard let f = id.first, f.isASCII, f.isLowercase, id.count <= 32,
              id.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "_" || $0 == "-") }) else {
            throw ConsoleClientError.http(404, "unknown service")
        }
        return id
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let r = try await raw("GET", path, body: nil, headers: [:])
        return try decode(r)
    }

    private func post<T: Decodable>(_ path: String, _ body: Data) async throws -> T {
        let r = try await raw("POST", path, body: body, headers: ["Content-Type": "application/json"])
        return try decode(r)
    }

    private func decode<T: Decodable>(_ r: HTTPResponse) throws -> T {
        guard (200..<300).contains(r.status) else {
            if r.status == 401 { throw ConsoleClientError.notLoggedIn }
            let detail = (try? JSONSerialization.jsonObject(with: r.body) as? [String: Any]).flatMap { $0["detail"] as? String ?? $0["error"] as? String }
            throw ConsoleClientError.http(r.status, String((detail ?? "HTTP \(r.status)").prefix(200)))
        }
        do { return try JSONDecoder().decode(T.self, from: r.body) } catch { throw ConsoleClientError.decode(String(describing: T.self)) }
    }

    private func raw(_ method: String, _ path: String, body: Data?, headers extra: [String: String]) async throws -> HTTPResponse {
        if let body, body.count > QuickCaps.maxBody { throw ConsoleClientError.http(413, "request body too large") }
        guard let url = URL(string: base.absoluteString + path) else { throw ConsoleClientError.urlRefused("invalid_url") }
        var h = extra
        let c = currentCookies
        if let cookie = c.headerValue { h["Cookie"] = cookie }
        if method != "GET" {
            h["Origin"] = origin
            if let csrf = c.csrf { h["X-CSRF-Token"] = csrf }
        }
        let resp: HTTPResponse
        do { resp = try await transport.send(HTTPRequest(method: method, url: url, headers: h, body: body)) }
        catch let e as ConsoleClientError { throw e }
        catch { throw ConsoleClientError.transport(Self.plainReason(error)) }
        withCookies { $0.absorb(setCookie: resp.headers["set-cookie"]) }
        return resp
    }

    /// A transport error in plain words, without URLs (a URL could carry a token in a query).
    static func plainReason(_ e: Error) -> String {
        let ns = e as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorTimedOut: return "did not answer in time"
            case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost: return "not running or not reachable"
            case NSURLErrorNotConnectedToInternet: return "no network (on macOS 15+, check Local Network permission)"
            default: return "network error \(ns.code)"
            }
        }
        return "network error"
    }
}

/// URLSession transport: ephemeral, no proxy, no cookie storage, no redirects, 15 s timeout.
public final class URLSessionTransport: NSObject, HTTPTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!

    public init(timeout: TimeInterval = 15) {
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.connectionProxyDictionary = [:]   // UNVERIFIED: an empty dictionary disables system proxies on macOS
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)   // never follow: /auth answers 303 and we only need its Set-Cookie
    }

    public func send(_ r: HTTPRequest) async throws -> HTTPResponse {
        var req = URLRequest(url: r.url)
        req.httpMethod = r.method
        req.httpBody = r.body
        for (k, v) in r.headers { req.setValue(v, forHTTPHeaderField: k) }
        let s = session!
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<HTTPResponse, Error>) in
            let task = s.dataTask(with: req) { data, response, error in
                if let error { c.resume(throwing: error); return }
                guard let http = response as? HTTPURLResponse else { c.resume(throwing: ConsoleClientError.transport("no HTTP response")); return }
                var headers: [String: String] = [:]
                for (k, v) in http.allHeaderFields {
                    guard let ks = k as? String, let vs = v as? String else { continue }
                    let key = ks.lowercased()
                    headers[key] = headers[key].map { $0 + "\n" + vs } ?? vs
                }
                c.resume(returning: HTTPResponse(status: http.statusCode, headers: headers, body: data ?? Data()))
            }
            task.resume()
        }
    }
}
