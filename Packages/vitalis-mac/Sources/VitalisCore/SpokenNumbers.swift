import Foundation

enum SpokenNumbers {
    private static let small = ["zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
                                "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
    private static let word = "(?:" + (Array(small.keys) + Array(tens.keys) + ["hundred"]).sorted { $0.count > $1.count }.joined(separator: "|") + ")"
    /// At most six words: "one hundred and twenty point five".
    private static let number = word + #"(?:(?:[ -]| and (?=\#(word)\b))"# + word + "){0,3}"
    private static let half = #"(?: and a half| point (?:zero|one|two|three|four|five|six|seven|eight|nine))?"#
    private static let unit = #"(?:hours?|hrs?|min(?:ute)?s?|km|kms|k|kilomet(?:re|er)s?|miles?|steps|kgs?|kilos?|lbs?|pounds?|mg|mcg|ml|iu|units?|degrees?|percent|%|bpm)\b"#
    private static func rx(_ p: String) -> NSRegularExpression { RuleParser.rx(p) }
    private static let measured = rx(#"\b("# + number + half + #")(?= (?:more )?"# + unit + ")")
    private static let rated = rx(#"\b("# + number + #") out of (five|ten|\d{1,2})\b"#)
    private static let pressure = rx(#"\b("# + number + #") over ("# + number + #")\b"#)
    private static let ofPressure = rx(#"\b(?:bp|blood pressure)\b"#)
    private static let named = rx(#"\b((?:pulse|heart rate|weight|weighed|weigh|temperature|temp|sugar|glucose|oxygen|spo2)(?: (?:is|was|at|of|level|now|around|about|today)){0,3}) ("# + number + half + #")\b"#)
    private static let nights = rx(#"\b(slept from) ("# + number + #")((?: ?[ap]m)?) (to|till|until) ("# + number + #")\b"#)
    private static let anHourAndAHalf = rx(#"\b(?:an|one) hour and a half\b"#), halfAnHour = rx(#"\bhalf (?:an|a) hour\b"#)

    static func digits(in s: String) -> String {
        guard s.count <= 5000 else { return s }
        var t = change(s, anHourAndAHalf) { _ in "90 minutes" }
        t = change(t, halfAnHour) { _ in "30 minutes" }
        if RuleParser.first(ofPressure, in: t) != nil { t = change(t, pressure) { g in read(g[1], pairs: true).flatMap { a in read(g[2]).map { "\(a) over \($0)" } } } }
        t = change(t, rated) { g in read(g[1]).map { "\($0) out of \(read(g[2]) ?? g[2])" } }
        t = change(t, measured) { read($0[1]) }
        t = change(t, named) { g in read(g[2], pairs: true).map { "\(g[1]) \($0)" } }
        return change(t, nights) { g in read(g[2]).flatMap { a in read(g[5]).map { "\(g[1]) \(a)\(g[3]) \(g[4]) \($0)" } } }
    }

    static func read(_ s: String, pairs: Bool = false) -> String? {
        var w = s.lowercased().replacingOccurrences(of: "-", with: " ").split(separator: " ").map(String.init), tail = ""
        if w.suffix(3) == ["and", "a", "half"] { w.removeLast(3); tail = ".5" }
        else if w.count > 2, w[w.count - 2] == "point", let d = small[w[w.count - 1]], d < 10 { w.removeLast(2); tail = ".\(d)" }
        w.removeAll { $0 == "and" }
        var hundreds = 0, rest: Int?, sawTens = false
        for (i, x) in w.enumerated() {
            if x == "hundred" { guard i == 1, let r = rest, (1...9).contains(r) else { return nil }; hundreds = r * 100; rest = nil; sawTens = false }
            else if let v = tens[x] {
                if let r = rest { guard pairs, hundreds == 0, !sawTens, (1...9).contains(r), i == 1 else { return nil }; hundreds = r * 100 }
                rest = v; sawTens = true
            } else if let v = small[x] {
                if let r = rest {
                    if sawTens, (1...9).contains(v) { rest = r + v; sawTens = false } else if pairs, hundreds == 0, i == 1, (1...9).contains(r), v >= 10 { hundreds = r * 100; rest = v } else { return nil }
                } else { rest = v }
            } else { return nil }
        }
        guard hundreds > 0 || rest != nil else { return nil }
        return String(hundreds + (rest ?? 0)) + tail
    }

    private static func change(_ s: String, _ r: NSRegularExpression, _ f: ([String]) -> String?) -> String {
        let ns = s as NSString; var out = "", at = 0
        for m in r.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let g = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
            guard let new = f(g) else { continue }
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at)) + new
            at = m.range.location + m.range.length
        }
        return out + ns.substring(from: at)
    }
}
