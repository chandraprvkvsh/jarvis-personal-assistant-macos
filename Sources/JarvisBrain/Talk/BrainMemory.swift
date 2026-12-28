import Foundation

public final class BrainMemory: @unchecked Sendable {
    public static let maxTurns = 12
    private let lock = NSLock()
    private var refs: [UUID: String] = [:], ids: [String: UUID] = [:]
    private var done: [(said: String, calls: [ToolCall])] = []
    public init() {}

    /// A task keeps its reference for as long as this process runs.
    public func ref(for id: UUID) -> String {
        lock.withLock {
            if let r = refs[id] { return r }
            let r = "t\(refs.count + 1)"; refs[id] = r; ids[r] = id; return r
        }
    }
    public func id(of ref: String) -> UUID? { lock.withLock { ids[ref] } }

    public func called(_ calls: [ToolCall], for said: String) { lock.withLock { done.append((said, calls)); if done.count > 40 { done.removeFirst() } } }

    public struct Line: Equatable, Sendable { public let owner: Bool, text: String
        public init(owner: Bool, text: String) { self.owner = owner; self.text = text } }

    public func messages(history: [Line]) -> [ToolMessage] {
        // Whole turns only, starting with the user.
        var turns: [(said: String, replies: [String])] = []
        for l in history { if l.owner { turns.append((l.text, [])) } else if !turns.isEmpty { turns[turns.count - 1].replies.append(l.text) } }
        let made = lock.withLock { done }
        var out: [ToolMessage] = [], n = 0
        for t in turns.suffix(Self.maxTurns) {
            out.append(.user(BrainPrompt.said(t.said)))
            let reply = BrainPrompt.clean(t.replies.joined(separator: " "), limit: 500)
            if let m = made.last(where: { $0.said == t.said }) {
                let calls = m.calls.map { c -> ToolCall in n += 1; return ToolCall(id: "h\(n)", name: c.name, arguments: c.arguments) }
                out.append(.calls(calls))
                for (i, c) in calls.enumerated() { out.append(.result(id: c.id, i == 0 ? "The app told the owner: " + (reply.isEmpty ? "(not repeated)" : reply) : "see above")) }
            } else if !reply.isEmpty { out.append(.assistant(reply)) }
        }
        return out
    }
}
