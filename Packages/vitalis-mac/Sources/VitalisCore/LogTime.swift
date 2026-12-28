import Foundation

/// Turns the time words in a sentence into a date. Code owns the clock: the model only ever hands back the words it saw.
/// `direction` says which way a vague time leans: a log is about the past, an appointment about the future.
public struct LogTime: Sendable {
    public enum Direction: Sendable { case past, future }
    public struct Result: Equatable, Sendable {
        public var date: Date
        public var explicitTime: Bool      // false when only a day or a part of the day was given
        public var phrase: String          // the words that were understood
    }
    public let calendar: Calendar
    public init(timeZone: TimeZone) { var c = Calendar(identifier: .gregorian); c.timeZone = timeZone; c.firstWeekday = 2; calendar = c }

    static let weekdays = ["monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7, "sunday": 1,
                           "mon": 2, "tue": 3, "tues": 3, "wed": 4, "thu": 5, "thur": 5, "thurs": 5, "fri": 6, "sat": 7, "sun": 1]
    /// Part-of-day anchors (hour, minute).
    static let parts: [(String, Int, Int)] = [
        ("breakfast", 8, 0), ("this morning", 8, 0), ("morning", 8, 0), ("lunch", 13, 0), ("noon", 12, 0), ("afternoon", 15, 0),
        ("this evening", 19, 0), ("evening", 19, 0), ("dinner", 20, 0), ("tonight", 21, 0), ("last night", 22, 0), ("night", 22, 0),
        ("midnight", 0, 0), ("bedtime", 22, 30),
    ]
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    static let clock = rx(#"(?:\bat\s+|\b)(\d{1,2})(?:[:.](\d{2}))?\s*(am|pm|a\.m\.|p\.m\.)(?!\w)|\bat\s+(\d{1,2})(?:[:.](\d{2}))?\b|\b([01]?\d|2[0-3]):([0-5]\d)\b"#)
    static let ago = rx(#"\b(\d{1,3}|an?|one|two|three|four|five|six|seven|half an?)\s*(minutes?|mins?|hours?|hrs?|days?)\s+ago\b"#)
    static let inFuture = rx(#"\bin\s+(\d{1,3}|an?|one|two|three|four|five|six|seven)\s*(minutes?|mins?|hours?|hrs?|days?|weeks?)\b"#)
    static let wordNum = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7]

    func startOfDay(_ d: Date) -> Date { calendar.startOfDay(for: d) }
    func at(_ day: Date, _ h: Int, _ m: Int) -> Date? { calendar.date(bySettingHour: h, minute: m, second: 0, of: day) }

    public func resolve(_ sentence: String, now: Date, direction: Direction) -> Result? {
        let s = sentence.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let ns = s as NSString
        let today = startOfDay(now)

        // relative offsets
        if let m = Self.ago.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
            let n = amount(ns.substring(with: m.range(at: 1))); let unit = ns.substring(with: m.range(at: 2))
            let secs: Double = unit.hasPrefix("min") ? 60 : unit.hasPrefix("h") ? 3600 : 86400
            return Result(date: now.addingTimeInterval(-n * secs), explicitTime: unit.hasPrefix("day") ? false : true, phrase: ns.substring(with: m.range))
        }
        if let m = Self.inFuture.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
            let n = amount(ns.substring(with: m.range(at: 1))); let unit = ns.substring(with: m.range(at: 2))
            let secs: Double = unit.hasPrefix("min") ? 60 : unit.hasPrefix("h") ? 3600 : unit.hasPrefix("w") ? 604800 : 86400
            return Result(date: now.addingTimeInterval(n * secs), explicitTime: !unit.hasPrefix("d") && !unit.hasPrefix("w"), phrase: ns.substring(with: m.range))
        }

        // which day
        var day: Date? = nil; var dayPhrase = ""
        func has(_ w: String) -> Bool { s.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: w) + #"\b"#, options: .regularExpression) != nil }
        if has("day before yesterday") { day = calendar.date(byAdding: .day, value: -2, to: today); dayPhrase = "day before yesterday" }
        else if has("yesterday") || has("last night") { day = calendar.date(byAdding: .day, value: -1, to: today); dayPhrase = has("yesterday") ? "yesterday" : "last night" }
        else if has("tomorrow") { day = calendar.date(byAdding: .day, value: 1, to: today); dayPhrase = "tomorrow" }
        else if has("today") || has("tonight") || has("this morning") || has("this evening") || has("this afternoon") { day = today; dayPhrase = "today" }
        else if let m = try? NSRegularExpression(pattern: #"\b(next|last|this|on)?\s*(monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tues?|wed|thu(?:rs?)?|fri|sat|sun)\b"#).firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
            let mod = m.range(at: 1).location == NSNotFound ? "" : ns.substring(with: m.range(at: 1))
            let wd = Self.weekdays[ns.substring(with: m.range(at: 2))] ?? 2
            dayPhrase = ns.substring(with: m.range).trimmed
            let cur = calendar.component(.weekday, from: today)
            var delta: Int
            if mod == "last" || (mod != "next" && direction == .past) { delta = -((cur - wd + 7) % 7); if delta == 0 { delta = -7 } }
            else { delta = (wd - cur + 7) % 7; if delta == 0 && mod == "next" { delta = 7 } }
            day = calendar.date(byAdding: .day, value: delta, to: today)
        }

        // which time
        var minutes: Int? = nil; var explicit = false; var timePhrase = ""
        if let m = Self.clock.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) {
            func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
            if let h = g(1).flatMap(Int.init), (1...12).contains(h) {
                let mm = g(2).flatMap(Int.init) ?? 0; let pm = (g(3) ?? "").hasPrefix("p")
                minutes = ((h % 12) + (pm ? 12 : 0)) * 60 + mm; explicit = true; timePhrase = ns.substring(with: m.range)
            } else if let h = g(4).flatMap(Int.init), (0...23).contains(h) {
                let mm = g(5).flatMap(Int.init) ?? 0
                minutes = h * 60 + mm; explicit = true; timePhrase = ns.substring(with: m.range)
                if h <= 12 && h >= 1 { return resolveAmbiguous(hour: h, minute: mm, day: day, now: now, direction: direction, phrase: (dayPhrase + " " + timePhrase).trimmed) }
            } else if let h = g(6).flatMap(Int.init), let mm = g(7).flatMap(Int.init) {
                minutes = h * 60 + mm; explicit = true; timePhrase = ns.substring(with: m.range)
            }
        }
        if minutes == nil {
            for (w, h, mm) in Self.parts where s.range(of: #"\b"# + w + #"\b"#, options: .regularExpression) != nil {
                minutes = h * 60 + mm; timePhrase = w; break
            }
        }
        guard day != nil || minutes != nil else { return nil }
        let base = day ?? today
        var date = at(base, (minutes ?? 12 * 60) / 60, (minutes ?? 12 * 60) % 60) ?? base
        if day == nil, let _ = minutes {
            // only a time or part of day: the most recent (log) or next (appointment) occurrence
            if direction == .past, date > now { date = calendar.date(byAdding: .day, value: -1, to: date) ?? date }
            if direction == .future, date < now { date = calendar.date(byAdding: .day, value: 1, to: date) ?? date }
        }
        if minutes == nil { date = base }     // a day with no time: the start of that day, flagged as not explicit
        return Result(date: date, explicitTime: explicit, phrase: (dayPhrase + " " + timePhrase).trimmed)
    }

    private func resolveAmbiguous(hour: Int, minute: Int, day: Date?, now: Date, direction: Direction, phrase: String) -> Result? {
        let base = day ?? startOfDay(now)
        let candidates = [hour % 12, hour % 12 + 12].compactMap { at(base, $0, minute) }
        guard day == nil else {
            // a named day: appointments lean to daytime (8 to 19), logs to the nearest earlier slot on that day
            let pick = candidates.first { calendar.component(.hour, from: $0) >= 8 && calendar.component(.hour, from: $0) <= 19 } ?? candidates[0]
            return Result(date: pick, explicitTime: true, phrase: phrase)
        }
        switch direction {
        case .past:
            let past = candidates.filter { $0 <= now }.max()
            let pick = past ?? calendar.date(byAdding: .day, value: -1, to: candidates.max()!)!
            return Result(date: pick, explicitTime: true, phrase: phrase)
        case .future:
            let fut = candidates.filter { $0 > now }.min()
            let pick = fut ?? calendar.date(byAdding: .day, value: 1, to: candidates.min()!)!
            return Result(date: pick, explicitTime: true, phrase: phrase)
        }
    }

    func amount(_ s: String) -> Double {
        if s.hasPrefix("half") { return 0.5 }
        return Double(s) ?? Double(Self.wordNum[s] ?? 1)
    }
}
