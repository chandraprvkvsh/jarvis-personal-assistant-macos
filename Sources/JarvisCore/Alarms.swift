import Foundation

extension Pipeline {
    private static let ring = [#"\b(?:wake (?:me|us)|get (?:me|us) up)\b"#, #"\bremind me to (?:wake|get) up\b"#,
                               #"\b(?:set|put|make|create|add|start|need|want|give me|schedule|have)\b(?: (?:me|up|on))*(?: (?:an?|the|my|another|one))?(?: [\w:.]+){0,4} alarm\b(?! (?:system|company|battery|app))"#,
                               #"^(?:(?:hey|ok|okay|jarvis|please)[ ,]+)*(?:an? )?alarm (?:for|at|on|in|tomorrow|today|tonight|\d)"#,
                               #"\balarm\b.*\b(?:laga|lagao|lagana|set kar)(?: ?(?:do|dena|o))?\b"#, #"\b(?:utha|jaga)(?:na| ?dena| ?do|o)\b"#].map(FallbackParser.rx)
    private static let noRing = FallbackParser.rx(#"\b(?:don'?t|do not|never|mat)\b|\bremind(?:er)?\b(?! me to (?:wake|get) up)"#)
    private static let ringTitle = FallbackParser.rx(#"^(?:(?:wake|get) up|alarm|(?:[\w-]+ ){0,4}timer)\b"#)

    static func asksToRing(_ clause: String) -> Bool {
        !FallbackParser.hit(noRing, clause) && (FallbackParser.hit(FallbackParser.timerWord, clause) || ring.contains { FallbackParser.hit($0, clause) })
    }
    static func rings(_ title: String, in words: String) -> Bool {
        let parts = clauses(of: words), asked = parts.filter(asksToRing)
        guard !asked.isEmpty else { return false }
        if parts.count == 1 || FallbackParser.hit(ringTitle, title) { return true }
        func best(_ c: [String]) -> Double { c.map { TaskMatcher.score(query: title, title: $0) }.max() ?? 0 }
        let mine = best(asked)
        return mine > 0 && mine >= best(parts.filter { !asksToRing($0) })
    }
    /// The part of the sentence that holds these time words, so that the rest does not lend them its meaning.
    public static func clause(of words: String, with time: String) -> String {
        let t = normTokens(time)
        return clauses(of: words).first { t.isSubset(of: normTokens($0)) } ?? words
    }

    /// How long after its moment an alarm may still break the quiet: an alarm nobody answers does not ring all night.
    static let ringFor: TimeInterval = 3600
    /// In quiet hours: is this an alarm whose moment has just come?
    func ringsNow(_ t: TaskItem, now: Date) -> Bool {
        guard t.kind == .alarm, let due = t.due else { return false }
        return [t.snoozedUntil, due, lastTime(t, now: now)].contains { $0.map { $0 <= now && now.timeIntervalSince($0) < Self.ringFor } ?? false }
    }
    /// A repeating alarm that was never ticked off rings again on its next day, at its time.
    func nextRing(_ t: TaskItem, after now: Date) -> Date? {
        guard t.kind == .alarm, let rec = t.recurrence, let due = t.due else { return nil }
        if case .every = rec { return nil }
        let cal = resolver.calendar, time = timeMeant(t)
        guard let yesterday = cal.date(byAdding: .day, value: -1, to: at(due, on: now)) else { return nil }
        return ([at(due, on: now)].filter { rec.matches($0, calendar: cal) } + [rec.next(after: yesterday, calendar: cal, keeping: time), rec.next(after: at(due, on: now), calendar: cal, keeping: time)].compactMap { $0 }).filter { $0 > now }.min()
    }
    /// The clocks go forward at this very moment, so what was meant for the hour that is left out was put here.
    func springsForward(at d: Date) -> Bool { let z = resolver.calendar.timeZone; return z.secondsFromGMT(for: d) > z.secondsFromGMT(for: d.addingTimeInterval(-1)) }
    func timeMeant(_ t: TaskItem, before: TaskItem? = nil) -> DateComponents? {
        guard let due = t.due else { return nil }
        let cal = resolver.calendar, own = cal.dateComponents([.hour, .minute], from: due)
        guard springsForward(at: due), let earlier = cal.date(byAdding: .day, value: -2, to: cal.startOfDay(for: due)) else { return own }
        let said = t.dueText.flatMap { resolver.resolve($0, now: earlier)?.date }
        // Without words of its own the time was set by hand; an earlier one that had words says nothing about it.
        let last = t.dueText == nil && before?.dueText != nil ? nil : before?.due
        return [said, last].compactMap { $0.map { cal.dateComponents([.hour, .minute], from: $0) } }.first { cal.date(bySettingHour: $0.hour ?? 0, minute: $0.minute ?? 0, second: 0, of: due) == due } ?? own
    }
    private func lastTime(_ t: TaskItem, now: Date) -> Date? {
        guard let rec = t.recurrence, let due = t.due else { return nil }
        if case .every = rec { return nil }
        let cal = resolver.calendar
        return [0, -1].compactMap { cal.date(byAdding: .day, value: $0, to: at(due, on: now)) }.first { $0 <= now && $0 >= due && rec.matches($0, calendar: cal) }
    }
    private func at(_ due: Date, on day: Date) -> Date {
        let c = resolver.calendar.dateComponents([.hour, .minute], from: due)
        return resolver.calendar.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: 0, of: day) ?? day
    }
}
