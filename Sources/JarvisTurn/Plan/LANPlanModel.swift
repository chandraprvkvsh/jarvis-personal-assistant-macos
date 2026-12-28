import Foundation
import JarvisLLM
import JarvisPlan
import KitAdvice

/// The user's model server as `PlanModel`: one short completion without thinking and without a `tools` key. Like `LANChatModel` it answers only
/// while its server is the live host that consent is bound to.
struct LANPlanModel: PlanModel {
    static let maxTokens = 700, timeout: TimeInterval = 10
    let transport: ChatTransport, live: LiveModelHost, hostID: String

    /// nil without a model, or with one whose address the URL policy refuses.
    static func connect(config: LLMConfig?, transport: ChatTransport? = nil) -> LANPlanModel? {
        let live = LiveModelHost(url: nil)
        guard let config, config.policyViolation == nil, let id = live.setFromURL(config.baseURL.absoluteString) else { return nil }
        return LANPlanModel(transport: transport ?? URLSessionTransport(config: config), live: live, hostID: id)
    }
    func reply(system: String, user: String) async throws -> String {
        guard live.current == hostID else { throw LLMError.transport("the model host changed") }
        let r = try await transport.send(ChatRequest(messages: [ChatTurn(role: "system", content: system), ChatTurn(role: "user", content: user)], maxTokens: Self.maxTokens, effort: "none", temperature: 0, timeout: Self.timeout))
        // A form that was cut off is no form.
        guard r.finishReason != "length" else { throw LLMError.badResponse }
        return r.content
    }
}
