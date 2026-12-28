import Foundation

public protocol ConsoleDataSource: Sendable {
    func overview() async throws -> Overview
    func quick(_ action: QuickAction) async throws -> QuickResult
    func adviceStatus() async throws -> AdviceStatus
    func messageContext(_ id: Int) async throws -> MessageContext
}

extension ConsoleClient: ConsoleDataSource {}

public struct UnavailableDataSource: ConsoleDataSource {
    public let reason: String
    public init(reason: String = "Not connected yet. Finish the Console connection step in setup.") { self.reason = reason }
    public func overview() async throws -> Overview { throw ConsoleClientError.transport(reason) }
    public func quick(_ action: QuickAction) async throws -> QuickResult { throw ConsoleClientError.transport(reason) }
    public func adviceStatus() async throws -> AdviceStatus { throw ConsoleClientError.transport(reason) }
    public func messageContext(_ id: Int) async throws -> MessageContext { throw ConsoleClientError.transport(reason) }
}

public enum TurnSource: String, Sendable { case typed, voice }

public struct AssistantReply: Equatable, Sendable {
    public var text: String
    public var messageID: Int?          // set when the server recorded what it used ("What I used" is then available)
    public var crisis: CrisisCard?      // the backend's own crisis gate fired
    public var proposals: [ProposedAction]
    /// The backend found something in a reply it was already handing over that must not be said (see `ReplyRelease`).
    public var blocked: Bool
    public init(text: String, messageID: Int? = nil, crisis: CrisisCard? = nil, proposals: [ProposedAction] = [], blocked: Bool = false) {
        self.text = text; self.messageID = messageID; self.crisis = crisis; self.proposals = proposals; self.blocked = blocked
    }
}

public protocol AssistantBackend: Sendable {
    /// `history` contains only turns allowed into a model context (approval read-backs and codes are filtered out by the caller).
    func reply(to text: String, source: TurnSource, history: [ConversationTurn]) async throws -> AssistantReply
    /// The same, and a model-written reply may be handed over sentence by sentence through `release` while it is written; the returned
    /// text is then only what is left to say. Never for health, relationship or proposal turns. The default hands over nothing.
    func reply(to text: String, source: TurnSource, history: [ConversationTurn], release: ReplyRelease) async throws -> AssistantReply
    /// Execute an approved proposal. `argsDigest` must still match the stored action (re-checked by the executor).
    func approve(approvalID: String, argsDigest: String) async throws -> String
    /// Throw an `ApprovalGone` error when it no longer exists. After any other error the card stays: it may still be waiting.
    func reject(approvalID: String) async throws
}

/// Marks an error that means "this approval is not waiting any more, and nothing of it ran" (it expired, or was withdrawn).
public protocol ApprovalGone: Error {}

public struct ApprovalAlreadyGone: ApprovalGone, Equatable {
    public init?(status: Int, body: Data) {
        struct Answer: Decodable { let detail: String }
        guard let why = (try? JSONDecoder().decode(Answer.self, from: body))?.detail else { return nil }
        switch (status, why) {
        case (409, "action is expired"), (409, "action is rejected"), (404, "no such action"): return
        default: return nil
        }
    }
}

public extension AssistantBackend {
    func reply(to text: String, source: TurnSource, history: [ConversationTurn], release: ReplyRelease) async throws -> AssistantReply {
        try await reply(to: text, source: source, history: history)
    }
}

public struct ConversationTurn: Identifiable, Equatable, Sendable {
    public enum Role: String, Sendable { case owner, jarvis, system }
    public let id: UUID
    public var role: Role
    public var text: String
    public var at: Date
    public var messageID: Int?
    /// "What I used" once loaded (ids and categories only).
    public var context: MessageContext?
    /// True for approval read-backs, crisis notices and anything that must never be sent to a model.
    public var excludedFromModel: Bool

    public init(role: Role, text: String, at: Date, messageID: Int? = nil, excludedFromModel: Bool = false, id: UUID = UUID()) {
        self.id = id; self.role = role; self.text = text; self.at = at; self.messageID = messageID; self.excludedFromModel = excludedFromModel
    }
}

/// An approval waiting on screen (physical) and possibly by voice.
public struct PendingApproval: Identifiable, Equatable, Sendable {
    public var id: String { action.approvalID }
    public var action: ProposedAction
    public var voiceClass: VoiceClass
    public var readback: String?
    public var challengeID: String?
}
