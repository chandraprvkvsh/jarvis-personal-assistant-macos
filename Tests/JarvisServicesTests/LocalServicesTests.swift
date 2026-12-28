import Testing
import CryptoKit
import Foundation
@testable import JarvisServices

/// Stands in for the network: answers by path and keeps what was asked.
final class Stub: URLProtocol {
    nonisolated(unsafe) static var pages: [String: (Int, String)] = [:], seen: [(String, String, [String: String], String)] = []
    static let lock = NSLock()
    static let token = String(repeating: "5a", count: 32), nonce = "1798000000000." + String(repeating: "0", count: 32) + "." + String(repeating: "1", count: 64)
    /// How the listener answers the challenge. nil: it is no service of ours.
    nonisolated(unsafe) static var key: String? = token
    nonisolated(unsafe) static var port: Int?, swapped = false
    /// So many requests for a conversation that exists are refused.
    nonisolated(unsafe) static var busy = 0
    static func mac(_ key: String, _ parts: [String]) -> String {
        HMAC<SHA256>.authenticationCode(for: Data((["jarvis-door-1"] + parts).joined(separator: "\n").utf8), using: SymmetricKey(data: Data(key.utf8))).map { String(format: "%02x", $0) }.joined()
    }
    /// The words that reached the listener: every request but the challenge.
    static var told: [(String, String, [String: String], String)] { seen.filter { !$0.1.contains("/challenge?nonce=") } }
    private func challenge(_ u: URL) -> (Int, String)? {
        guard u.path.hasSuffix("/challenge"), !Self.pages.isEmpty, let key = Self.key, let mine = u.query?.dropFirst(6) else { return nil }
        let app = u.path.hasPrefix("/api") != Self.swapped ? "project-wellbeing-jarvis" : "momentum-jarvis"
        return (200, "{\"nonce\":\"\(Self.nonce)\",\"proof\":\"\(Self.mac(key, ["server", app, "\(Self.port ?? u.port!)", String(mine), Self.nonce]))\"}")
    }
    override class func canInit(with r: URLRequest) -> Bool { true }
    override class func canonicalRequest(for r: URLRequest) -> URLRequest { r }
    override func stopLoading() {}
    override func startLoading() {
        let u = request.url!
        var body = ""
        if let s = request.httpBodyStream { s.open(); var b = [UInt8](repeating: 0, count: 8192); let n = s.read(&b, maxLength: 8192); if n > 0 { body = String(decoding: b[0..<n], as: UTF8.self) }; s.close() }
        let page = Self.lock.withLock { () -> (Int, String)? in Self.seen.append((request.httpMethod ?? "", u.absoluteString, request.allHTTPHeaderFields ?? [:], body)); if body.contains("conversationId"), Self.busy > 0 { Self.busy -= 1; return (200, "data: {\"type\":\"error\",\"code\":\"conflict\"}\n\n") }; return Self.pages[u.path] ?? challenge(u) }
        guard let page else { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: u, statusCode: page.0, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(page.1.utf8)); client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct LocalServicesTests {
    let s: LocalServices, dir: URL
    static let up = ["/api/health": (200, #"{"status":"ok","app":"project-wellbeing-jarvis","modelOrigin":"http://10.1.2.3:8081"}"#), "/jarvis/v1/health": (200, #"{"status":"ok","app":"momentum-jarvis","modelOrigin":"http://10.1.2.3:8081"}"#)]
    init() throws {
        Stub.pages = Self.up; Stub.seen = []; Stub.key = Stub.token; Stub.port = nil; Stub.swapped = false
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("door-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = try Self.file(dir, "token", Stub.token)
        s = LocalServices(ServiceAddresses(tokens: [.wellbeing: f, .momentum: f]), stub: Stub.self)
    }
    private static func file(_ dir: URL, _ name: String, _ text: String, mode: Int = 0o600) throws -> URL {
        let f = dir.appendingPathComponent(name)
        try Data(text.utf8).write(to: f)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: f.path)
        return f
    }
    private func whole(_ stored: Bool = false) async throws -> String { var t = ""; for try await d in s.askWellbeing("Synthetic question?", useStored: stored) { t += d }; return t }

    @Test func onlyThisMacIsAnAddress() {
        for bad in ["http://10.0.0.5:8770", "https://127.0.0.1:8770", "http://127.0.0.1.evil.example:80", "http://me@127.0.0.1:8770", "http://127.0.0.1:8770/x", "http://127.0.0.1", "http://localhost:8770"] {
            #expect(ServiceAddresses.fromEnvironment(["JARVIS_WELLBEING_URL": bad]).wellbeing.absoluteString == "http://127.0.0.1:8770")
        }
        #expect(ServiceAddresses.fromEnvironment(["JARVIS_MOMENTUM_URL": "http://127.0.0.1:8764"]).momentum.port == 8764)
    }
    @Test func aPersonalQuestionNeverSearchesTheWebAndSharesNothingStored() async throws {
        Stub.pages["/api/chat"] = (200, "data: {\"type\":\"meta\"}\n\ndata: {\"type\":\"delta\",\"text\":\"Listen \"}\n\ndata: {\"type\":\"delta\",\"text\":\"first.\"}\n\ndata: {\"type\":\"done\"}\n\n")
        #expect(try await whole() == "Listen first.")
        let sent = try #require(Stub.seen.last), o = try #require(JSONSerialization.jsonObject(with: Data(sent.3.utf8)) as? [String: Any]), over = try #require(o["overrides"] as? [String: Bool])
        #expect(over == ["webSearch": false, "rag": false, "personalContext": false, "spoken": true])
        _ = try await whole(true)
        #expect(Stub.seen.last!.3.contains("\"personalContext\":true"))
    }
    @Test func aReplyGoesOnInTheConversationOfTheQuestion() async throws {
        let id = "0b8f7c52-3f0e-4c1e-9a53-0d5a4c1e7a11"
        Stub.pages["/api/chat"] = (200, "data: {\"type\":\"meta\",\"conversationId\":\"\(id)\"}\n\ndata: {\"type\":\"delta\",\"text\":\"Since when?\"}\n\ndata: {\"type\":\"done\"}\n\n")
        _ = try await whole(); #expect(!Stub.seen.last!.3.contains("conversationId"))
        for try await _ in s.askWellbeing("Synthetic reply", useStored: false, goOn: true) {}; #expect(Stub.seen.last!.3.contains(id))
        _ = try await whole(); #expect(!Stub.seen.last!.3.contains("conversationId"), "a new question begins a new one")
    }
    @Test func aConversationThatIsStillBusyIsWaitedForAndThenLeft() async throws {
        let id = "0b8f7c52-3f0e-4c1e-9a53-0d5a4c1e7a11"; defer { Stub.busy = 0 }
        Stub.pages["/api/chat"] = (200, "data: {\"type\":\"meta\",\"conversationId\":\"\(id)\"}\n\ndata: {\"type\":\"delta\",\"text\":\"Since when?\"}\n\ndata: {\"type\":\"done\"}\n\n")
        s.busyPause = 0.01; _ = try await whole()
        for (busy, stays) in [(3, true), (50, false)] {
            Stub.busy = busy; var got = ""
            for try await d in s.askWellbeing("Synthetic reply", useStored: false, goOn: true) { got += d }
            #expect(got == "Since when?" && Stub.seen.last!.3.contains("conversationId") == stays, "\(busy)")
        }
    }
    @Test func anAnswerThatBreaksOffIsNoAnswer() async {
        for page in ["data: {\"type\":\"delta\",\"text\":\"Half\"}\n\n", "data: {\"type\":\"error\",\"code\":\"x\"}\n\n", "data: not json\n\n"] {
            Stub.pages["/api/chat"] = (200, page)
            await #expect(throws: ServiceFailure.noAnswer) { _ = try await whole() }
        }
    }
    /// Every call that carries the user's words, against a listener that says the right name and cannot prove it.
    private func everyCall(_ s: LocalServices) async {
        await #expect(throws: ServiceFailure.notOurs) { for try await _ in s.askWellbeing("Synthetic secret?", useStored: true) {} }
        await #expect(throws: ServiceFailure.notOurs) { _ = try await s.recordWellbeing("Synthetic secret") }
        await #expect(throws: ServiceFailure.notOurs) { try await s.forgetWellbeing(UUID().uuidString) }
        await #expect(throws: ServiceFailure.notOurs) { _ = try await s.askMomentum("Synthetic secret?", useStored: true) }
        await #expect(throws: ServiceFailure.notOurs) { _ = try await s.recordMomentum("Synthetic secret", useStored: true) }
        await #expect(throws: ServiceFailure.notOurs) { _ = try await s.todayMomentum() }
        for k in ServiceKind.allCases { await #expect(throws: ServiceFailure.notOurs) { _ = try await s.health(k) } }
    }
    @Test func aListenerWithTheRightNameHearsNothing() async {
        let answers = ["{}", #"{"nonce":"x","proof":"y"}"#, "{\"nonce\":\"\(Stub.nonce)\",\"proof\":\"\(String(repeating: "0", count: 64))\"}", "not json"]
        for a in answers {
            for p in ["/api/challenge", "/jarvis/v1/challenge"] { Stub.pages[p] = (200, a) }
            await everyCall(s)
        }
        for p in ["/api/challenge", "/jarvis/v1/challenge"] { Stub.pages[p] = (404, "") }
        await everyCall(s)
        #expect(Stub.told.isEmpty)
        #expect(!Stub.seen.isEmpty && Stub.seen.allSatisfy { !"\($0)".contains("secret") && !"\($0)".contains(Stub.token) && $0.2["X-Jarvis-Proof"] == nil })
    }
    @Test func aWrongTokenAnotherPortOrTheOtherServiceIsNoProof() async {
        Stub.key = String(repeating: "00", count: 32); await everyCall(s)
        Stub.key = Stub.token; Stub.port = 9999; await everyCall(s)        // a relay to the real service on another port
        Stub.port = nil
        Stub.swapped = true; await everyCall(s)       // the other service of the user
        #expect(Stub.told.isEmpty)
    }
    @Test func withoutASafeTokenFileNothingIsAsked() async throws {
        let good = try Self.file(dir, "good", Stub.token), link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: good)
        for f in [dir.appendingPathComponent("absent"), try Self.file(dir, "open", Stub.token, mode: 0o644), try Self.file(dir, "group", Stub.token, mode: 0o640), try Self.file(dir, "short", "abc"), try Self.file(dir, "empty", ""), link, dir] {
            await everyCall(LocalServices(ServiceAddresses(tokens: [.wellbeing: f, .momentum: f]), stub: Stub.self))
        }
        #expect(Stub.seen.isEmpty)
    }
    @Test func eachRequestIsSignedOverItsPathAndBodyAndNeverCarriesTheToken() async throws {
        Stub.pages["/api/memories"] = (200, "{\"id\":\"\(UUID().uuidString)\"}")
        _ = try await s.recordWellbeing("Synthetic")
        let r = Stub.told.last!, body = SHA256.hash(data: Data(r.3.utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(r.2["X-Jarvis-Body"] == body && r.2["X-Jarvis-Nonce"] == Stub.nonce)
        #expect(r.2["X-Jarvis-Proof"] == Stub.mac(Stub.token, ["client", "project-wellbeing-jarvis", "8770", Stub.nonce, "POST", "/api/memories", body]))
        #expect(Stub.seen.count == 4 && Stub.seen.allSatisfy { !"\($0)".contains(Stub.token) })     // a proof before each of the two requests
    }
    @Test func nobodyThereIsNotRunning() async {
        Stub.pages = [:]
        await #expect(throws: ServiceFailure.notRunning) { _ = try await s.askMomentum("Synthetic?", useStored: false) }
    }
    /// Against the services of this Mac: JARVIS_LIVE_SERVICES=1. Asks for health only.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["JARVIS_LIVE_SERVICES"] == "1")) func theRealServicesProveThemselves() async throws {
        let real = LocalServices()
        for k in ServiceKind.allCases { #expect(try await !real.health(k).modelOrigin.isEmpty) }
    }
    @Test func momentumAnswersWithAFirstStep() async throws {
        Stub.pages["/jarvis/v1/ask"] = (200, #"{"status":"ok","answer":"Pick one.","first_step":"Open the plan."}"#)
        #expect(try await s.askMomentum("Synthetic?", useStored: false) == .text("Pick one.\nA first step: Open the plan."))
        let sent = Stub.seen.last!
        #expect(sent.2["X-Jarvis"] == "1" && sent.2["Origin"] == "http://127.0.0.1:8775" && sent.3.contains("\"use_stored\":false"))
        Stub.pages["/jarvis/v1/ask"] = (200, #"{"status":"crisis"}"#)
        #expect(try await s.askMomentum("Synthetic?", useStored: false) == .crisis)
    }
    @Test func goalsAreReadBackAndConfirmed() async throws {
        Stub.pages["/jarvis/v1/record"] = (200, #"{"status":"proposed","batch":"ab","items":[{"kind":"goal","title":"Write","asks":"Which date?"},{"kind":"task","title":"Outline","asks":""}],"can_confirm":true}"#)
        #expect(try await s.recordMomentum("Synthetic", useStored: false) == .found(GoalProposal(batch: "ab", items: [.init(kind: "goal", title: "Write", asks: "Which date?"), .init(kind: "task", title: "Outline")], canConfirm: true)))
        Stub.pages["/jarvis/v1/confirm"] = (200, #"{"status":"saved","count":1,"waiting":1}"#)
        let r = try await s.confirmMomentum("ab"); #expect(r?.saved == 1 && r?.waiting == 1)
        Stub.pages["/jarvis/v1/confirm"] = (200, #"{"status":"gone"}"#)
        #expect(try await s.confirmMomentum("ab") == nil)
    }
    @Test func theIdOfAnEntryIsCheckedBeforeItBecomesAPath() async {
        Stub.pages["/api/memories"] = (200, #"{"id":"../../conversations"}"#)
        await #expect(throws: ServiceFailure.noAnswer) { _ = try await s.recordWellbeing("Synthetic") }
        await #expect(throws: ServiceFailure.noAnswer) { try await s.forgetWellbeing("../x") }
    }
}
