import Foundation

/// Small numbers as people say them and as the recogniser writes them.
enum SpokenNumbers {
    static let ones = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen",
                       "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50]

    /// "7", "seven", "45", "forty five", "forty-five". Nothing above 999.
    static func value(_ words: [String]) -> Int? {
        let w = words.flatMap { $0.split(separator: "-").map(String.init) }
        if w.count == 1 {
            if let i = ones.firstIndex(of: w[0]) { return i }
            if let t = tens[w[0]] { return t }
            return isDigits(w[0]) && w[0].count <= 3 ? Int(w[0]) : nil
        }
        if w.count == 2, let t = tens[w[0]], let o = ones.firstIndex(of: w[1]), (1...9).contains(o) { return t + o }
        return nil
    }

    static func isDigits(_ s: String) -> Bool { !s.isEmpty && s.utf8.allSatisfy { (48...57).contains($0) } }

    /// One word of a number.
    static func isNumberWord(_ w: String) -> Bool { value([w]) != nil || isDigits(w) }
}

/// A time of day as spoken. "Five" does not say which half of the day.
public struct ClockTime: Equatable, Sendable {
    public var hour: Int
    public var minute: Int
    public var isAmbiguous: Bool

    public init(hour: Int, minute: Int, isAmbiguous: Bool = false) { self.hour = hour; self.minute = minute; self.isAmbiguous = isAmbiguous }

    /// The first moment after `now` that shows this time; for "five", whichever of 5:00 and 17:00 comes first.
    public func next(after now: Date, in zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let hours = isAmbiguous ? [hour % 12, hour % 12 + 12] : [hour]
        return hours.compactMap {
            calendar.nextDate(after: now, matching: DateComponents(hour: $0, minute: minute, second: 0), matchingPolicy: .nextTime)
        }.min()
    }

    /// Bare words ("5:30", "half", "past", "p.m").
    static func parse(_ words: [String]) -> ClockTime? {
        var w = words
        if w == ["noon"] || w == ["midday"] { return ClockTime(hour: 12, minute: 0) }
        if w == ["midnight"] { return ClockTime(hour: 0, minute: 0) }

        var afternoon: Bool?
        for (tail, pm) in [(["in", "the", "morning"], false), (["in", "the", "afternoon"], true), (["in", "the", "evening"], true), (["at", "night"], true)]
        where w.count > tail.count && Array(w.suffix(tail.count)) == tail {
            afternoon = pm; w.removeLast(tail.count); break
        }
        if afternoon == nil, let last = w.last {
            for (mark, pm) in [("am", false), ("a.m", false), ("pm", true), ("p.m", true)] where last.hasSuffix(mark) {
                afternoon = pm
                w.removeLast()
                let glued = String(last.dropLast(mark.count))
                if !glued.isEmpty { w.append(glued) }
                break
            }
        }
        if w.last == "o'clock" || w.last == "oclock" { w.removeLast() }

        guard let (h, m) = hourMinute(w), (0...23).contains(h), (0...59).contains(m) else { return nil }
        if let afternoon {
            guard (1...12).contains(h) else { return nil }
            return ClockTime(hour: h % 12 + (afternoon ? 12 : 0), minute: m)
        }
        return ClockTime(hour: h, minute: m, isAmbiguous: (1...12).contains(h))
    }

    private static func hourMinute(_ w: [String]) -> (Int, Int)? {
        if w.count == 1 {
            let parts = w[0].split(whereSeparator: { $0 == ":" || $0 == "." }).map(String.init)
            if parts.count == 2, parts.allSatisfy(SpokenNumbers.isDigits), parts[0].count <= 2, parts[1].count == 2 { return (Int(parts[0])!, Int(parts[1])!) }
        }
        // "half past five", "ten (minutes) to six"
        if let i = w.firstIndex(where: { $0 == "past" || $0 == "to" }), i > 0, let h = SpokenNumbers.value(Array(w[(i + 1)...])), (1...12).contains(h) {
            var left = Array(w[..<i])
            if left.last == "minutes" { left.removeLast() }
            if left.first == "a", left.count == 2 { left.removeFirst() }
            let m = left == ["half"] ? 30 : left == ["quarter"] ? 15 : SpokenNumbers.value(left)
            guard let m, (1...59).contains(m) else { return nil }
            return w[i] == "past" ? (h, m) : (h == 1 ? 12 : h - 1, 60 - m)
        }
        if let h = SpokenNumbers.value(w) { return (h, 0) }
        // "five thirty"
        if w.count > 1, let h = SpokenNumbers.value([w[0]]), let m = SpokenNumbers.value(Array(w.dropFirst())), m >= 10 { return (h, m) }
        return nil
    }
}
