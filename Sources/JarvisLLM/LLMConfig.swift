import Foundation

/// Connection settings for the local OpenAI-compatible server. Secrets come from the environment or the
/// shared local-llm env file at run time and are never written into this repository.
public struct LLMConfig: Sendable {
    public var baseURL: URL
    public var apiKey: String
    public var model: String
    /// Asked instead of `model`, on the same server, only for an answer that is to be thought through. nil: there is none.
    public var thinkModel: String?
    public var maxTokens: Int
    public var effort: String?
    public var intentTimeout: TimeInterval = 6
    public var personaTimeout: TimeInterval = 45

    public init(baseURL: URL, apiKey: String, model: String, maxTokens: Int = 1500, effort: String? = "low", thinkModel: String? = nil) {
        self.thinkModel = thinkModel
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
    public static func load(environment: [String: String] = ProcessInfo.processInfo.environment,
                            envFile: String? = nil) -> LLMConfig? {
        var merged: [String: String] = [:]
        let path = ((envFile ?? environment["JARVIS_ENV_FILE"] ?? defaultEnvFile) as NSString).expandingTildeInPath
        if let text = try? String(contentsOfFile: path, encoding: .utf8) { merged = parseEnvFile(text) }
        for (k, v) in environment where k.hasPrefix("LOCAL_LLM_") && !v.isEmpty { merged[k] = v }
        guard let base = merged["LOCAL_LLM_BASE_URL"], let url = URL(string: base),
              let key = merged["LOCAL_LLM_API_KEY"], !key.isEmpty, let model = merged["LOCAL_LLM_MODEL"], !model.isEmpty else { return nil }
        let maxOut = Int(merged["LOCAL_LLM_MAX_OUTPUT"] ?? "") ?? 1500
        var effort = merged["LOCAL_LLM_REASONING_EFFORT"]?.lowercased()
        if effort == "" { effort = nil }
        return LLMConfig(baseURL: url, apiKey: key, model: model, maxTokens: min(max(maxOut, 256), 2000), effort: effort,
                         thinkModel: merged["LOCAL_LLM_THINK_MODEL"]?.nonEmpty)
    }

    /// The key, every request and the titles of stored tasks go to this endpoint, so it must be this machine or the private network.
    /// https does not change that: an encrypted line to somebody else's server still hands the words over.
    public var policyViolation: String? { hostWarning.map { "refusing the model endpoint: \($0)" } }

    /// This machine, or an address that only exists on a private network. Read from the text; no name is resolved.
    public static func isLocal(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, var h = url.host(percentEncoded: true)?.lowercased() else { return false }
        h = h.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" { return true }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, h, &v6) == 1 {
            let b = withUnsafeBytes(of: &v6) { Array($0) }
            return b == [UInt8](repeating: 0, count: 15) + [1] || b[0] & 0xFE == 0xFC
        }
        // Exactly four numbers: "10.0.0.1.example.com" is a name on the internet.
        let labels = h.split(separator: ".", omittingEmptySubsequences: false), n = labels.compactMap { l in l.count > 1 && l.hasPrefix("0") ? nil : UInt8(l) }
        if labels.count == 4, n.count == 4 { return n[0] == 127 || n[0] == 10 || (n[0] == 192 && n[1] == 168) || (n[0] == 172 && (16...31).contains(n[1])) }
        // Bonjour names are answered on the local link only.
        return labels.count >= 2 && labels.last == "local" && labels.allSatisfy { !$0.isEmpty }
    }

    /// Loads the configuration and applies the host policy. The reason is set when the model is configured but refused.
    /// Offline nothing is read. A test run never uses the user's model or key, not from the settings file and not from an inherited shell
    /// variable: it has a model only when the test names its own settings file in JARVIS_ENV_FILE (/dev/null to use variables alone).
    public static func loadChecked(testMode: Bool, offline: Bool = false, environment: [String: String] = ProcessInfo.processInfo.environment) -> (config: LLMConfig?, note: String?) {
        if offline || (testMode && (environment["JARVIS_ENV_FILE"] ?? "").isEmpty) { return (nil, nil) }
        guard let c = load(environment: environment) else { return (nil, nil) }
        if let v = c.policyViolation { return (nil, v) }
        return (c, nil)
    }

    /// Why this endpoint may not be used, or nil.
    public var hostWarning: String? {
        if Self.isLocal(baseURL) { return nil }
        if (baseURL.host ?? "").isEmpty { return "endpoint has no host" }
        return "endpoint host is not loopback or a private address"
    }
}

private extension String { var nonEmpty: String? { isEmpty ? nil : self } }
