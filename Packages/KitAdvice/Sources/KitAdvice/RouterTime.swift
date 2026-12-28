import Foundation

public enum RouterTime {
    typealias D = RuleData.Router

    static let dayTail = Rx(D._DAY_TAIL)
    static let timeTail = Rx(D._TIME_TAIL)
    static let ordTail = Rx(D._ORD_TAIL)
    static let dayHead = Rx(D._DAY_HEAD)
    static let hiClockRx = Rx(D._HI_CLOCK_RE)
    static let rel = Rx(D._REL)
    static let clockRx = Rx(D._CLOCK)
    static let ws = Rx("\\s+")
    static let isoDate = Rx("\\d{4}-\\d{2}-\\d{2}")
    static let inDays = Rx("in (" + D._NUMW + ") (day|days|week|weeks)")
    static let ordinal = Rx("(?:the )?(\\d{1,2})(?:st|nd|rd|th)")
    static let weekday = Rx("(?:next |on |this )?(" + D._WEEKDAYS.joined(separator: "|") + ")")
    static let number = Rx("\\d+(?:\\.\\d+)?")
    static let laterTail = Rx("\\b(?:baad|later|mein|me)$", ci: true)
    static let numWords: [String: Int] = Dictionary(D._NUMWORDS, uniquingKeysWith: { a, _ in a })
    static let hiNum: [String: Int] = Dictionary(D._HI_NUM, uniquingKeysWith: { a, _ in a })
    static let dpDefault: [String: String] = Dictionary(D._DP_DEFAULT, uniquingKeysWith: { a, _ in a })
    static let clockWords: [String: String] = Dictionary(D._CLOCK_WORDS, uniquingKeysWith: { a, _ in a })
    static let unitWords: [String: Int] = Dictionary(D._NUM_WORDS, uniquingKeysWith: { a, _ in a })
    static let tensWords: [String: Int] = Dictionary(D._TENS_WORDS, uniquingKeysWith: { a, _ in a })
    static let wordsToDigitsRx = Rx(
        "\\b(" + (D._TENS_WORDS.map { $0.0 } + D._NUM_WORDS.map { $0.0 }).joined(separator: "|")
            + ")(?:[ -](one|two|three|four|five|six|seven|eight|nine))?\\b(?= ?(?:m|min|mins|minutes?|h|hr|hrs|hours?)\\b)")
    static let halfHour = Rx("^half (?:an |a )?hour$")
    static let oneHour = Rx("^(?:an?|one) hour$")
    static let hoursMinutes = Rx("^" + D._NUM + " ?" + D._UNIT_H + "(?: (?:and )?" + D._NUM + " ?" + D._UNIT_M + "?)?$")
    static let minutesOnly = Rx("^" + D._NUM + " ?" + D._UNIT_M + "$")

    static func ns(_ s: String) -> NSString { s as NSString }
    static func head(_ s: String, _ utf16End: Int) -> String { ns(s).substring(to: utf16End) }
    static func tail(_ s: String, _ utf16Start: Int) -> String { ns(s).substring(from: utf16Start) }

    /// parse_date(word, today) -> ISO date or nil.
    public static func parseDate(_ word: String, today: LocalDate) -> String? {
        let w = ws.sub(Py.lower(Py.strip(word)), with: " ")
        if ["today", "tonight", "aaj"].contains(w) { return today.iso }
        if ["tomorrow", "tmrw", "tmw", "kal"].contains(w) { return today.adding(days: 1).iso }
        if ["day after tomorrow", "parso", "parson"].contains(w) { return today.adding(days: 2).iso }
        if w == "next week" { return today.adding(days: 7).iso }
        if isoDate.fullmatch(w) != nil { return LocalDate(iso: w)?.iso }
        if let m = inDays.fullmatch(w), let g1 = m.group(1), let g2 = m.group(2) {
            let n = numWords[g1].flatMap { $0 != 0 ? $0 : nil } ?? Int(g1) ?? 0
            return today.adding(days: n * (g2.hasPrefix("week") ? 7 : 1)).iso
        }
        if let m = ordinal.fullmatch(w), let g = m.group(1), let n = Int(g) {
            var y = today.year, mo = today.month
            for _ in 0..<14 {
                if n >= 1 && n <= LocalDate.daysIn(y, mo) && LocalDate(y, mo, n) >= today { return LocalDate(y, mo, n).iso }
                if mo == 12 { y += 1; mo = 1 } else { mo += 1 }
            }
            return nil
        }
        if let m = weekday.fullmatch(w), let g = m.group(1), let idx = D._WEEKDAYS.firstIndex(of: g) {
            var delta = ((idx - today.weekday) % 7 + 7) % 7
            if delta == 0 { delta = 7 }
            return today.adding(days: delta).iso
        }
        return nil
    }

    /// split_when(body, today) -> (title, ISO due date or nil, time phrase or nil).
    public static func splitWhen(_ body: String, today: LocalDate) -> (String, String?, String?) {
        var text = Py.strip(body)
        var due: String? = nil
        var when: String? = nil
        for _ in 0..<3 {
            if let t = timeTail.search(text), when == nil {
                when = Py.strip(t.group(1) ?? "")
                text = Py.strip(head(text, t.start))
                continue
            }
            if let o = ordTail.search(text), due == nil, !Py.strip(head(text, o.start)).isEmpty {
                if let parsed = parseDate(o.group(1) ?? "", today: today) {
                    due = parsed
                    text = Py.strip(head(text, o.start))
                    continue
                }
            }
            if let d = dayTail.search(text), due == nil, !Py.strip(head(text, d.start)).isEmpty {
                due = parseDate(d.group(1) ?? "", today: today)
                text = Py.strip(head(text, d.start))
                continue
            }
            if let h = dayHead.match(text), due == nil, !Py.strip(tail(text, h.end)).isEmpty {
                due = parseDate(h.group(1) ?? "", today: today)
                text = Py.strip(tail(text, h.end))
                continue
            }
            break
        }
        if when != nil && due == nil { due = today.iso }
        return (text, due, when)
    }

    static func numWord(_ tok: String) -> Double? {
        let t = Py.lower(tok)
        if number.fullmatch(t) != nil { return Double(t) }
        if t == "a" || t == "an" { return 1.0 }
        if t == "aadha" || t == "aadhe" || t == "adha" || t.hasPrefix("half") { return 0.5 }
        if t == "dedh" { return 1.5 }
        if t == "dhai" { return 2.5 }
        if let v = numWords[t] { return Double(v) }
        if let v = hiNum[t] { return Double(v) }
        return nil
    }

    /// _hi_clock: "7" + shaam -> 19:00.
    static func hiClock(_ n0: String, half: Bool, dp dp0: String?) -> String? {
        let n = Py.lower(n0)
        if n == "dedh" { return "13:30" }
        if n == "dhai" { return "14:30" }
        var h: Int, mi = 0
        if n.contains(":") {
            let p = n.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard let hh = Int(p[0]), let mm = Int(p[1]) else { return nil }
            h = hh; mi = mm
        } else {
            guard let v = numWord(n) else { return nil }
            h = Int(v)
        }
        if half { mi = 30 }
        if h > 23 || mi > 59 { return nil }
        let dp = Py.lower(dp0 ?? "")
        if dp == "subah" || dp == "savere" {
            h = h == 12 ? 0 : h
        } else if dp == "dopahar" {
            h = h == 12 ? h : (1...6).contains(h) ? h + 12 : h
        } else if dp == "shaam" || dp == "sham" {
            h = (1...11).contains(h) ? h + 12 : h
        } else if dp == "raat" {
            h = (6...11).contains(h) ? h + 12 : (h == 12 ? 0 : h)
        } else if (1...6).contains(h) {
            h += 12
        }
        return String(format: "%02d:%02d", h, mi)
    }

    static func joinRest(_ text: String, _ m: RxMatch) -> String {
        Py.strip(Py.split(head(text, m.start) + " " + tail(text, m.end)).joined(separator: " "), " ,.:;-")
    }

    public static func splitReminderWhen(_ body: String, today: LocalDate?, now: WallClock) -> (String, String?, String?) {
        let baseDay = today ?? now.date
        let text = Py.split(body).joined(separator: " ")
        for m in rel.finditer(text) {
            guard let nTok = m.group("n"), let n = numWord(nTok) else { continue }
            let whole = m.text
            if !(Py.lower(whole).hasPrefix("in ") || laterTail.search(whole) != nil) { continue }
            let unit = Py.lower(m.group("u") ?? "")
            let perUnit: Double = unit.hasPrefix("min") ? 60_000_000 : 3_600_000_000
            let delta = Int64((n * perUnit).rounded(.toNearestOrEven))
            if delta > 72 * 3_600_000_000 || delta <= 0 { continue }
            let at = WallClock(date: baseDay, micros: now.micros).adding(micros: delta)
            return (joinRest(text, m), at.date.iso, at.hhmm)
        }
        for m in hiClockRx.finditer(text) {
            let dp = m.group("dp1") ?? m.group("dp2")
            let n = m.group("n")
            if (n ?? "").isEmpty && (dp ?? "").isEmpty { continue }
            let clock: String?
            if let n = n, !n.isEmpty {
                clock = hiClock(n, half: !(m.group("half") ?? "").isEmpty, dp: dp)
            } else {
                clock = dpDefault[Py.lower(dp ?? "")]
            }
            guard let clk = clock else { continue }
            var rest = joinRest(text, m)
            var due: String? = nil
            if let day = m.group("day"), !day.isEmpty { due = parseDate(day, today: baseDay) }
            if due == nil {
                let r = splitWhen(rest, today: baseDay)
                rest = r.0
                due = r.1
            }
            if due == nil {
                due = baseDay.iso
                let p = clk.split(separator: ":")
                let at = WallClock(date: baseDay, hour: Int(p[0]) ?? 0, minute: Int(p[1]) ?? 0)
                let d = Py.lower(dp ?? "")
                if at <= now && (d == "subah" || d == "savere") { due = baseDay.adding(days: 1).iso }
            }
            return (rest, due, clk)
        }
        let (title, due, when) = splitWhen(text, today: today ?? now.date)
        let clock = when.flatMap { parseClock($0) }
        return (title, due, clock)
    }

    /// parse_clock("at 4") -> "16:00".
    public static func parseClock(_ phrase: String) -> String? {
        guard let m = clockRx.match(Py.strip(phrase)) else { return nil }
        if let w = m.group(4), !w.isEmpty { return clockWords[Py.lower(w)] }
        guard var h = Int(m.group(1) ?? "") else { return nil }
        let mi = Int(m.group(2) ?? "") ?? 0
        let ap = Py.replace(Py.lower(m.group(3) ?? ""), ".", "")
        if mi > 59 || h > 23 || (!ap.isEmpty && !(1...12).contains(h)) { return nil }
        if ap == "pm" && h < 12 { h += 12 } else if ap == "am" && h == 12 { h = 0 } else if ap.isEmpty && (1...6).contains(h) { h += 12 }
        return String(format: "%02d:%02d", h, mi)
    }

    static func wordsToDigits(_ t: String) -> String {
        wordsToDigitsRx.sub(t) { m in
            let a = m.group(1) ?? "", b = m.group(2)
            if let tens = tensWords[a] { return String(tens + ((b.flatMap { unitWords[$0] }) ?? 0)) }
            return String(unitWords[a] ?? 0)
        }
    }

    /// parse_duration("1 hour 30 minutes") -> 90.
    public static func parseDuration(_ text: String) -> Int? {
        let t = wordsToDigits(Py.strip(Py.lower(text)))
        if halfHour.match(t) != nil { return 30 }
        if oneHour.match(t) != nil { return 60 }
        if let m = hoursMinutes.match(t), let a = Double(m.group(1) ?? "") {
            let b = Double(m.group(2) ?? "") ?? 0
            return Int((a * 60 + b).rounded(.toNearestOrEven))
        }
        if let m = minutesOnly.match(t), let a = Double(m.group(1) ?? "") { return Int(a.rounded(.toNearestOrEven)) }
        return nil
    }
}
