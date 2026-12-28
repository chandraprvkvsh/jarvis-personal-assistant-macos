import Foundation

public enum ServiceKind: String, Sendable, CaseIterable {
    case wellbeing, momentum
    public var name: String { self == .wellbeing ? "Wellbeing" : "Momentum" }
    /// Its name in the proofs of `DoorProof`.
    var app: String { self == .wellbeing ? "project-wellbeing-jarvis" : "momentum-jarvis" }
    var healthPath: String { self == .wellbeing ? "/api/health" : "/jarvis/v1/health" }
    var challengePath: String { self == .wellbeing ? "/api/challenge" : "/jarvis/v1/challenge" }
    /// Written by the installer of each service.
    var tokenFile: String { self == .wellbeing ? ".config/project-wellbeing-jarvis/jarvis.token" : ".config/momentum/jarvis.token" }
}

/// Where the services listen. Only 127.0.0.1 over plain HTTP is ever accepted: an address elsewhere would send the user's words off this Mac.
public struct ServiceAddresses: Sendable {
    public let wellbeing: URL, momentum: URL
    let tokens: [ServiceKind: URL]
    /// `tokens`: other token files than the user's, for tests.
    public init(wellbeing: URL? = nil, momentum: URL? = nil, tokens: [ServiceKind: URL] = [:]) {
        self.tokens = tokens
        self.wellbeing = Self.local(wellbeing) ?? URL(string: "http://127.0.0.1:8770")!
        self.momentum = Self.local(momentum) ?? URL(string: "http://127.0.0.1:8775")!
    }
    /// `JARVIS_WELLBEING_URL` and `JARVIS_MOMENTUM_URL` point a test run at instances with made-up data, `JARVIS_WELLBEING_TOKEN_FILE` and
    /// `JARVIS_MOMENTUM_TOKEN_FILE` at their tokens.
    public static func fromEnvironment(_ e: [String: String] = ProcessInfo.processInfo.environment) -> ServiceAddresses {
        .init(wellbeing: e["JARVIS_WELLBEING_URL"].flatMap(URL.init), momentum: e["JARVIS_MOMENTUM_URL"].flatMap(URL.init),
              tokens: [ServiceKind.wellbeing: "JARVIS_WELLBEING_TOKEN_FILE", .momentum: "JARVIS_MOMENTUM_TOKEN_FILE"].compactMapValues { e[$0].map { URL(fileURLWithPath: $0) } })
    }
    /// For a test run: only instances the script names itself, each with its own token, and never at the user's ports. nil: none.
    public static func forTests(_ e: [String: String] = ProcessInfo.processInfo.environment) -> ServiceAddresses? {
        func named(_ url: String, _ token: String) -> (URL, URL)? {
            guard let u = local(e[url].flatMap(URL.init)), u.port != 8770, u.port != 8775, let t = e[token], !t.isEmpty else { return nil }
            return (u, URL(fileURLWithPath: t))
        }
        let w = named("JARVIS_WELLBEING_URL", "JARVIS_WELLBEING_TOKEN_FILE"), m = named("JARVIS_MOMENTUM_URL", "JARVIS_MOMENTUM_TOKEN_FILE")
        guard w != nil || m != nil else { return nil }
        // Without a token nothing is sent, so the one that is not named cannot be reached.
        let none = URL(fileURLWithPath: "/dev/null")
        return .init(wellbeing: w?.0, momentum: m?.0, tokens: [.wellbeing: w?.1 ?? none, .momentum: m?.1 ?? none])
    }
    static func local(_ u: URL?) -> URL? {
        guard let u, u.scheme == "http", u.host == "127.0.0.1", let port = u.port, u.user == nil, u.path.isEmpty || u.path == "/" else { return nil }
        return URL(string: "http://127.0.0.1:\(port)")
    }
    func base(_ k: ServiceKind) -> URL { k == .wellbeing ? wellbeing : momentum }
    /// Read each time: a new token needs no restart of Jarvis.
    func proof(_ k: ServiceKind) -> DoorProof? {
        DoorProof(k, port: base(k).port ?? 0, file: tokens[k] ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(k.tokenFile))
    }
}

public enum ServiceFailure: Error, Equatable, Sendable {
    /// Nothing listens there.
    case notRunning
    /// Something answers that cannot prove to be the expected service, or there is no token to prove it with.
    case notOurs
    /// It runs and did not give a usable answer.
    case noAnswer
    /// It runs and does not know this request.
    case tooOld
}

/// The one way out of this target: nothing before the service has proved itself (`DoorProof`), no proxy, no redirect, no cookies, no cache, a size limit.
final class LocalDoor: Sendable {
    static let maxBytes = 512 * 1024
    let addresses: ServiceAddresses
    private let session: URLSession
    /// `stub`: tests answer in place of the network.
    init(_ a: ServiceAddresses, stub: AnyClass? = nil) {
        addresses = a
        let c = URLSessionConfiguration.ephemeral
        if let stub { c.protocolClasses = [stub] }
        c.connectionProxyDictionary = [:]; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCache = nil; c.waitsForConnectivity = false
        session = URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    /// Asks the service to prove itself, then signs one request for it. Nothing of the user is in the question.
    private func proved(_ k: ServiceKind, _ method: String, _ path: String, _ body: [String: Any]?, limit: TimeInterval) async throws -> URLRequest {
        guard let door = addresses.proof(k) else { throw ServiceFailure.notOurs }
        let mine = DoorProof.nonce(), o: [String: Any]
        do { o = try await read(request(k, "GET", k.challengePath + "?nonce=" + mine, limit: 5)) } catch ServiceFailure.noAnswer { throw ServiceFailure.notOurs } catch ServiceFailure.tooOld { throw ServiceFailure.notOurs }
        guard let theirs = o["nonce"] as? String, let proof = o["proof"] as? String, door.proves(proof, mine: mine, theirs: theirs) else { throw ServiceFailure.notOurs }
        var r = request(k, method, path, body, limit: limit)
        door.sign(&r, path: path, theirs: theirs)
        return r
    }
    private func request(_ k: ServiceKind, _ method: String, _ path: String, _ body: [String: Any]? = nil, limit: TimeInterval) -> URLRequest {
        let base = addresses.base(k)
        var r = URLRequest(url: URL(string: base.absoluteString + path)!, timeoutInterval: limit)
        r.httpMethod = method
        if k == .momentum { r.setValue("1", forHTTPHeaderField: "X-Jarvis"); r.setValue(base.absoluteString, forHTTPHeaderField: "Origin") }
        if let body { r.httpBody = try? JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return r
    }
    func json(_ k: ServiceKind, _ method: String, _ path: String, _ body: [String: Any]? = nil, limit: TimeInterval, most: Int = maxBytes) async throws -> [String: Any] {
        try await read(proved(k, method, path, body, limit: limit), most: most)
    }
    private func read(_ r: URLRequest, most: Int = maxBytes) async throws -> [String: Any] {
        do {
            let (d, resp) = try await session.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { throw ServiceFailure.tooOld }
            guard 200..<300 ~= code, d.count <= most else { throw ServiceFailure.noAnswer }
            if d.isEmpty { return [:] }
            guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw ServiceFailure.noAnswer }
            return o
        } catch { throw Self.failure(error) }
    }
    func lines(_ k: ServiceKind, _ method: String, _ path: String, _ body: [String: Any], limit: TimeInterval) async throws -> URLSession.AsyncBytes {
        do {
            let r = try await proved(k, method, path, body, limit: limit)
            let (b, resp) = try await session.bytes(for: r)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw ServiceFailure.noAnswer }
            return b
        } catch { throw Self.failure(error) }
    }
    static func failure(_ e: Error) -> Error {
        if e is ServiceFailure || e is CancellationError { return e }
        return (e as? URLError)?.code == .cannotConnectToHost ? ServiceFailure.notRunning : ServiceFailure.noAnswer
    }
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
}
