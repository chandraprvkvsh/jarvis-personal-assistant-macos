import Foundation
import JarvisLLM

public enum ToolMessage: Equatable, Sendable {
    case system(String), user(String), assistant(String), calls([ToolCall]), result(id: String, String)

    var json: [String: Any] {
        switch self {
        case .system(let t): return ["role": "system", "content": t]
        case .user(let t): return ["role": "user", "content": t]
        case .assistant(let t): return ["role": "assistant", "content": t]
        case .calls(let c): return ["role": "assistant", "content": "", "tool_calls": c.map { ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any] }]
        case .result(let id, let t): return ["role": "tool", "tool_call_id": id, "content": t]
        }
    }
}

/// How much the model thinks, chosen by code from the kind of turn.
public enum ToolEffort: String, Sendable { case none, low, high }

/// One request with the tool list. The only request in Jarvis that can offer the model any.
public struct ToolChatRequest: Sendable {
    public var messages: [ToolMessage], maxTokens: Int, effort: ToolEffort
    /// Seconds until the server sends anything, and until the end.
    public var first: TimeInterval, whole: TimeInterval
    /// Offered besides the fixed list, after it.
    public var more: [ToolSpec]
    /// false: a plain answer in words. The tool list is not sent.
    public var tools: Bool
    public init(messages: [ToolMessage], more: [ToolSpec] = [], maxTokens: Int = 400, effort: ToolEffort = .none, first: TimeInterval = 4, whole: TimeInterval = 15, tools: Bool = true) {
        self.messages = messages; self.more = more; self.maxTokens = maxTokens; self.effort = effort; self.first = first; self.whole = whole; self.tools = tools
    }
    func body(model: String) throws -> Data {
        var o: [String: Any] = ["model": model, "messages": messages.map(\.json), "stream": true, "temperature": tools ? 0 : 0.3, "max_tokens": maxTokens, "reasoning_effort": effort.rawValue]
        if tools { o["tools"] = ToolCatalog.json + ToolCatalog.json(more); o["tool_choice"] = "auto" }
        return try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])
    }
}

public enum ToolDelta: Equatable, Sendable {
    case text(String)
    /// Complete, at the end of the reply.
    case call(ToolCall)
    /// Nothing came for some seconds; put in by the caller, never by a server.
    case slow
    /// Always the last one.
    case finished(String?)
}

public protocol ToolModel: Sendable { func stream(_ r: ToolChatRequest) -> AsyncThrowingStream<ToolDelta, Error> }

/// The user's model server.
public struct ServerToolModel: ToolModel {
    let transport: URLSessionTransport, config: LLMConfig
    public init(config: LLMConfig) { self.config = config; transport = URLSessionTransport(config: config) }

    static func names(_ c: LLMConfig, _ effort: ToolEffort) -> [String] { (effort == .high ? c.thinkModel.map { [$0] } ?? [] : []) + [c.model] }
    /// How a server answers for a model it does not have.
    static func lacksModel(_ e: Error) -> Bool { [.http(400), .http(404)].contains(e as? LLMError) }

    public func stream(_ r: ToolChatRequest) -> AsyncThrowingStream<ToolDelta, Error> {
        AsyncThrowingStream { out in
            let work = Task {
                do {
                    let names = Self.names(config, r.effort)
                    var reader = ToolStreamReader()
                    for (i, name) in names.enumerated() {
                        do {
                            for try await e in transport.events(body: try r.body(model: name), first: r.first, whole: r.whole) {
                                for d in try reader.read(e) { out.yield(d) }
                                if reader.isDone { break }
                            }
                            break
                        } catch where Self.lacksModel(error) && i + 1 < names.count {}      // refused before a word was sent
                    }
                    guard reader.isDone else { throw LLMError.transport("the reply ended early") }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in work.cancel() }
        }
    }
}

/// Puts a streamed reply together. Tool calls arrive in pieces and may be mixed; they come out whole, in order, at the end. Thinking is dropped.
struct ToolStreamReader {
    static let maxArguments = 4000, maxCalls = 8
    private(set) var isDone = false
    private var parts: [Int: ToolCall] = [:]

    mutating func read(_ event: String) throws -> [ToolDelta] {
        guard !isDone else { return [] }
        guard let o = try? JSONSerialization.jsonObject(with: Data(event.utf8)) as? [String: Any], o["error"] == nil else { throw LLMError.badResponse }
        guard let choice = (o["choices"] as? [[String: Any]])?.first else { return [] }
        var out: [ToolDelta] = []
        let delta = choice["delta"] as? [String: Any]
        if let t = delta?["content"] as? String, !t.isEmpty { out.append(.text(t)) }
        for c in delta?["tool_calls"] as? [[String: Any]] ?? [] {
            let i = c["index"] as? Int ?? parts.count, f = c["function"] as? [String: Any]
            guard (0..<Self.maxCalls).contains(i) else { throw LLMError.badResponse }
            var p = parts[i] ?? ToolCall(id: "", name: "", arguments: "")
            if let id = c["id"] as? String, !id.isEmpty { p.id = id }
            if let n = f?["name"] as? String { p.name += n }
            if let a = f?["arguments"] as? String { p.arguments += a }
            guard p.arguments.utf8.count <= Self.maxArguments, p.name.utf8.count <= 64 else { throw LLMError.badResponse }
            parts[i] = p
        }
        if let why = choice["finish_reason"] as? String {
            isDone = true
            // Arguments that were cut off are no arguments.
            guard why != "length" || parts.isEmpty else { throw LLMError.badResponse }
            for (i, p) in parts.sorted(by: { $0.key < $1.key }) { out.append(.call(ToolCall(id: p.id.isEmpty ? "call_\(i)" : p.id, name: p.name, arguments: p.arguments))) }
            out.append(.finished(why))
        }
        return out
    }
}
