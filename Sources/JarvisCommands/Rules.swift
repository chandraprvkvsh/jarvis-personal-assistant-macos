import Foundation

/// A whole-sentence pattern and the plan it leads to.
struct Rule: Sendable {
    let pattern: NSRegularExpression
    /// Gets the captured groups, empty when a group did not take part. nil = not this one after all.
    let plan: @Sendable ([String]) -> CommandPlan?
    init(_ p: String, _ plan: @escaping @Sendable ([String]) -> CommandPlan?) {
        pattern = try! NSRegularExpression(pattern: "^(?:" + p + ")$"); self.plan = plan
    }
}

protocol RuleCommand: Command { var rules: [Rule] { get } }
extension RuleCommand {
    public func match(_ text: String, context: CommandContext) -> CommandPlan? {
        guard text.count <= 120 else { return nil }
        for r in rules {
            guard let m = r.pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            if let p = r.plan((1..<max(1, m.numberOfRanges)).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }) { return p }
        }
        return nil
    }
}

/// A sentence that names something only hands may do. The router answers with the way out from the catalog.
func handsOnly(_ id: String) -> CommandPlan { CommandPlan(id) { _ in CommandResult(Say.failed) } }

enum Say {
    static let failed = "That did not work. Nothing was changed."
    static let notKept = "I could not save that, so nothing was changed."

    static func list(_ parts: [String], _ last: String = "and") -> String {
        parts.count < 2 ? parts.first ?? "" : parts.dropLast().joined(separator: ", ") + " \(last) " + parts.last!
    }
    static func time(_ h: Int, _ m: Int) -> String { m == 0 ? hour(h) : String(format: "%d:%02d %@", h % 12 == 0 ? 12 : h % 12, m, h < 12 ? "AM" : "PM") }
    static func hour(_ h: Int) -> String {
        switch h { case 0: return "midnight"; case 12: return "noon"; default: return "\(h % 12 == 0 ? 12 : h % 12) \(h < 12 ? "AM" : "PM")" }
    }
    /// Stored text, for quoting: one line, not endless.
    static func quoted(_ s: String) -> String {
        let t = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return t.count > 90 ? t.prefix(90).trimmingCharacters(in: .whitespaces) + "..." : t
    }
}
