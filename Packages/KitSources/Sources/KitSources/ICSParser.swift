import Foundation

public struct ICSError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ m: String) { message = m }
    public var description: String { message }
}

public enum ICSLimits {
    public static let maxFileBytes = 2 * 1024 * 1024
    public static let maxFiles = 50
    public static let maxLines = 100_000
    public static let maxLineChars = 20_000
    public static let maxEvents = 5_000
    public static let maxSteps = 5_000
    public static let maxFileSteps = 200_000
    /// seconds of expansion per `events()` call; past it the result is partial and the status says so
    public static let timeBudget = 1.5
    public static let maxPerEvent = 60
    public static let maxItems = 200
    public static let windowDays = 14
    public static let titleChars = 200
}

struct Prop {
    let value: String
    let params: [String: String]
}

struct VEvent {
    var props: [String: [Prop]] = [:]
    func one(_ name: String) -> Prop? { props[name]?.first }
}

/// A parsed calendar: its events, ready for expansion. Opaque to callers.
public struct ParsedCalendar {
    let events: [VEvent]
    public var eventCount: Int { events.count }
}

enum When {
    case date(Naive)  // midnight of the date
    case dateTime(Naive, Kind)
    enum Kind: Equatable { case utc, tzid(String), floating }
    var naive: Naive { switch self { case let .date(n): return n; case let .dateTime(n, _): return n } }
}

enum ICS {
    static let nameRe = Rx("[A-Z0-9-]{1,60}")
    static let dateRe = Rx("^\\d{8}$")
    static let dtRe = Rx("^(\\d{8})T(\\d{6})(Z?)$")
    static let durRe = Rx("^([+-])?P(?:(\\d+)W)?(?:(\\d+)D)?(?:T(?:(\\d+)H)?(?:(\\d+)M)?(?:(\\d+)S)?)?$")
    static let bydayRe = Rx("^([+-]?\\d{1,2})?(MO|TU|WE|TH|FR|SA|SU)$")
    static let freqs: Set<String> = ["SECONDLY", "MINUTELY", "HOURLY", "DAILY", "WEEKLY", "MONTHLY", "YEARLY"]
    static let ctrl = Rx("[\\x00-\\x1f\\x7f\\x{200b}-\\x{200f}\\x{202a}-\\x{202e}\\x{2060}-\\x{2069}\\x{feff}]")

    // MARK: _split_prop
    static func splitProp(_ line: String) throws -> (String, [String: String], String) {
        let sc = Array(line.unicodeScalars)
        var inQ = false
        var colon: Int?
        for (i, ch) in sc.enumerated() {
            if ch == "\"" { inQ.toggle() } else if ch == ":" && !inQ { colon = i; break }
        }
        guard let colon else { throw ICSError("a line has no ':'") }
        let head = sc[..<colon], value = Py.string(sc[(colon + 1)...])
        var parts: [String] = []
        var buf = String.UnicodeScalarView()
        inQ = false
        for ch in head {
            if ch == "\"" { inQ.toggle() }
            if ch == ";" && !inQ { parts.append(String(buf)); buf = String.UnicodeScalarView() } else { buf.append(ch) }
        }
        parts.append(String(buf))
        let name = parts[0].uppercased()
        guard nameRe.fullmatch(name) != nil else { throw ICSError("a property name is not valid") }
        var params: [String: String] = [:]
        for p in parts.dropFirst() {
            let ps = Array(p.unicodeScalars)
            guard let eq = ps.firstIndex(of: "=") else { throw ICSError("a parameter has no '='") }
            params[Py.string(ps[..<eq]).uppercased()] = Py.strip(Py.string(ps[(eq + 1)...]), "\"")
        }
        return (name, params, value)
    }

    // MARK: _unfold (lazy like the Python generator: a line is consumed before the next one is length-checked)
    static func unfold(_ text: String, _ consume: (String) throws -> Void) throws {
        let t = Py.replace(Py.replace(text, "\r\n", "\n"), "\r", "\n")
        let lines = Py.split(t, sep: "\n")
        if lines.count > ICSLimits.maxLines { throw ICSError("more than \(ICSLimits.maxLines) lines") }
        var cur: String?
        for raw in lines {
            let first = raw.unicodeScalars.first
            if (first == " " || first == "\t"), cur != nil {
                cur! += Py.slice(raw, 1)
            } else {
                if let c = cur, !c.isEmpty { try consume(c) }
                cur = raw
            }
            if let c = cur, c.unicodeScalars.count > ICSLimits.maxLineChars { throw ICSError("a line is too long") }
        }
        if let c = cur, !c.isEmpty { try consume(c) }
    }

    // MARK: parse_ics
    static func parse(_ text: String) throws -> ParsedCalendar {
        var stack: [String] = []
        var events: [VEvent] = []
        var cur: VEvent?
        var seenCal = false
        try unfold(text) { line in
            let (name, params, value) = try splitProp(line)
            if name == "BEGIN" {
                let comp = Py.strip(value).uppercased()
                if stack.isEmpty && comp != "VCALENDAR" { throw ICSError("the file does not start with BEGIN:VCALENDAR") }
                if stack.isEmpty && seenCal { throw ICSError("more than one VCALENDAR") }
                seenCal = true
                stack.append(comp)
                if stack.count > 6 { throw ICSError("components nested too deeply") }
                if comp == "VEVENT" && Array(stack.dropLast()) == ["VCALENDAR"] {
                    cur = VEvent()
                    if events.count >= ICSLimits.maxEvents { throw ICSError("more than \(ICSLimits.maxEvents) events") }
                }
                return
            }
            if name == "END" {
                let comp = Py.strip(value).uppercased()
                if stack.isEmpty || stack.last! != comp { throw ICSError("END:\(Py.prefix(comp, 20)) does not match the open component") }
                stack.removeLast()
                if comp == "VEVENT", let c = cur, stack == ["VCALENDAR"] { events.append(c); cur = nil }
                return
            }
            if stack.isEmpty { throw ICSError("content outside VCALENDAR") }
            if cur != nil && stack.last! == "VEVENT" { cur!.props[name, default: []].append(Prop(value: value, params: params)) }
        }
        if !seenCal { throw ICSError("not a calendar (no BEGIN:VCALENDAR)") }
        if let last = stack.last { throw ICSError("\(last) is never closed") }
        for ev in events {
            if ev.one("DTSTART") == nil { throw ICSError("an event has no DTSTART") }
            for key in ["DTSTART", "DTEND", "RECURRENCE-ID"] {
                if let p = ev.one(key) { _ = try parseWhen(p.value, p.params) }
            }
            for p in ev.props["EXDATE"] ?? [] {
                for v in Py.split(p.value, sep: ",") { _ = try parseWhen(v, p.params) }
            }
            if let d = ev.one("DURATION") { _ = try parseDuration(d.value) }
            if let r = ev.one("RRULE") { _ = try parseRRule(r.value) }
        }
        return ParsedCalendar(events: events)
    }

    // MARK: _parse_when
    /// datetime.strptime(digits, "%Y%m%d[%H%M%S]") as Python's regex-based _strptime accepts it: the year takes any Unicode
    /// decimal digits; month, day and hour/minute/second first characters must be ASCII (the regex spells them out).
    static func strptime(_ d: [Unicode.Scalar], withTime: Bool) -> Naive? {
        func ascii(_ c: Unicode.Scalar) -> Int? { c.value >= 48 && c.value <= 57 ? Int(c.value) - 48 : nil }
        func nd(_ c: Unicode.Scalar) -> Int? { Py.decimalValue(c) }
        guard d.count == (withTime ? 14 : 8) else { return nil }
        var y = 0
        for c in d[0..<4] { guard let v = nd(c) else { return nil }; y = y * 10 + v }
        guard let m0 = ascii(d[4]), let m1 = ascii(d[5]) else { return nil }
        guard (m0 == 1 && m1 <= 2) || (m0 == 0 && m1 >= 1) else { return nil }
        guard let d0 = ascii(d[6]), let d1v = nd(d[7]) else { return nil }
        let d1a = ascii(d[7])
        let day: Int
        if d0 == 3 { guard let b = d1a, b <= 1 else { return nil }; day = 30 + b }
        else if d0 == 1 || d0 == 2 { day = d0 * 10 + d1v }
        else if d0 == 0 { guard let b = d1a, b >= 1 else { return nil }; day = b }
        else { return nil }
        var h = 0, mi = 0, s = 0
        if withTime {
            guard let h0 = ascii(d[8]), let h1v = nd(d[9]) else { return nil }
            if h0 == 2 { guard let b = ascii(d[9]), b <= 3 else { return nil }; h = 20 + b }
            else if h0 <= 1 { h = h0 * 10 + h1v } else { return nil }
            guard let m0v = ascii(d[10]), m0v <= 5, let m1v = nd(d[11]) else { return nil }
            mi = m0v * 10 + m1v
            guard let s0 = ascii(d[12]), let s1v = nd(d[13]) else { return nil }
            if s0 == 6 { guard let b = ascii(d[13]), b <= 1 else { return nil }; s = 60 + b }
            else if s0 <= 5 { s = s0 * 10 + s1v } else { return nil }
        }
        return Naive.make(y, m0 * 10 + m1, day, h, mi, s)  // seconds 60 and 61 are refused here, as datetime() refuses them
    }

    static func parseWhen(_ value: String, _ params: [String: String]) throws -> When {
        let v = Py.strip(value)
        if (params["VALUE"] ?? "").uppercased() == "DATE" || dateRe.match(v) != nil {
            guard dateRe.match(v) != nil, let n = strptime(Array(v.unicodeScalars), withTime: false) else { throw ICSError("a date value is not valid") }
            return .date(n)
        }
        guard let m = dtRe.match(v), let a = m.group(1), let b = m.group(2), let n = strptime(Array((a + b).unicodeScalars), withTime: true) else {
            throw ICSError("a date-time value is not valid")
        }
        if !(m.group(3) ?? "").isEmpty { return .dateTime(n, .utc) }
        if let tz = params["TZID"], !tz.isEmpty { return .dateTime(n, .tzid(tz)) }
        return .dateTime(n, .floating)
    }

    // MARK: _parse_duration -> seconds
    static func parseDuration(_ value: String) throws -> Int {
        let bad = ICSError("a DURATION is not valid")
        guard let m = durRe.match(Py.strip(value)) else { throw bad }
        let groups = (2...6).map { m.group($0) ?? "" }
        guard groups.contains(where: { !$0.isEmpty }) else { throw bad }
        var total = 0
        let mult = [604_800, 86_400, 3600, 60, 1]
        var overflow = false
        for (g, k) in zip(groups, mult) where !g.isEmpty {
            guard let n = Py.intFromDigits(g.unicodeScalars) else { overflow = true; continue }
            let (p, o1) = n.multipliedReportingOverflow(by: k)
            let (t, o2) = total.addingReportingOverflow(p)
            if o1 || o2 { overflow = true } else { total = t }
        }
        if overflow || total / 86_400 > 999_999_999 { throw PythonCrash(kind: "OverflowError") }
        if m.group(1) == "-" || total > 366 * 86_400 { throw ICSError("a DURATION is negative or longer than a year") }
        return total
    }

    // MARK: _parse_rrule
    static let byCaps: [(String, Int)] = [("BYDAY", 7), ("BYMONTHDAY", 31), ("BYMONTH", 12), ("BYSETPOS", 366)]
    static let bysetposRe = Rx("[+-]?\\d{1,3}")
    static func parseRRule(_ value: String) throws -> [String: String] {
        var parts: [String: String] = [:]
        for p in Py.split(value, sep: ";") {
            let ps = Array(p.unicodeScalars)
            guard let eq = ps.firstIndex(of: "="), eq > 0 else { throw ICSError("an RRULE part is not valid") }
            parts[Py.string(ps[..<eq]).uppercased()] = Py.string(ps[(eq + 1)...]).uppercased()
        }
        for (k, cap) in byCaps {
            guard let v = parts[k] else { continue }
            var seen = Set<String>(), uniq: [String] = []
            for x in Py.split(v, sep: ",") {
                let t = Py.strip(x)
                if seen.insert(t).inserted { uniq.append(t) }
            }
            if uniq.count > cap { throw ICSError("an RRULE \(k) lists more than \(cap) values") }
            parts[k] = uniq.joined(separator: ",")
        }
        if let sp = parts["BYSETPOS"], !Py.split(sp, sep: ",").allSatisfy({ bysetposRe.fullmatch($0) != nil }) { throw ICSError("an RRULE BYSETPOS is not valid") }
        guard let f = parts["FREQ"], freqs.contains(f) else { throw ICSError("an RRULE has no valid FREQ") }
        for k in ["INTERVAL", "COUNT"] {
            guard let v = parts[k] else { continue }
            let sc = v.unicodeScalars
            let isdigit = !sc.isEmpty && sc.allSatisfy { Py.isDigit($0) }
            if !isdigit { throw ICSError("an RRULE \(k) is not valid") }
            // str.isdigit() accepts superscripts and the like; int() then raises ValueError, which nothing catches
            if !sc.allSatisfy({ Py.isDecimal($0) }) { throw PythonCrash(kind: "ValueError") }
            guard let n = Py.intFromDigits(sc), (1...10_000).contains(n) else { throw ICSError("an RRULE \(k) is not valid") }
        }
        if let u = parts["UNTIL"] { _ = try parseWhen(u, [:]) }
        if let b = parts["BYDAY"], !Py.split(b, sep: ",").allSatisfy({ bydayRe.match($0) != nil }) { throw ICSError("an RRULE BYDAY is not valid") }
        for (k, lo, hi) in [("BYMONTHDAY", -31, 31), ("BYMONTH", 1, 12)] {
            guard let v = parts[k] else { continue }
            let nums = Py.split(v, sep: ",").map { Py.int($0) }
            if nums.contains(where: { $0 == nil }) { throw ICSError("an RRULE \(k) is not valid") }
            if !nums.allSatisfy({ (lo...hi).contains($0!) && $0! != 0 }) { throw ICSError("an RRULE \(k) is not valid") }
        }
        return parts
    }
}
