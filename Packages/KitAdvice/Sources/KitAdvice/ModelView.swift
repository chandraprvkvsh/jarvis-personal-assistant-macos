import Foundation

public struct MemoryItem: Equatable, Sendable {
    public let id: Int
    public var text: String
    public init(id: Int, text: String) { self.id = id; self.text = text }
}

public enum ModelView {
    typealias D = RuleData.ModelView
    public static let privateCategories: Set<String> = D.PRIVATE
    public static let privateReason = D.PRIVATE_REASON

    public static func countLine(_ category: String, _ n: Int) -> String {
        "\(n) saved \(category) note\(n == 1 ? "" : "s") on file; the details stay private"
    }

    public static func plannerView(_ items: [MemoryItem], categories: [Int: String], consent: ConsentReader,
                                   audit: ModelVisibility? = nil) -> (items: [MemoryItem], lines: [String]) {
        let allowed = consent.effective()
        var counts: [String: Int] = [:]
        var rest: [MemoryItem] = []
        for m in items {
            let cat = categories[m.id] ?? "general"
            if privateCategories.contains(cat) && (allowed[cat] ?? false) {
                counts[cat, default: 0] += 1
                audit?.record("memory", String(m.id), cat, included: false, reason: privateReason)
            } else {
                rest.append(m)
            }
        }
        // consent.gate_memories(rest, categories): the placeholder for what consent withholds
        var shown: [MemoryItem] = []
        for m in rest {
            let cat = categories[m.id] ?? "general"
            if allowed[cat] ?? false {
                audit?.record("memory", String(m.id), cat, included: true)
                shown.append(m)
            } else {
                audit?.record("memory", String(m.id), cat, included: false, reason: "consent")
                shown.append(MemoryItem(id: m.id, text: ConsentCategories.placeholder))
            }
        }
        let lines = counts.keys.sorted(by: Py.less).map { countLine($0, counts[$0]!) }
        return (shown, lines)
    }
}

public enum TurnCap {
    typealias D = RuleData.ModelView
    /// A turn over this many UTF-8 bytes is refused (after the crisis check).
    public static let maxBytes = D.TURN_MAX_BYTES
    public static let tooLong = D.TURN_TOO_LONG

    public static func exceeds(_ text: String) -> Bool { text.utf8.count > maxBytes }

    /// nil when the turn is within the cap, else the fixed reply. The caller runs the crisis check FIRST.
    public static func refusal(for text: String) -> String? { exceeds(text) ? tooLong : nil }
}

public enum AdviceVoice {
    /// Spoken at once on an ADVISE voice turn (cached, no model); never shown, never part of what was said.
    public static let ackPhrase = RuleData.ModelView.ADVICE_ACK_PHRASE
}
