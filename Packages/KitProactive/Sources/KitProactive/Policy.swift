import Foundation

public enum Priority: Int, Sendable, Comparable {
    case p0 = 0, p1, p2, p3
    public static func < (a: Priority, b: Priority) -> Bool { a.rawValue < b.rawValue }
}

public enum Verdict: String, Sendable {
    case deliver = "deliver"
    case deliverSilent = "deliver_silent"  // an owner-set reminder in quiet hours: notification only
    case holdQuiet = "hold_quiet"  // waits for the end of quiet hours
    case holdBudget = "hold_budget"  // the day's budget is spent: waits for the daily digest
    case dropStale = "drop_stale"  // past its valid_until: never read out late
}

public struct Nudge: Equatable, Sendable {
    public var key: String
    public var priority: Priority
    public var emergency: Bool
    public var validUntil: Double?
    public init(key: String, priority: Priority, emergency: Bool = false, validUntil: Double? = nil) {
        self.key = key; self.priority = priority; self.emergency = emergency; self.validUntil = validUntil
    }
}

public enum Policy {
    public static let kindPriority: [String: Priority] = Dictionary(
        uniqueKeysWithValues: ProactiveData.Policy.KIND_PRIORITY.map { ($0.0, Priority(rawValue: $0.1) ?? .p2) })
    public static let emergencyKinds: Set<String> = ProactiveData.Policy.EMERGENCY_KINDS
    public static let heldReason = ProactiveData.Policy.HELD_REASON
    public static let quietReason = ProactiveData.Policy.QUIET_REASON
    public static let staleReason = ProactiveData.Policy.STALE_REASON

    /// Unknown kinds are P2: nothing unlisted can ever be P0.
    public static func priority(ofKind kind: String) -> Priority { kindPriority[kind] ?? .p2 }

    /// The user's calendar day (YYYY-MM-DD). Budgets reset on this, never on a 24 h window.
    public static func localDay(_ now: Double, _ tz: TimeZone) -> String {
        let c = LocalTime.parts(now, tz)
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    public static func isStale(_ n: Nudge, now: Double) -> Bool {
        if let v = n.validUntil { return now > v }
        return false
    }

    /// (still valid, dropped), both in input order.
    public static func dropStale(_ nudges: [Nudge], now: Double) -> (fresh: [Nudge], stale: [Nudge]) {
        var fresh: [Nudge] = [], stale: [Nudge] = []
        for n in nudges { if isStale(n, now: now) { stale.append(n) } else { fresh.append(n) } }
        return (fresh, stale)
    }

    /// First match wins: stale -> drop | emergency P0 -> deliver | quiet hours -> hold (P0 reminder: silent) | P0 or already
    /// counted -> deliver | day budget spent -> hold for the digest | deliver.
    public static func decide(_ n: Nudge, now: Double, quiet: Bool, usedToday: Int, budget: Int, counted: Bool = false) -> Verdict {
        if isStale(n, now: now) { return .dropStale }
        if n.emergency && n.priority == .p0 { return .deliver }
        if quiet { return n.priority == .p0 ? .deliverSilent : .holdQuiet }
        if n.priority == .p0 || counted { return .deliver }
        if usedToday >= budget { return .holdBudget }
        return .deliver
    }

    public static func collapseLine(_ count: Int) -> String {
        if count <= 0 { return "" }
        return count == 1 ? ProactiveData.Templates.HELD_OVERNIGHT_ONE : PText.fill(ProactiveData.Templates.HELD_OVERNIGHT_MANY, ["n": String(count)])
    }
}

/// Wall-clock parts of an epoch in a zone (Python `datetime.fromtimestamp(ts, tz)`; fractional seconds are floored).
public enum LocalTime {
    public struct Parts: Equatable { public var year, month, day, hour, minute: Int }

    public static func parts(_ epoch: Double, _ tz: TimeZone) -> Parts {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: epoch.rounded(.down)))
        return Parts(year: c.year ?? 0, month: c.month ?? 0, day: c.day ?? 0, hour: c.hour ?? 0, minute: c.minute ?? 0)
    }

    /// Epoch of 00:00 local on the day after the one `epoch` falls on.
    public static func nextMidnight(_ epoch: Double, _ tz: TimeZone) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let date = Date(timeIntervalSince1970: epoch.rounded(.down))
        let start = cal.startOfDay(for: date)
        let next = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
        return cal.startOfDay(for: next).timeIntervalSince1970
    }
}
