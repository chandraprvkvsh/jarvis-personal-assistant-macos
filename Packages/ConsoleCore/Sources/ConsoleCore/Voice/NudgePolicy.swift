import Foundation

public enum NudgePriority: Int, Codable, Sendable, Comparable {
    case p0 = 0, p1, p2, p3   // P0 owner reminders + emergencies, P1 deadline today, P2 updates, P3 suggestions
    public static func < (a: NudgePriority, b: NudgePriority) -> Bool { a.rawValue < b.rawValue }
}

public struct Nudge: Equatable, Sendable {
    public var key: String              // stable announcement key, e.g. "reminder:42"
    public var kind: String             // e.g. "reminder", "system.error", "safety.alert", "digest"
    public var priority: NudgePriority
    public var validUntil: Date?
    public init(key: String, kind: String, priority: NudgePriority, validUntil: Date? = nil) {
        self.key = key; self.kind = kind; self.priority = priority; self.validUntil = validUntil
    }
    public var isEmergency: Bool { kind == "system.error" || kind == "safety.alert" }
    public var isOwnerReminder: Bool { kind == "reminder" && priority == .p0 }
}

public enum NudgeDecision: Equatable, Sendable {
    case deliver
    case deliverSilently(reason: String)   // a notification without sound or speech
    case hold(reason: String)
    case drop(reason: String)

    public static let heldForDigest = "held for the daily digest"
    public static let heldQuietHours = "held in quiet hours"
    public static let stale = "stale: past its valid_until, dropped"
}

public enum ReminderQuietMode: String, Codable, Sendable { case silentNotification, hold }

public struct QuietHours: Equatable, Codable, Sendable {
    public var startMinute: Int   // minutes after local midnight, 0..<1440
    public var endMinute: Int
    public var enabled: Bool
    public init(start: Int = 22 * 60, end: Int = 7 * 60, enabled: Bool = true) {
        startMinute = ((start % 1440) + 1440) % 1440; endMinute = ((end % 1440) + 1440) % 1440; self.enabled = enabled
    }
    /// True when `date` (in `calendar`'s time zone) falls in the window. A window may wrap midnight. start == end means "never".
    public func contains(_ date: Date, calendar: Calendar) -> Bool {
        guard enabled, startMinute != endMinute else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return startMinute < endMinute ? (m >= startMinute && m < endMinute) : (m >= startMinute || m < endMinute)
    }
}

/// Spent budget per local day. Codable so it survives a restart (stored in UserDefaults; holds keys only, never text).
public struct InterruptionBudget: Equatable, Codable, Sendable {
    public var dailyLimit: Int
    public private(set) var day: String = ""        // yyyy-MM-dd in local time
    public private(set) var spentKeys: [String] = []

    public init(dailyLimit: Int = 3) { self.dailyLimit = max(0, dailyLimit) }

    static func dayString(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    mutating func rollIfNeeded(_ now: Date, calendar: Calendar) {
        let d = Self.dayString(now, calendar: calendar)
        if d != day { day = d; spentKeys = [] }
    }

    public func wouldAllow(key: String, now: Date, calendar: Calendar) -> Bool {
        let d = Self.dayString(now, calendar: calendar)
        if d != day { return dailyLimit > 0 }
        return spentKeys.contains(key) || spentKeys.count < dailyLimit
    }

    public mutating func spend(key: String, now: Date, calendar: Calendar) {
        rollIfNeeded(now, calendar: calendar)
        if !spentKeys.contains(key) { spentKeys.append(key) }
    }
}

public enum NudgePolicy {
    /// Pure decision. Call `budget.spend` only when the caller actually delivered a counted nudge.
    public static func decide(_ n: Nudge, now: Date, calendar: Calendar, quiet: QuietHours, budget: InterruptionBudget,
                              reminderQuietMode: ReminderQuietMode = .silentNotification) -> NudgeDecision {
        if let until = n.validUntil, until < now { return .drop(reason: NudgeDecision.stale) }
        if n.isEmergency { return .deliver }
        if quiet.contains(now, calendar: calendar) {
            if n.isOwnerReminder && reminderQuietMode == .silentNotification {
                return .deliverSilently(reason: NudgeDecision.heldQuietHours)
            }
            return .hold(reason: NudgeDecision.heldQuietHours)
        }
        if n.isOwnerReminder { return .deliver }   // the user's own reminders are P0 and not budgeted
        if !budget.wouldAllow(key: n.key, now: now, calendar: calendar) { return .hold(reason: NudgeDecision.heldForDigest) }
        return .deliver
    }

    /// True when a decision consumes a budget slot.
    public static func counts(_ n: Nudge, _ d: NudgeDecision) -> Bool {
        if case .deliver = d { return !n.isEmergency && !n.isOwnerReminder }
        return false
    }
}

public struct DigestInput: Equatable, Sendable {
    public var taskTitles: [String]
    public var reminderTitles: [String]
    public var heldNudgeCount: Int
    public init(taskTitles: [String] = [], reminderTitles: [String] = [], heldNudgeCount: Int = 0) {
        self.taskTitles = taskTitles; self.reminderTitles = reminderTitles; self.heldNudgeCount = heldNudgeCount
    }
}

public enum Digest {
    public static let maxWords = 120
    public static let emptyDay = "Nothing is scheduled for today. A calm day."

    static func shortTitle(_ t: String) -> String {
        let words = TextClean.singleLine(t).split(separator: " ")
        return words.prefix(6).joined(separator: " ")
    }

    public static func build(_ i: DigestInput) -> String {
        var parts: [String] = []
        let tasks = i.taskTitles.map(shortTitle).filter { !$0.isEmpty }.prefix(3)
        if !tasks.isEmpty {
            let more = i.taskTitles.count > 3 ? " and \(i.taskTitles.count - 3) more" : ""
            parts.append("Today's tasks: \(tasks.joined(separator: "; "))\(more).")
        }
        let rems = i.reminderTitles.map(shortTitle).filter { !$0.isEmpty }.prefix(3)
        if !rems.isEmpty { parts.append("Reminders: \(rems.joined(separator: "; ")).") }
        if i.heldNudgeCount > 0 { parts.append("\(i.heldNudgeCount) smaller update\(i.heldNudgeCount == 1 ? "" : "s") waited for this digest.") }
        guard !parts.isEmpty else { return emptyDay }
        let words = parts.joined(separator: " ").split(separator: " ")
        return words.count <= maxWords ? words.joined(separator: " ") : words.prefix(maxWords).joined(separator: " ") + "..."
    }
}
