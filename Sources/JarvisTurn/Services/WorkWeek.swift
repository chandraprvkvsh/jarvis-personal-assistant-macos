import Foundation
import JarvisCore
import JarvisScheduler
import JarvisServices
import JarvisSuite

/// Momentum's open and finished tasks in words, for questions about the week, the goals and what is left. No model.
struct WorkWords {
    let m: MomentumDay, now: Date, zone: TimeZone
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return c }

    /// Days from today until the date, negative when it is over. nil: no date.
    func days(_ due: String?) -> Int? {
        let p = (due ?? "").split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, let d = cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return nil }
        return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: d).day
    }
    /// "due today", "2 days late". Empty without a date.
    func when(_ due: String?) -> String {
        guard let n = days(due) else { return "" }
        return n < 0 ? "\(-n) day\(n == -1 ? "" : "s") late" : "due \(dayName(n))"
    }
    func dayName(_ n: Int) -> String {
        if n < 2 { return n == 0 ? "today" : n == 1 ? "tomorrow" : "earlier" }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = n < 7 ? "EEEE" : "d MMM"
        return f.string(from: cal.date(byAdding: .day, value: n, to: now) ?? now)
    }
    func line(_ t: MomentumDay.Open) -> String { [t.title, when(t.due)].filter { !$0.isEmpty }.joined(separator: ", ") }
    static func some(_ all: [String], of count: Int? = nil, most: Int = 3, _ joiner: String = "; ") -> String {
        let more = (count ?? all.count) - min(most, all.count)
        return all.prefix(most).joined(separator: joiner) + (more > 0 ? "\(joiner)and \(more) more" : "")
    }

    /// What is left at work: Momentum first, then the reminders.
    func pending(_ own: DaySummary) -> [String] {
        let open = m.allOpen, mine = own.overdue + own.today + own.later + own.noTime
        var out = [open.isEmpty ? "Nothing is open in Momentum." : "Open in Momentum, \(m.openCount): \(Self.some(open.map(line), of: m.openCount))."]
        if !mine.isEmpty { out.append("In your reminders, \(mine.count): \(Self.some(mine.map { i in i.title + (i.due.map { ", " + Voice.describe($0, now: now, timeZone: zone) } ?? "") })).") }
        return out
    }

    /// The next seven days, one line for each day that has something, both lists together.
    func week(_ own: DaySummary) -> [String] {
        var byDay: [Int: [String]] = [:], late: [String] = [], loose: [String] = [], beyond = 0
        for t in m.allOpen {
            guard let n = days(t.due) else { loose.append(t.title); continue }
            if n < 0 { late.append(t.title) } else if n < 7 { byDay[n, default: []].append(t.title) } else { beyond += 1 }
        }
        for i in own.overdue { late.append(i.title) }
        for i in own.today + own.later {
            guard let d = i.due, let n = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day else { continue }
            if n < 7 { byDay[max(0, n), default: []].append("\(i.title) at \(Self.clock(d, zone))") } else { beyond += 1 }
        }
        loose += own.noTime.map(\.title)
        var out: [String] = []
        if let f = m.items.first { out.append("Start the week with \(f.title)\(f.why.first.map { ", " + $0.prefix(1).lowercased() + $0.dropFirst() } ?? "").") }
        if !late.isEmpty { out.append("Late already: \(Self.some(late)).") }
        for n in byDay.keys.sorted() { let d = dayName(n); out.append("\(d.prefix(1).uppercased() + d.dropFirst()): \(Self.some(byDay[n]!)).") }
        if !loose.isEmpty { out.append("Also open, to fit in where a day is light: \(Self.some(loose)).") }
        let free = (0..<7).filter { byDay[$0] == nil }
        if let g = m.goals.first, let n = free.first(where: { $0 > 0 }) { out.append("\(dayName(n).prefix(1).uppercased() + dayName(n).dropFirst()) is free, so keep an hour there for your goal \"\(g)\".") }
        if beyond > 0 { out.append("\(beyond) more \(beyond == 1 ? "is" : "are") due after that.") }
        return out
    }
    /// Of the lines of `week`: no advice, and no day called free, because visits are not in them.
    static func isPlainFact(_ s: String) -> Bool { !s.hasPrefix("Start the week") && !s.contains(" is free, so keep an hour") }
    static func clock(_ d: Date, _ zone: TimeZone) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "h:mm a"
        return f.string(from: d).replacingOccurrences(of: ":00", with: "")
    }

    /// Each goal with what is done and what is next for it. A task belongs to a goal when they share two words.
    /// `all`: the goals of the records, when they could be read. `new`: said first when Momentum has them. `mayRead`: a goal beyond the first few is
    /// named only when it passes, because the answer goes on to the model that follows up.
    func goals(all: [String] = [], new: [String] = [], mayRead: (String) -> Bool = { _ in false }) -> [String] {
        let known = m.goals + all.filter { !m.goals.contains($0) }, first = new.filter(known.contains), goals = first + known.filter { !first.contains($0) }
        guard !goals.isEmpty else { return ["Momentum has no goal of yours yet. Say \"tell Momentum I want to\" and the goal, and it will keep it."] }
        var out: [String] = goals.prefix(3).map { g in
            let words = OwnerWords.stems(g)
            func fits(_ t: String) -> Bool { OwnerWords.stems(t).intersection(words).count >= 2 }
            let done = (m.done ?? []).filter { fits($0.title) }.map(\.title), next = m.allOpen.first { fits($0.title) }
            let step = next.map { "the next step is \(line($0))." } ?? "no open task names it, so give it one small step."
            return "Your goal \"\(g)\": " + (done.isEmpty ? "" : "this week you finished \(Self.some(done, most: 2, ", ")), and ") + step
        }
        let more = goals.dropFirst(3), named = more.filter(mayRead).prefix(5)
        if !named.isEmpty { out.append("Also: \(named.joined(separator: "; ")).") }
        if more.count > named.count { let n = more.count - named.count; out.append("You have \(n) more goal\(n == 1 ? "" : "s") in Momentum.") }
        return out
    }

    func other() -> OtherWork {
        OtherWork(done: m.done == nil ? nil : m.doneCount, doneTitles: (m.done ?? []).map(\.title), open: m.openCount, overdue: m.allOpen.filter { (days($0.due) ?? 0) < 0 }.count,
                  tasks: m.allOpen.map { .init(line: line($0), days: days($0.due)) })
    }
}

extension ServicesRouter {
    /// What Momentum adds to the briefing, the week and the weekly review. nil: it is not asked now, or there is none.
    func otherWork() async -> OtherWork? {
        guard let services, allowed else { return nil }
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return nil }
        guard let m = await Self.within(2, { try await services.dayMomentum() }) else { _ = onDown(.momentum); return OtherWork(note: Self.withoutMomentum) }
        return WorkWords(m: m, now: runtime.clock.now(), zone: runtime.options.timeZone).other()
    }
}
