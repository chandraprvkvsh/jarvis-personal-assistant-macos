import Foundation
import JarvisCore

public struct ChatTurn: Equatable, Sendable {
    public var role: String        // system | user | assistant
    public var content: String
    public init(role: String, content: String) { self.role = role; self.content = content }
}

/// One chat completion. There is no field for tools: no caller can offer the model any.
public struct ChatRequest: Sendable {
    public var messages: [ChatTurn]
    public var maxTokens: Int
    public var effort: String?
    public var temperature: Double
    public var timeout: TimeInterval
    /// The reply must be one JSON object.
    public var json: Bool
    public init(messages: [ChatTurn], maxTokens: Int, effort: String?, temperature: Double, timeout: TimeInterval, json: Bool = false) {
        self.json = json
        self.messages = messages; self.maxTokens = maxTokens; self.effort = effort; self.temperature = temperature; self.timeout = timeout
    }
    init(system: String, user: String, maxTokens: Int, effort: String?, temperature: Double, timeout: TimeInterval) {
        self.init(messages: [ChatTurn(role: "system", content: system), ChatTurn(role: "user", content: user)], maxTokens: maxTokens, effort: effort,
                  temperature: temperature, timeout: timeout)
    }
    var system: String { messages.first { $0.role == "system" }?.content ?? "" }
    var user: String { messages.last { $0.role == "user" }?.content ?? "" }
}

public struct ChatResponse: Sendable {
    public var content: String
    public var reasoning: String
    public var finishReason: String?
}

public enum LLMError: Error, Equatable {
    case http(Int), transport(String), badResponse, emptyContent, timeout
}

public protocol ChatTransport: Sendable {
    func send(_ request: ChatRequest) async throws -> ChatResponse
}

/// Refuses every redirect: the request carries the key and the user's words, and only the configured host may have them.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

public struct URLSessionTransport: ChatTransport {
    let config: LLMConfig
    let session: URLSession
    public init(config: LLMConfig) {
        self.config = config
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = false
        c.connectionProxyDictionary = [:]       // a proxy in the system settings would read along
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }

    func urlRequest(_ r: ChatRequest, stream: Bool = false) throws -> URLRequest {
        var body: [String: Any] = [
            "model": config.model,
            "messages": r.messages.map { ["role": $0.role, "content": $0.content] },
            "max_tokens": r.maxTokens, "temperature": r.temperature,
        ]
        if let e = r.effort { body["reasoning_effort"] = e }
        if r.json { body["response_format"] = ["type": "json_object"] }
        if stream { body["stream"] = true }
        return try urlRequest(body: JSONSerialization.data(withJSONObject: body), timeout: r.timeout)
    }

    func urlRequest(body: Data, timeout: TimeInterval) throws -> URLRequest {
        // The last check before anything leaves, streamed or whole: whoever built this configuration, words go to this machine or the private network only.
        guard LLMConfig.isLocal(config.baseURL) else { throw LLMError.transport("the model endpoint is not on this machine or the private network") }
        var url = config.baseURL
        if !url.path.hasSuffix("/chat/completions") { url.appendPathComponent("chat/completions") }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body
        return req
    }

    static func response(_ data: Data) throws -> ChatResponse {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (obj["choices"] as? [[String: Any]])?.first,
              let msg = choice["message"] as? [String: Any] else { throw LLMError.badResponse }
        let content = (msg["content"] as? String) ?? ""
        let reasoning = (msg["reasoning"] as? String) ?? (msg["reasoning_content"] as? String) ?? ""
        return ChatResponse(content: content, reasoning: reasoning, finishReason: choice["finish_reason"] as? String)
    }

    public func send(_ r: ChatRequest) async throws -> ChatResponse {
        let req = try urlRequest(r)
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw LLMError.badResponse }
            guard http.statusCode == 200 else { throw LLMError.http(http.statusCode) }
            return try Self.response(data)
        } catch let e as LLMError { throw e }
        catch let e as URLError where e.code == .timedOut { throw LLMError.timeout }
        catch { throw LLMError.transport(Redact.scrub("\(error)", secret: config.apiKey)) }
    }
}

public enum Redact {
    public static func scrub(_ text: String, secret: String) -> String {
        var t = text
        if !secret.isEmpty { t = t.replacingOccurrences(of: secret, with: "[redacted]") }
        return t.replacingOccurrences(of: #"(?i)bearer\s+[A-Za-z0-9._\-]+"#, with: "Bearer [redacted]", options: .regularExpression)
            .replacingOccurrences(of: #"sk-[A-Za-z0-9_\-]{8,}"#, with: "sk-[redacted]", options: .regularExpression)
    }
}

public enum JSONExtract {
    /// First balanced {...} object in the text, ignoring braces inside strings; code fences are stripped first.
    public static func firstObject(in text: String) -> String? {
        let t = text.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        let chars = Array(t)
        guard let start = chars.firstIndex(of: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        for i in start..<chars.count {
            let c = chars[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            if c == "\"" { inString = true }
            else if c == "{" { depth += 1 }
            else if c == "}" { depth -= 1; if depth == 0 { return String(chars[start...i]) } }
        }
        return nil
    }
}

/// Calls the model with the reasoning-model workarounds: enough output budget, then one retry with more room.
public struct ChatClient: Sendable {
    let transport: ChatTransport
    let config: LLMConfig
    public init(transport: ChatTransport, config: LLMConfig) { self.transport = transport; self.config = config }

    public func complete(system: String, user: String, timeout: TimeInterval, temperature: Double = 0.2, maxTokens: Int? = nil) async throws -> String {
        let end = Date().addingTimeInterval(timeout)
        let first = ChatRequest(system: system, user: user, maxTokens: maxTokens ?? config.maxTokens, effort: config.effort, temperature: temperature, timeout: timeout)
        let r1 = try await transport.send(first)
        if !r1.content.trimmed.isEmpty { return r1.content }
        // Empty visible content: the budget was spent on reasoning. Retry once with double the room and low effort.
        var second = first
        second.maxTokens = min(first.maxTokens * 2, 4000)
        second.effort = (config.effort == "none") ? "none" : "low"
        // `timeout` is for both together.
        second.timeout = end.timeIntervalSinceNow
        guard second.timeout > 0.5 else { throw LLMError.timeout }
        let r2 = try await transport.send(second)
        guard !r2.content.trimmed.isEmpty else { throw LLMError.emptyContent }
        return r2.content
    }
}
