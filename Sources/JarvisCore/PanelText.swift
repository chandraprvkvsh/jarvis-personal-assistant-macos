import Foundation

/// What the small panel says, without a window: the rows, the times, the title, and when its approval buttons count.
public enum PanelText {
    /// When a row of `Runtime.taskSnapshot` is next expected: a snoozed reminder is not late before the time it was snoozed to.
    public static func expected(_ task: [String: String]) -> String? { task["expected"] ?? task["due"] }

    /// The rows that fit: what has a time first, the earliest on top (so overdue leads), then the rest in stored order.
    public static func top(_ tasks: [[String: String]], limit: Int = 4) -> (rows: [[String: String]], more: Int) {
        let dated = tasks.enumerated().compactMap { i, t in date(expected(t)).map { (i, $0, t) } }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.2)
        let rows = dated + tasks.filter { date(expected($0)) == nil }
        return (Array(rows.prefix(limit)), max(0, rows.count - limit))
    }

    /// "" without a time. The day is named when it is not today, the date when a weekday alone could be next week's.
    public static func due(_ iso: String?, now: Date, timeZone: TimeZone) -> String {
        guard let d = date(iso) else { return "" }
        if d < now { return "overdue" }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 0
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone
        f.dateFormat = days == 0 ? "h:mm a" : days < 7 ? "EEE h:mm a" : "EEE d MMM"
        return f.string(from: d)
    }

    public static func title(recording: Bool, listening: Bool, thinking: Bool, status: String?) -> String {
        if recording { return "Listening" }
        if thinking, !listening { return "Thinking" }
        return status ?? (listening ? "Listening" : "Jarvis")
    }

    private static func date(_ iso: String?) -> Date? { iso.flatMap { $0.isEmpty ? nil : ISO8601DateFormatter().date(from: $0) } }
}

/// The panel comes up by itself and its content moves. A click that was meant for what was there a moment ago must not approve anything:
/// Approve and Reject count only after everything has stood still for a while.
public struct SettleGate: Sendable {
    public static let wait: TimeInterval = 1
    private var movedAt: TimeInterval?
    public init() {}
    public mutating func moved(at t: TimeInterval) { movedAt = t }
    /// Closed until the panel was shown at least once.
    public func accepts(at t: TimeInterval) -> Bool { movedAt.map { t - $0 >= Self.wait } ?? false }
}
