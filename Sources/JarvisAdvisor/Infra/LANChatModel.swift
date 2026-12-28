import Foundation
import KitAdvice
import JarvisLLM
import JarvisTrace

/// The user's model server as KitAdvice's `ChatModel`: one plain chat completion, never a `tools` key.
/// It answers only while its server is the live host that consent is bound to; a refused or moved host fails closed.
public struct LANChatModel: StreamingChatModel, ChoosesEffort {
    let config: LLMConfig
    private var thinks = true
    let transport: ChatTransport
    let live: LiveModelHost
    public let hostID: String
    let timeout: TimeInterval

    public static func connect(config: LLMConfig?, live: LiveModelHost, transport: ChatTransport? = nil, timeout: TimeInterval = 140) -> LANChatModel? {
        guard let config, config.policyViolation == nil, let id = live.setFromURL(config.baseURL.absoluteString) else { live.setFromURL(nil); return nil }
        return LANChatModel(config: config, transport: transport ?? URLSessionTransport(config: config), live: live, hostID: id, timeout: timeout)
    }

    public func withoutThinking() -> ChatModel { var m = self; m.thinks = false; return m }

    public func complete(_ messages: [ChatMessage]) async throws -> String { try await complete(messages, params: .advice) }

    public func complete(_ messages: [ChatMessage], params: ChatParams) async throws -> String {
        var request = request(messages, params, timeout: timeout)
        if let text = try await send(request) { return text }
        request.maxTokens = roomier(params)
        guard let text = try await send(request, last: true) else { throw LLMError.emptyContent }
        return text
    }

    private func request(_ messages: [ChatMessage], _ params: ChatParams, timeout: TimeInterval) -> ChatRequest {
        ChatRequest(messages: messages.map { ChatTurn(role: $0.role, content: $0.content) }, maxTokens: params.maxTokens, effort: config.effort == "none" || !thinks ? "none" : "low",
                    temperature: params.temperature, timeout: timeout)
    }
    /// Nothing visible: the budget went into thinking. Once more, with room (the same rule as `ChatClient`).
    private func roomier(_ params: ChatParams) -> Int { min(max(config.maxTokens, params.maxTokens) * 2, 4000) }

    /// The same request with the reply as it is written. nil when the transport cannot stream.
    public func stream(_ messages: [ChatMessage], params: ChatParams, firstWithin: Double) -> AsyncThrowingStream<String, Error>? {
        guard let transport = transport as? StreamingTransport else { return nil }
        let first = request(messages, params, timeout: min(timeout, firstWithin))
        return AsyncThrowingStream { out in
            let work = Task {
                do {
                    var request = first
                    for last in [false, true] {
                        guard live.current == hostID else { throw LLMError.transport("the model host changed") }
                        TurnTrace.mark(.modelAsked)
                        var visible = false, ended = false, reason: String?
                        for try await d in transport.stream(request) {
                            guard live.current == hostID else { throw LLMError.transport("the model host changed") }
                            switch d {
                            case .finished(let why): ended = true; reason = why
                            case .text(let t):
                                if !visible, t.allSatisfy(\.isWhitespace) { continue }
                                visible = true; TurnTrace.mark(.firstText); out.yield(t)
                            }
                        }
                        guard ended else { throw LLMError.transport("the reply ended early") }
                        if reason == "length", visible || last { throw ChatTruncated() }
                        if visible { out.finish(); return }
                        request.maxTokens = roomier(params)
                    }
                    throw LLMError.emptyContent
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in work.cancel() }
        }
    }

    /// nil when the reply has no visible text and may be asked for again. Text cut at the cap is never returned.
    private func send(_ request: ChatRequest, last: Bool = false) async throws -> String? {
        guard live.current == hostID else { throw LLMError.transport("the model host changed") }
        TurnTrace.mark(.modelAsked)
        let r = try await transport.send(request)
        TurnTrace.mark(.firstText)
        let empty = r.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if r.finishReason == "length", !empty || last { throw ChatTruncated() }
        return empty ? nil : r.content
    }
}
