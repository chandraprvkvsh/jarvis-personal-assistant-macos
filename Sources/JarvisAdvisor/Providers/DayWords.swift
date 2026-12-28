import Foundation

/// Dates and times in plain words, in the user's time zone. Every number comes from the calendar, none is estimated.
struct DayWords: Sendable {
    let calendar: Calendar
    init(timeZone: TimeZone) { var c = Calendar(identifier: .gregorian); c.timeZone = timeZone; calendar = c }

    private static let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// "4 PM", "4:30 PM"
    func time(_ d: Date) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: d); let h = c.hour ?? 0, m = c.minute ?? 0
        return "\(h % 12 == 0 ? 12 : h % 12)\(m == 0 ? "" : String(format: ":%02d", m)) \(h < 12 ? "AM" : "PM")"
    }
    /// "Sun 20 Dec"
    func date(_ d: Date) -> String {
        let c = calendar.dateComponents([.weekday, .day, .month], from: d)
        return "\(Self.names[(c.weekday ?? 1) - 1]) \(c.day ?? 0) \(Self.months[(c.month ?? 1) - 1])"
    }
    /// Calendar days from `a` to `b`: tomorrow is 1, yesterday is -1.
    func days(from a: Date, to b: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: a), to: calendar.startOfDay(for: b)).day ?? 0
    }
    /// Whole 24-hour days (calendar aware) that `due` is in the past.
    func wholeDaysLate(_ due: Date, now: Date) -> Int { max(0, calendar.dateComponents([.day], from: due, to: now).day ?? 0) }
    func isToday(_ d: Date, now: Date) -> Bool { days(from: now, to: d) == 0 }
    func startOfDay(_ d: Date, plus n: Int = 0) -> Date { calendar.date(byAdding: .day, value: n, to: calendar.startOfDay(for: d)) ?? d }

    /// "overdue since Sun 20 Dec, 4 PM", "due today, 4 PM", "due tomorrow, 9 AM", "due Fri 25 Dec, 9 AM"
    func due(_ d: Date, now: Date) -> String {
        if d < now { return "overdue since \(isToday(d, now: now) ? "today" : date(d)), \(time(d))" }
        switch days(from: now, to: d) {
        case 0: return "due today, \(time(d))"
        case 1: return "due tomorrow, \(time(d))"
        default: return "due \(date(d)), \(time(d))"
        }
    }
    static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n) \(n == 1 ? one : many ?? one + "s")" }
}
