import Foundation
import JarvisSuite
import KitAdvice

/// Health, as counts and nothing else. Vitalis answers over its own socket (contract v1 `summary`); its headline and titles are dropped here.
public struct HealthProvider: ComponentProvider {
    struct Unreachable: Error {}
    public let id = "vitalis"
    public let category = "health"
    let access: SiblingAccess
    let enabled: @Sendable () -> Bool
    let now: @Sendable () -> Date

    public init(access: SiblingAccess, enabled: @escaping @Sendable () -> Bool, now: @escaping @Sendable () -> Date = { Date() }) {
        self.access = access; self.enabled = enabled; self.now = now
    }

    func counts(_ now: Date) throws -> (due: Int, waiting: Int)? {
        guard enabled() else { return nil }
        guard let r = access.summary(of: .vitalis) else { throw Unreachable() }
        // Due within the hour, or missed in the last day. An old snapshot must not keep counting last week's reminders.
        let due = r.summary.items.filter { i in i.due.map { $0 <= now.addingTimeInterval(3600) && $0 > now.addingTimeInterval(-86400) } ?? false }.count
        return (due, max(0, r.summary.pendingProposals))
    }

    public func report(now: Date) async throws -> ComponentReport {
        guard let c = try counts(now) else { return ComponentReport(id: id, status: .off, asOf: now) }
        var facts: [Fact] = []
        if c.due > 0 { facts.append(Fact(id: "count:due", source: id, category: category, kind: .count, text: "reminders due", numbers: ["n": Double(c.due)])) }
        if c.waiting > 0 { facts.append(Fact(id: "count:waiting", source: id, category: category, kind: .count, text: "items waiting for your OK", numbers: ["n": Double(c.waiting)])) }
        return ComponentReport(id: id, facts: facts, asOf: now)
    }

    public func packJSON(query: String) async throws -> JSON {
        guard let c = try counts(now()), c.due + c.waiting > 0 else { return .null }
        return .object([("due_reminders", .array(Array(repeating: .int(1), count: c.due))), ("proposals_pending", .int(c.waiting))])
    }
}
