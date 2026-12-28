import Foundation

/// "Stop listening for an hour", "... until five". Only restricts, so it needs no confirmation.
public enum ListeningPause: Equatable, Sendable {
    case duration(TimeInterval)
    case until(ClockTime)

    static let longest: TimeInterval = 24 * 3600

    /// The words after "stop listening", beginning with "for" or "until".
    static func parse(_ words: [String]) -> ListeningPause? {
        guard let first = words.first else { return nil }
        let rest = Array(words.dropFirst())
        return first == "for" ? seconds(rest).map(ListeningPause.duration) : ClockTime.parse(rest).map(ListeningPause.until)
    }

    private static let units: [String: TimeInterval] = [
        "second": 1, "seconds": 1, "minute": 60, "minutes": 60, "min": 60, "mins": 60, "hour": 3600, "hours": 3600,
    ]
    private static let counts: [([String], Double)] = [
        (["a", "quarter", "of", "an"], 0.25), (["quarter", "of", "an"], 0.25), (["a", "couple", "of"], 2), (["half", "an"], 0.5), (["half", "a"], 0.5),
        (["a", "half"], 0.5), (["a"], 1), (["an"], 1),
    ]
    private static let andAHalf = ["and", "a", "half"]

    /// "an hour and 20 minutes", "two and a half hours", "half an hour". Nil when a word is not understood or it is over a day.
    private static func seconds(_ words: [String]) -> TimeInterval? {
        var w = words
        if w.starts(with: ["the", "next"]) { w.removeFirst(2) }
        if w.first == "about" || w.first == "around" { w.removeFirst() }
        if w.count > 2, w.suffix(2) == ["or", "so"] { w.removeLast(2) }
        var total: TimeInterval = 0
        while !w.isEmpty {
            guard var n = takeCount(&w) else { return nil }
            if w.starts(with: andAHalf), w.count > 3 { n += 0.5; w.removeFirst(3) }
            guard let unit = w.first.flatMap({ units[$0] }) else { return nil }
            w.removeFirst()
            if w == andAHalf { n += 0.5; w = [] }
            total += n * unit
            if w.first == "and" {
                w.removeFirst()
                if w.isEmpty { return nil }
            }
        }
        return total > 0 && total <= longest ? total : nil
    }

    private static func takeCount(_ w: inout [String]) -> Double? {
        for (words, n) in counts where w.starts(with: words) { w.removeFirst(words.count); return n }
        for k in [2, 1] where w.count > k {
            if let n = SpokenNumbers.value(Array(w.prefix(k))) { w.removeFirst(k); return Double(n) }
        }
        let parts = (w.first ?? "").split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 2, parts.allSatisfy({ SpokenNumbers.isDigits($0) && $0.count <= 3 }) { return Double(w.removeFirst()) }
        return nil
    }

    // MARK: what Jarvis says

    /// Built from parsed numbers only, never from heard text. `end` is needed for `until`.
    func line(until end: Date?, in zone: TimeZone) -> String {
        let span: String
        switch self {
        case .duration(let s): span = "for " + Self.spoken(s)
        case .until(let c):
            var hour = c.hour, minute = c.minute
            if let end {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                hour = calendar.component(.hour, from: end); minute = calendar.component(.minute, from: end)
            }
            let h = hour % 12 == 0 ? 12 : hour % 12
            let m = minute == 0 ? "" : minute < 10 ? ":0\(minute)" : ":\(minute)"
            span = "until \(h)\(m) \(hour < 12 ? "AM" : "PM")"
        }
        return "Okay, I stopped listening \(span). The hotkey still works."
    }

    private static func spoken(_ s: TimeInterval) -> String {
        let all = Int(s.rounded())
        let parts = [(all / 3600, "hour"), (all % 3600 / 60, "minute"), (all % 60, "second")].filter { $0.0 > 0 }
            .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return parts.joined(separator: " and ")
    }
}
