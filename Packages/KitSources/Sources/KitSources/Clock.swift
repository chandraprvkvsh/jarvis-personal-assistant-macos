import Foundation

public struct PythonCrash: Error, Equatable, CustomStringConvertible {
    public let kind: String
    public var description: String { "Python \(kind)" }
}

/// A naive datetime (whole seconds): seconds since 0001-01-01T00:00:00, always within Python's datetime range.
struct Naive: Comparable, Hashable {
    let s: Int
    static let daysTo1970 = 719_162  // days from 0001-01-01 to 1970-01-01
    static let maxS = 3_652_059 * 86_400 + 86_399  // 9999-12-31T23:59:59

    static func < (a: Naive, b: Naive) -> Bool { a.s < b.s }

    /// days since 1970-01-01 for a proleptic Gregorian date (no validation)
    static func daysFromCivil(_ y: Int, _ m: Int, _ d: Int) -> Int {
        let yy = m <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func civil(fromDays z0: Int) -> (y: Int, m: Int, d: Int) {
        let z = z0 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    static func isLeap(_ y: Int) -> Bool { y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) }
    static func daysIn(_ y: Int, _ m: Int) -> Int { [31, isLeap(y) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1] }

    /// datetime(y, m, d, H, M, S): nil where Python raises ValueError.
    static func make(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ sec: Int = 0) -> Naive? {
        guard (1...9999).contains(y), (1...12).contains(m), (1...daysIn(y, m)).contains(d), (0...23).contains(h), (0...59).contains(mi), (0...59).contains(sec) else { return nil }
        return Naive(s: (daysFromCivil(y, m, d) + daysTo1970) * 86_400 + h * 3600 + mi * 60 + sec)
    }

    /// date(y, m, d) + time: Python raises ValueError for a year outside 1..9999 (the expansion can walk past 9999).
    static func combine(_ y: Int, _ m: Int, _ d: Int, timeOfDay t: Int) throws -> Naive {
        guard (1...9999).contains(y) else { throw PythonCrash(kind: "ValueError") }
        return Naive(s: (daysFromCivil(y, m, d) + daysTo1970) * 86_400 + t)
    }

    var days: Int { s / 86_400 - 0 }  // days since 0001-01-01 (s is never negative)
    var timeOfDay: Int { s % 86_400 }
    var date: (y: Int, m: Int, d: Int) { Naive.civil(fromDays: days - Naive.daysTo1970) }
    var year: Int { date.y }
    var month: Int { date.m }
    var day: Int { date.d }
    /// Monday = 0 (datetime.weekday())
    var weekday: Int { (days + 0) % 7 }  // 0001-01-01 is a Monday

    /// start + timedelta(seconds:): OverflowError outside the datetime range.
    func adding(_ seconds: Int) throws -> Naive {
        let (v, o) = s.addingReportingOverflow(seconds)
        guard !o, v >= 0, v <= Naive.maxS else { throw PythonCrash(kind: "OverflowError") }
        return Naive(s: v)
    }

    /// midnight of the same day
    var midnight: Naive { Naive(s: days * 86_400) }
}

/// One tzinfo object. Identity (`is`) is the key: Python caches ZoneInfo(key), so equal keys are the same object.
struct Zone: Equatable {
    let key: String  // "UTC" = datetime.UTC; otherwise "tz:<name>"
    let tz: TimeZone?

    static let utc = Zone(key: "UTC", tz: nil)

    func offset(atUTC u: Int) -> Int {
        guard let tz else { return 0 }
        return tz.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(u - Naive.daysTo1970 * 86_400)))
    }

    /// utcoffset() of a wall time with fold=0: the offset in force BEFORE a transition (gap or overlap).
    func offset(wall w: Int) -> Int {
        guard tz != nil else { return 0 }
        let o1 = offset(atUTC: w - 86_400), o2 = offset(atUTC: w + 86_400)
        if o1 == o2 { return o1 }
        let v1 = offset(atUTC: w - o1) == o1, v2 = offset(atUTC: w - o2) == o2
        if v2 && !v1 { return o2 }
        return o1
    }
}

/// An aware datetime: a wall time and its zone.
struct ZDT {
    let wall: Naive
    let zone: Zone

    /// the instant as seconds in the naive epoch, without range checks (what comparisons use)
    var utcRaw: Int { wall.s - zone.offset(wall: wall.s) }

    /// `.astimezone(UTC)`: OverflowError when the result leaves 1..9999.
    func utcChecked() throws -> Int {
        let u = utcRaw
        guard u >= 0, u <= Naive.maxS else { throw PythonCrash(kind: "OverflowError") }
        return u
    }

    /// `.astimezone(zone)` from an instant
    static func fromUTC(_ u: Int, _ zone: Zone) throws -> ZDT {
        let w = u + zone.offset(atUTC: u)
        guard w >= 0, w <= Naive.maxS else { throw PythonCrash(kind: "OverflowError") }
        return ZDT(wall: Naive(s: w), zone: zone)
    }

    /// aware + timedelta: wall arithmetic, same zone
    func adding(_ seconds: Int) throws -> ZDT { ZDT(wall: try wall.adding(seconds), zone: zone) }

    /// a < b, a == b, a - b as Python does them
    static func lt(_ a: ZDT, _ b: ZDT) -> Bool { a.zone == b.zone ? a.wall < b.wall : a.utcRaw < b.utcRaw }
    static func eq(_ a: ZDT, _ b: ZDT) -> Bool { a.zone == b.zone ? a.wall == b.wall : a.utcRaw == b.utcRaw }
    static func diff(_ a: ZDT, _ b: ZDT) -> Int { a.zone == b.zone ? a.wall.s - b.wall.s : a.utcRaw - b.utcRaw }
}
