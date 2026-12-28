import Foundation
import KitCore

/// Connection settings for an OpenAI-compatible server. Secrets come from the environment or the shared
/// local-llm env file at run time and are never written into a repository.
public struct LLMConfig: Sendable {
    public var baseURL: URL
    public var apiKey: String
    public var model: String
    public var maxTokens: Int
    public var effort: String?

    public init(baseURL: URL, apiKey: String, model: String, maxTokens: Int = 1500, effort: String? = "low") {
        self.baseURL = baseURL; self.apiKey = apiKey; self.model = model; self.maxTokens = maxTokens; self.effort = effort
    }

    public static let defaultEnvFile = "~/.config/local-llm/local-llm.env"

    public static func parseEnvFile(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for raw in text.split(whereSeparator: \.isNewline) {
            var l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            if l.hasPrefix("export ") { l = String(l.dropFirst(7)) }
            guard let eq = l.firstIndex(of: "=") else { continue }
            let k = String(l[..<eq]).trimmingCharacters(in: .whitespaces)
            var v = String(l[l.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if v.count >= 2, (v.hasPrefix("\"") && v.hasSuffix("\"")) || (v.hasPrefix("'") && v.hasSuffix("'")) { v = String(v.dropFirst().dropLast()) }
            out[k] = v
        }
        return out
    }

    /// Process environment wins; the env file fills the gaps (a Finder-launched app has no shell variables).
    /// `envFileVariable` names the variable that can point at another file (each app has its own, e.g. VITALIS_ENV_FILE).
    public static func load(environment: [String: String] = ProcessInfo.processInfo.environment,
                            envFile: String? = nil, envFileVariable: String = "JARVIS_ENV_FILE") -> LLMConfig? {
        var merged: [String: String] = [:]
        let path = ((envFile ?? environment[envFileVariable] ?? defaultEnvFile) as NSString).expandingTildeInPath
        if let text = try? String(contentsOfFile: path, encoding: .utf8) { merged = parseEnvFile(text) }
        for (k, v) in environment where k.hasPrefix("LOCAL_LLM_") && !v.isEmpty { merged[k] = v }
        guard let base = merged["LOCAL_LLM_BASE_URL"], let url = URL(string: base),
              let key = merged["LOCAL_LLM_API_KEY"], !key.isEmpty, let model = merged["LOCAL_LLM_MODEL"], !model.isEmpty else { return nil }
        let maxOut = Int(merged["LOCAL_LLM_MAX_OUTPUT"] ?? "") ?? 1500
        var effort = merged["LOCAL_LLM_REASONING_EFFORT"]?.lowercased()
        if effort == "" { effort = nil }
        return LLMConfig(baseURL: url, apiKey: key, model: model, maxTokens: min(max(maxOut, 256), 4000), effort: effort)
    }

    /// The key and every request go to this endpoint, so a non-private host must use https.
    public var policyViolation: String? {
        guard let w = hostWarning else { return nil }
        return baseURL.scheme?.lowercased() == "https" ? nil : "refusing the model endpoint: \(w) and it is not https"
    }

    /// Loads the configuration and applies the host policy. The note is set when the model is configured but refused.
    public static func loadChecked(environment: [String: String] = ProcessInfo.processInfo.environment,
                                   envFile: String? = nil, envFileVariable: String = "JARVIS_ENV_FILE") -> (config: LLMConfig?, note: String?) {
        guard let c = load(environment: environment, envFile: envFile, envFileVariable: envFileVariable) else { return (nil, nil) }
        if let v = c.policyViolation { return (nil, v) }
        return (c, c.hostWarning)
    }

    /// A note when the endpoint is not on this machine or a private network.
    public var hostWarning: String? {
        guard let h = baseURL.host?.lowercased() else { return "endpoint has no host" }
        if h == "localhost" || h == "127.0.0.1" || h == "::1" || h.hasSuffix(".local") { return nil }
        let parts = h.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            if parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 172 && (16...31).contains(parts[1])) || parts[0] == 127 { return nil }
        }
        return "endpoint host is not loopback or a private address"
    }
}

public struct ChatRequest: Sendable {
    public var system: String
    public var user: String
    public var maxTokens: Int
    public var effort: String?
    public var temperature: Double
    public var timeout: TimeInterval
    public init(system: String, user: String, maxTokens: Int, effort: String?, temperature: Double, timeout: TimeInterval) {
        self.system = system; self.user = user; self.maxTokens = maxTokens; self.effort = effort; self.temperature = temperature; self.timeout = timeout
    }
}

public struct ChatResponse: Sendable {
    public var content: String
    public var reasoning: String
    public var finishReason: String?
    public init(content: String, reasoning: String = "", finishReason: String? = nil) {
        self.content = content; self.reasoning = reasoning; self.finishReason = finishReason
    }
}

public enum LLMError: Error, Equatable {
    case http(Int), transport(String), badResponse, emptyContent, timeout
}

public protocol ChatTransport: Sendable {
    func send(_ request: ChatRequest) async throws -> ChatResponse
}

public struct URLSessionTransport: ChatTransport {
    let config: LLMConfig
    let session: URLSession
    public init(config: LLMConfig) {
        self.config = config
        let c = URLSessionConfiguration.ephemeral
        c.waitsForConnectivity = false
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c)
    }

    public func send(_ r: ChatRequest) async throws -> ChatResponse {
        var url = config.baseURL
        if !url.path.hasSuffix("/chat/completions") { url.appendPathComponent("chat/completions") }
        var req = URLRequest(url: url, timeoutInterval: r.timeout)
        req.httpMethod = "POST"
        req.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": config.model,
            "messages": [["role": "system", "content": r.system], ["role": "user", "content": r.user]],
            "max_tokens": r.maxTokens, "temperature": r.temperature,
        ]
        if let e = r.effort { body["reasoning_effort"] = e }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { throw LLMError.badResponse }
            guard http.statusCode == 200 else { throw LLMError.http(http.statusCode) }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choice = (obj["choices"] as? [[String: Any]])?.first,
                  let msg = choice["message"] as? [String: Any] else { throw LLMError.badResponse }
            let content = (msg["content"] as? String) ?? ""
            let reasoning = (msg["reasoning"] as? String) ?? (msg["reasoning_content"] as? String) ?? ""
            return ChatResponse(content: content, reasoning: reasoning, finishReason: choice["finish_reason"] as? String)
        } catch let e as LLMError { throw e }
        catch let e as URLError where e.code == .timedOut { throw LLMError.timeout }
        catch { throw LLMError.transport(Redact.scrub("\(error)", secret: config.apiKey)) }
    }
}

/// Calls the model with the reasoning-model workarounds: enough output budget, then one retry with more room.
public struct ChatClient: Sendable {
    let transport: ChatTransport
    let config: LLMConfig
    public init(transport: ChatTransport, config: LLMConfig) { self.transport = transport; self.config = config }

    public func complete(system: String, user: String, timeout: TimeInterval = 45, temperature: Double = 0.2) async throws -> String {
        let first = ChatRequest(system: system, user: user, maxTokens: config.maxTokens, effort: config.effort, temperature: temperature, timeout: timeout)
        let r1 = try await transport.send(first)
        if !r1.content.trimmed.isEmpty { return r1.content }
        // Empty visible content: the budget was spent on reasoning. Retry once with double the room and low effort.
        var second = first
        second.maxTokens = min(first.maxTokens * 2, 6000)
        second.effort = (config.effort == "none") ? "none" : "low"
        let r2 = try await transport.send(second)
        guard !r2.content.trimmed.isEmpty else { throw LLMError.emptyContent }
        return r2.content
    }

    /// Asks for one JSON object and returns it parsed. The model proposes; the caller validates every field.
    public func completeJSON(system: String, user: String, timeout: TimeInterval = 45) async throws -> [String: Any] {
        let text = try await complete(system: system, user: user, timeout: timeout, temperature: 0.1)
        guard let raw = JSONExtract.firstObject(in: text), let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LLMError.badResponse }
        return obj
    }
}
