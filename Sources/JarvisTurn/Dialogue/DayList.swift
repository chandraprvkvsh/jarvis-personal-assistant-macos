import Foundation
import JarvisCore

/// What is due, read out in one line. The model asks for it with a tool, and plain questions get it without one.
enum DayList {
    static func reply(_ items: [TaskItem], _ name: String, none: String, now: Date, zone: TimeZone, counted: Bool = true, whole: Bool = false) -> RoutedReply {
        guard !items.isEmpty else { return RoutedReply(lines: [none]) }
        // Aloud three are enough; "the rest" is on the screen.
        var most = whole ? 12 : TurnChannel.current == .typed ? 5 : 3
        if items.count == most + 1 { most += 1 }      // "And 1 more" takes as long to say as the one
        let line = (counted ? "\(name), \(items.count)" : name) + ": " + items.prefix(most).map { t in t.title + (t.due.map { ", " + Voice.describe($0, now: now, timeZone: zone) } ?? "") }.joined(separator: "; ") + (items.count > most ? "; and \(items.count - most) more." : ".")
        var o = Outcome(kind: .listed, line: line); o.listed = Array(items.prefix(most)); o.listedCut = items.count > most
        var r = RoutedReply(lines: [line], listed: o.listed); r.outcomes = [o]; return r
    }
    /// The day, or the part of one, that the user named: "Saturday", "tomorrow evening". nil when the words name none.
    static func on(_ words: String, open: [TaskItem], now: Date, resolver: TimeResolver) -> RoutedReply? {
        guard let s = resolver.span(of: words, now: now) else { return nil }
        // "Tomorrow after five", "between two and four": the hours cut the day.
        let midnight = resolver.calendar.startOfDay(for: now)
        func at(_ w: String) -> Date? { resolver.resolve(w, now: midnight).flatMap { $0.explicitTime ? $0.date : nil } }
        func cut(_ a: Date, _ b: Date) -> RoutedReply {
            reply(open.filter { $0.due.map { $0 >= a && $0 < b } ?? false }, String(words.prefix(1).uppercased() + words.dropFirst()), none: "Nothing is on your list for that: \(words).", now: now, zone: resolver.calendar.timeZone)
        }
        if let g = between.groups(words), let from = g[1], let to = g[2], let a = at(between.removing(from: words, with: "at \(from)")), var b = at(between.removing(from: words, with: "at \(to)")) {
            if b <= a { b = b.addingTimeInterval(43200) }
            if a < b { return cut(a, b.addingTimeInterval(60)) }
        }
        if let side = half.groups(words)?[1]?.lowercased(), let t = at(words) {
            let day = resolver.calendar.startOfDay(for: t)
            return side == "after" ? cut(t, day.addingTimeInterval(86400)) : cut(day, t)
        }
        let zone = resolver.calendar.timeZone, some = open.filter { $0.due.map { $0 >= s.start && $0 < s.end } ?? false }
        let name = words.prefix(1).uppercased() + words.dropFirst()
        return reply(some, String(name), none: "Nothing is on your list for that: \(words).", now: now, zone: zone)
    }
    private static let between = Rx(#"\b(?:between|from) (\S+(?: (?:thirty|fifteen|[ap]m))?) (?:and|to|till|until) (\S+(?: (?:thirty|fifteen|[ap]m)\b)?)"#)
    private static let half = Rx(#"\b(after|before|until|till)\b(?! tomorrow)"#)
    /// overdue, today, tomorrow or week. nil for any other word. `open` is in the order of its times.
    static func due(_ which: String, open: [TaskItem], now: Date, zone: TimeZone) -> RoutedReply? {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let today = cal.startOfDay(for: now)
        func due(_ a: Date, _ b: Int?) -> [TaskItem] { let end = b.map { cal.date(byAdding: .day, value: $0, to: today) ?? today } ?? now; return open.filter { $0.effectiveDue.map { $0 >= a && $0 < end } ?? false } }
        switch which {
        case "overdue": return reply(due(.distantPast, nil), "Overdue", none: "Nothing is overdue.", now: now, zone: zone)
        // Today's own first: what is late already must not push it out of what is read aloud.
        case "today": return reply(due(today, 1) + due(.distantPast, 0), "Due by tonight", none: "Nothing more is due today.", now: now, zone: zone)
        case "tomorrow": return reply(due(cal.date(byAdding: .day, value: 1, to: today) ?? today, 2), "Tomorrow", none: "Nothing is due tomorrow.", now: now, zone: zone)
        case "later_this_week":
            let end = cal.date(byAdding: .day, value: 8 - (cal.component(.weekday, from: today) + 5) % 7 - 1, to: today) ?? today, from = cal.date(byAdding: .day, value: 1, to: today) ?? today
            return reply(open.filter { $0.due.map { $0 >= from && $0 < end } ?? false }, "After today, this week", none: "Nothing more is due this week after today.", now: now, zone: zone)
        case "week": return reply(due(.distantPast, 7), "In the next seven days", none: "Nothing is due in the next seven days.", now: now, zone: zone)
        default: return nil
        }
    }
}
