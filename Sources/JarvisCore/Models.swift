import Foundation

public enum TaskStatus: String, Codable, Sendable { case open, done, deleted }
public enum DeadlineKind: String, Codable, Sendable { case at, by, alarm }

/// "daily", "weekdays", "weekly:1,3" (1 = Monday), "monthly:15" or "every:120" (minutes).
public enum Recurrence: Codable, Equatable, Sendable {
    case daily
    case weekdays
    case weekly([Int])
    case monthly(Int)
    /// Minutes from one time to the next, a quarter of an hour to a day.
    case every(Int)

    public init?(spec: String) {
        let s = spec.lowercased().trimmingCharacters(in: .whitespaces)
        if s == "daily" { self = .daily }
        else if s == "weekdays" { self = .weekdays }
        else if s.hasPrefix("weekly:") {
            let days = s.dropFirst(7).split(separator: ",").compactMap { Int($0) }.filter { (1...7).contains($0) }
            guard !days.isEmpty else { return nil }
            self = .weekly(days.sorted())
        } else if s.hasPrefix("monthly:"), let d = Int(s.dropFirst(8)), (1...31).contains(d) {
            self = .monthly(d)
        } else if s.hasPrefix("every:"), let m = Int(s.dropFirst(6)), (15...1440).contains(m) {
            self = .every(m)
        } else { return nil }
    }

    public var spec: String {
        switch self {
        case .daily: return "daily"
        case .weekdays: return "weekdays"
        case .weekly(let d): return "weekly:" + d.map(String.init).joined(separator: ",")
        case .monthly(let d): return "monthly:\(d)"
        case .every(let m): return "every:\(m)"
        }
    }

    public init(from decoder: Decoder) throws {
        let s = try decoder.singleValueContainer().decode(String.self)
        guard let r = Recurrence(spec: s) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad recurrence \(s)"))
        }
        self = r
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer(); try c.encode(spec)
    }

    /// "every hour", "every 90 minutes": how to say it.
    public static func words(minutes m: Int) -> String {
        m == 60 ? "every hour" : m == 1440 ? "every day" : m % 60 == 0 ? "every \(m / 60) hours" : "every \(m) minutes"
    }

    /// A choice of the model or a stored spec, as it is read out.
    public static func said(_ s: String) -> String {
        if case .every(let m)? = Recurrence(spec: s) { return words(minutes: m) }
        if case .weekly(let d)? = Recurrence(spec: s) { return "every " + d.map { ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"][max(1, min($0, 7)) - 1] }.joined(separator: " and ") }
        return s == "weekdays" ? "on weekdays" : s
    }

    /// "The 31st" is the last day of a month that has none, so that no month is left out.
    private static func isMonthly(_ dom: Int, _ date: Date, _ calendar: Calendar) -> Bool {
        calendar.component(.day, from: date) == min(dom, calendar.range(of: .day, in: .month, for: date)?.count ?? dom)
    }

    public func matches(_ date: Date, calendar: Calendar) -> Bool {
        let wd = isoWeekday(date, calendar)
        switch self {
        case .daily, .every: return true
        case .weekdays: return wd <= 5
        case .weekly(let days): return days.contains(wd)
        case .monthly(let dom): return Self.isMonthly(dom, date, calendar)
        }
    }

    /// `date` itself when it fits the pattern, otherwise the next occurrence after it.
    public func firstOccurrence(onOrAfter date: Date, calendar: Calendar) -> Date? {
        matches(date, calendar: calendar) ? date : next(after: date, calendar: calendar)
    }

    /// First occurrence strictly after `date`, at the time of day of `date`. `keeping`: the hour and minute it is meant for, when `date` had to
    /// give way to a clock change: half past two does not exist on that night, and is there again on the next.
    public func next(after date: Date, calendar: Calendar, keeping: DateComponents? = nil) -> Date? {
        if case .every(let m) = self { return date.addingTimeInterval(Double(m) * 60) }
        let time = keeping ?? calendar.dateComponents([.hour, .minute], from: date)
        func at(_ day: Date) -> Date? {
            calendar.date(bySettingHour: time.hour ?? 9, minute: time.minute ?? 0, second: 0, of: day)
        }
        for offset in 1...400 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: date)),
                  let candidate = at(day) else { continue }
            let wd = isoWeekday(candidate, calendar)
            switch self {
            case .daily, .every: return candidate
            case .weekdays: if wd <= 5 { return candidate }
            case .weekly(let days): if days.contains(wd) { return candidate }
            case .monthly(let dom): if Self.isMonthly(dom, candidate, calendar) { return candidate }
            }
        }
        return nil
    }
}

/// 1 = Monday ... 7 = Sunday.
public func isoWeekday(_ date: Date, _ calendar: Calendar) -> Int {
    let w = calendar.component(.weekday, from: date) // 1 = Sunday
    return w == 1 ? 7 : w - 1
}

public struct TaskItem: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var notes: String
    public var due: Date?
    public var dueText: String?
    public var kind: DeadlineKind
    public var priority: Int
    public var recurrence: Recurrence?
    public var status: TaskStatus
    public var snoozedUntil: Date?
    /// When it is next expected: a snoozed reminder is not late before the time it was snoozed to.
    public var effectiveDue: Date? { due.map { max($0, snoozedUntil ?? $0) } }
    public var createdAt: Date
    public var completedAt: Date?
    public var evidence: String?
    public var slipCount: Int

    public init(id: UUID = UUID(), title: String, notes: String = "", due: Date? = nil, dueText: String? = nil,
                kind: DeadlineKind = .at, priority: Int = 1, recurrence: Recurrence? = nil,
                status: TaskStatus = .open, snoozedUntil: Date? = nil, createdAt: Date,
                completedAt: Date? = nil, evidence: String? = nil, slipCount: Int = 0) {
        self.id = id; self.title = title; self.notes = notes; self.due = due; self.dueText = dueText
        self.kind = kind; self.priority = priority; self.recurrence = recurrence; self.status = status
        self.snoozedUntil = snoozedUntil; self.createdAt = createdAt; self.completedAt = completedAt
        self.evidence = evidence; self.slipCount = slipCount
    }
}

public struct ReminderState: Codable, Equatable, Sendable {
    public var taskId: UUID
    public var level: Int            // 0...3
    public var nextFireAt: Date?
    public var ignoredCount: Int
    public var lastNagAt: Date?
    public init(taskId: UUID, level: Int = 0, nextFireAt: Date?, ignoredCount: Int = 0, lastNagAt: Date? = nil) {
        self.taskId = taskId; self.level = level; self.nextFireAt = nextFireAt
        self.ignoredCount = ignoredCount; self.lastNagAt = lastNagAt
    }
}

public struct MemoryItem: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var text: String
    public var createdAt: Date
    public init(id: UUID = UUID(), text: String, createdAt: Date) { self.id = id; self.text = text; self.createdAt = createdAt }
}

public struct EventRecord: Codable, Equatable, Sendable {
    public var seq: Int64
    public var ts: Date
    public var kind: String
    public var taskId: UUID?
    public var payload: String
    public init(seq: Int64 = 0, ts: Date, kind: String, taskId: UUID? = nil, payload: String = "") {
        self.seq = seq; self.ts = ts; self.kind = kind; self.taskId = taskId; self.payload = payload
    }
}

/// User preferences, all stored as strings in the prefs table.
public struct Preferences: Equatable, Sendable {
    public var quietStartHour = 22
    public var quietEndHour = 8
    public var quietStartMinute = 0, quietEndMinute = 0
    public var mercy = false
    public var cadenceMultiplier = 1.0      // 0.5 = twice as often, 3 = a third as often
    public var userAddress = "sir"
    /// "No reminders for two hours": until then only alarms and timers make a sound.
    public var pausedUntil: Date?
    public init() {}

    public mutating func set(key: String, value: String) -> Bool {
        switch key {
        case "mercy": mercy = ["on", "true", "yes", "1"].contains(value.lowercased()); return true
        case "quiet_start": if let t = Self.time(value) { (quietStartHour, quietStartMinute) = t; return true }
        case "quiet_end": if let t = Self.time(value) { (quietEndHour, quietEndMinute) = t; return true }
        case "cadence": if let m = Double(value), (0.5...3).contains(m) { cadenceMultiplier = m; return true }
        case "paused_until": pausedUntil = Double(value).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }; return true
        case "address": let v = value.trimmingCharacters(in: .whitespaces)
            if !v.isEmpty, v.count <= 20 { userAddress = v; return true }
        default: break
        }
        return false
    }

    /// "22" or "06:30".
    private static func time(_ value: String) -> (Int, Int)? {
        let p = value.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard let h = p.first ?? nil, (0...23).contains(h), p.count <= 2 else { return nil }
        guard p.count == 2 else { return (h, 0) }
        guard let m = p[1], (0...59).contains(m) else { return nil }
        return (h, m)
    }

    public func inQuietHours(_ date: Date, calendar: Calendar) -> Bool {
        if let p = pausedUntil, date < p { return true }
        let c = calendar.dateComponents([.hour, .minute], from: date), t = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let start = quietStartHour * 60 + quietStartMinute, end = quietEndHour * 60 + quietEndMinute
        if start == end { return false }
        return start < end ? (t >= start && t < end) : (t >= start || t < end)
    }
}
