import Foundation

public enum HistoryReplay {
    /// One stored chat message (the columns `_history` reads). `categories` is the raw JSON tag column (nil = untagged).
    public struct Message: Equatable, Sendable {
        public var id: Int, role: String, content: String, categories: String?
        public init(id: Int, role: String, content: String, categories: String?) { self.id = id; self.role = role; self.content = content; self.categories = categories }
    }

    /// One message_context row: which stored item a message was built from.
    public struct ContextRow: Equatable, Sendable {
        public var messageID: Int, category: String, included: Bool
        public init(messageID: Int, category: String, included: Bool) { self.messageID = messageID; self.category = category; self.included = included }
    }

    static let privateCategories: Set<String> = ["health", "relationship"]
    static let routerLabel = Rx("^\\((?:instant|unavailable)\\) ")

    /// `decode_cats`: the category tags of a stored message; an unreadable tag is the strictest category (unclassified).
    public static func decodeCats(_ raw: String?) -> [String] {
        guard let raw, !raw.isEmpty else { return [] }
        guard let v = try? JSON.parse(raw) else { return [ConsentCategories.unclassified] }
        if case let .array(a) = v { return a.map { $0.pyStr } }
        return [ConsentCategories.unclassified]
    }

    /// `private_counts`: message id -> {private category: count of INCLUDED items}, for the given messages only.
    public static func privateCounts(_ rows: [ContextRow], messageIDs: Set<Int>) -> [Int: [String: Int]] {
        var out: [Int: [String: Int]] = [:]
        for r in rows where r.included && messageIDs.contains(r.messageID) && privateCategories.contains(r.category) {
            out[r.messageID, default: [:]][r.category, default: 0] += 1
        }
        return out
    }

    /// `replay_line`: what the model sees instead of an earlier answer built from private items (counts only).
    public static func replayLine(_ counts: [String: Int]) -> String {
        let parts = counts.keys.sorted(by: Py.less).map { ModelView.countLine($0, counts[$0]!) }.joined(separator: "; ")
        return "[An earlier answer used private context: \(parts). Its text is not repeated here.]"
    }

    /// `_history`: the last `limit` user/assistant messages, oldest first, as the model may see them. `consent` is the effective
    /// consent right now (`ConsentStore.effective()`); a category missing from it is denied.
    public static func history(_ messages: [Message], context: [ContextRow], consent: [String: Bool], limit: Int = keepRecent) -> [(role: String, content: String)] {
        let kept = Array(messages.filter { $0.role == "user" || $0.role == "assistant" }.sorted { $0.id < $1.id }.suffix(max(limit, 0)))
        let priv = privateCounts(context, messageIDs: Set(kept.filter { $0.role == "assistant" }.map(\.id)))
        return kept.map { m in
            let denied = decodeCats(m.categories).contains { !(consent[$0] ?? false) }
            if denied { return (m.role, ConsentCategories.placeholder) }
            if let c = priv[m.id] { return (m.role, replayLine(c)) }
            return (m.role, routerLabel.sub(m.content, with: "", count: 1))
        }
    }

    public static let keepRecent = 14
}
