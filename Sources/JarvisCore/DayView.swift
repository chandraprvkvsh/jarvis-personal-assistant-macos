import Foundation

/// Spoken or typed commands that open or close the "my day" window. Matched on the whole sentence and nothing else, so an ordinary
/// sentence that happens to contain these words ("remind me to show the dashboard at 5") is never captured. Pure rules: no model, no
/// state change, so it works offline and costs nothing.
public enum DashboardCommand: Equatable, Sendable {
    case show, hide

    public static func parse(_ raw: String) -> DashboardCommand? {
        var t = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?,\t\n"))
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        // Polite wrapping that does not change the meaning.
        t = t.replacingOccurrences(of: #"^(?:(?:hey |hi |ok |okay )?jarvis,? ?)+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"^(?:please |can you |could you |would you |will you |i want to |i'd like to |let me )+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?: please| for me| now| thanks| thank you)+$"#, with: "", options: .regularExpression)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        if hidePattern.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return .hide }
        if showPatterns.contains(where: { $0.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil }) { return .show }
        return nil
    }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: []) }
    private static let thing = #"(?:the |my |our )?(?:dashboard|day|today|daily (?:summary|briefing|overview)|agenda|schedule|everything|full list|whole list|list|tasks|task list|reminders|to-?do list|to-?dos|jarvis|window)"#
    private static let showPatterns: [NSRegularExpression] = [
        rx(#"^(?:show|open|display|pull up|bring up|see|view)(?: me)? "# + thing + #"(?: for today| for the day| today)?$"#),
        rx(#"^(?:show|open|display|pull up|bring up)(?: me)? (?:all |everything )?(?:my |the )?(?:tasks|reminders)(?: i have)?(?: for today)?$"#),
        rx(#"^(?:show|display|tell|give)(?: me)? (?:what|everything|all) (?:i have|i've|i did|i'?ve done|i have done|i completed|i finished|i got done)(?: done| completed| finished)?(?: today| so far)?$"#),
        rx(#"^what (?:did i|have i|have we|did we) (?:do|done|get done|accomplish|accomplished|complete|completed|finish|finished|achieve|achieved)(?: so far)?(?: today)?$"#),
        rx(#"^(?:how(?:'s| is) my day(?: going)?|how am i doing(?: today)?|how(?:'s| is) today(?: going)?|what does my day look like|what(?:'s| is) my day like|what(?:'s| is) today looking like|my day)$"#),
        rx(#"^(?:give me |let me see |i want )?(?:my |the )?(?:daily |morning |evening )?(?:briefing|summary|debrief|status report|status)$"#),
    ]
    private static let hidePattern = rx(#"^(?:(?:close|hide|dismiss|get rid of|minimi[sz]e|put away)(?: the| my)? (?:dashboard|window|day|jarvis|panel|agenda)|put (?:the |my )?(?:dashboard|window|panel) away)$"#)
}

/// One line in the "my day" window.
public struct DayItem: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let due: Date?
    public let completedAt: Date?
    public let level: Int          // 0 to 3: how many times Jarvis has had to raise his voice
    public let recurring: Bool
    public let slips: Int
}

/// Everything the window shows, computed from the tasks and the clock. No UI, no database: easy to test.
public struct DaySummary: Equatable, Sendable {
    public var overdue: [DayItem] = []
    public var today: [DayItem] = []
    public var later: [DayItem] = []
    public var noTime: [DayItem] = []
    public var doneToday: [DayItem] = []
    public var now: Date
    public init(now: Date) { self.now = now }

    public var openCount: Int { overdue.count + today.count + later.count + noTime.count }
    /// Share of today's work that is done: done today over done today plus what is still open and due today or earlier.
    public var progress: Double {
        let todo = overdue.count + today.count
        let total = doneToday.count + todo
        return total == 0 ? 0 : Double(doneToday.count) / Double(total)
    }

    public static func build(tasks: [TaskItem], levels: [UUID: Int], now: Date, calendar: Calendar) -> DaySummary {
        var s = DaySummary(now: now)
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday.addingTimeInterval(86400)
        func item(_ t: TaskItem) -> DayItem {
            DayItem(id: t.id, title: t.title, due: t.effectiveDue, completedAt: t.completedAt, level: levels[t.id] ?? 0, recurring: t.recurrence != nil, slips: t.slipCount)
        }
        for t in tasks {
            switch t.status {
            case .open:
                guard let due = t.effectiveDue else { s.noTime.append(item(t)); continue }
                if due < now { s.overdue.append(item(t)) }
                else if due < startOfTomorrow { s.today.append(item(t)) }
                else { s.later.append(item(t)) }
            case .done:
                if let c = t.completedAt, c >= startOfToday, c < startOfTomorrow { s.doneToday.append(item(t)) }
            default: break
            }
        }
        let byDue: (DayItem, DayItem) -> Bool = { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        s.overdue.sort(by: byDue); s.today.sort(by: byDue); s.later.sort(by: byDue)
        s.doneToday.sort { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
        return s
    }

    /// A short, plain sentence Jarvis can speak. No model involved, so it is instant and always right.
    public var spokenLine: String {
        let open = openCount, done = doneToday.count
        if open == 0 && done == 0 { return "Nothing open and nothing done yet today." }
        var parts: [String] = []
        if open == 0 { parts.append("Nothing open.") }
        else { parts.append("\(open) open" + (overdue.isEmpty ? "." : overdue.count == open ? ", all overdue." : ", \(overdue.count) of them overdue.")) }
        if done > 0 { parts.append("\(done) done today.") }
        return parts.joined(separator: " ")
    }
}
