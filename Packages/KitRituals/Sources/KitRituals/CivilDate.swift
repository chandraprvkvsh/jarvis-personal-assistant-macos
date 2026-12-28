// A proleptic-Gregorian calendar date with Python `datetime.date` semantics (year 1...9999, Monday = weekday 0), no time zone.

import Foundation

public struct CivilDate: Equatable, Comparable, Hashable, Sendable {
    public let year: Int, month: Int, day: Int

    public init?(_ y: Int, _ m: Int, _ d: Int) {
        guard (1...9999).contains(y), (1...12).contains(m), d >= 1, d <= CivilDate.daysIn(y, m) else { return nil }
        year = y; month = m; day = d
    }

    static func isLeap(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }
    static func daysIn(_ y: Int, _ m: Int) -> Int { [31, isLeap(y) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1] }

    /// Days since 1970-01-01 (Howard Hinnant's algorithm).
    public var epochDays: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    public static func fromEpochDays(_ z0: Int) -> CivilDate? {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        return CivilDate(y, m, d)
    }

    /// Monday = 0 ... Sunday = 6 (1970-01-01 was a Thursday).
    public var weekday: Int { ((epochDays + 3) % 7 + 7) % 7 }

    public func adding(days n: Int) -> CivilDate? { CivilDate.fromEpochDays(epochDays + n) }
    public static func - (a: CivilDate, b: CivilDate) -> Int { a.epochDays - b.epochDays }
    public static func < (a: CivilDate, b: CivilDate) -> Bool { a.epochDays < b.epochDays }

    public var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }

    /// date.fromisoformat for the strict `YYYY-MM-DD` shape with ASCII digits; nil otherwise.
    public static func fromISO(_ s: String) -> CivilDate? {
        let u = Array(s.unicodeScalars)
        guard u.count == 10, u[4] == "-", u[7] == "-" else { return nil }
        func num(_ r: Range<Int>) -> Int? {
            var v = 0
            for i in r { guard u[i].value >= 48, u[i].value <= 57 else { return nil }; v = v * 10 + Int(u[i].value - 48) }
            return v
        }
        guard let y = num(0..<4), let m = num(5..<7), let d = num(8..<10) else { return nil }
        return CivilDate(y, m, d)
    }

    /// Monday of this date's week (ISO string), like `week_start_of`.
    public var weekStart: String { adding(days: -weekday)!.iso }

    /// The local calendar date, hour and minute of an epoch in a zone (fractions floored).
    public static func local(_ epoch: Double, _ tz: TimeZone) -> (date: CivilDate, hour: Int, minute: Int) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: epoch.rounded(.down)))
        return (CivilDate(c.year ?? 1, c.month ?? 1, c.day ?? 1) ?? CivilDate(1970, 1, 1)!, c.hour ?? 0, c.minute ?? 0)
    }
}
