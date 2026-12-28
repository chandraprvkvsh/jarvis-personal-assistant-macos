import Foundation

public struct LocalDate: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int, month: Int, day: Int

    public init(_ year: Int, _ month: Int, _ day: Int) { self.year = year; self.month = month; self.day = day }

    /// date.fromisoformat for YYYY-MM-DD (nil when not a real date).
    public init?(iso: String) {
        let p = iso.split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 3, p[0].count == 4, p[1].count == 2, p[2].count == 2,
              let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]), y >= 1, (1...12).contains(m), d >= 1, d <= LocalDate.daysIn(y, m)
        else { return nil }
        self.init(y, m, d)
    }

    public static func isLeap(_ y: Int) -> Bool { (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 }
    public static func daysIn(_ y: Int, _ m: Int) -> Int {
        [31, isLeap(y) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]
    }

    /// Days since 1970-01-01 (Howard Hinnant's days_from_civil).
    public var ordinal: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }

    public init(ordinal z0: Int) {
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        self.init(m <= 2 ? y + 1 : y, m, d)
    }

    public func adding(days n: Int) -> LocalDate { LocalDate(ordinal: ordinal + n) }

    /// Python date.weekday(): Monday 0 ... Sunday 6.
    public var weekday: Int { ((ordinal % 7) + 7 + 3) % 7 }

    public var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }
    public var description: String { iso }

    public static func < (a: LocalDate, b: LocalDate) -> Bool { a.ordinal < b.ordinal }
}

/// A local wall time: a date plus microseconds since local midnight.
public struct WallClock: Hashable, Comparable, Sendable {
    public let date: LocalDate
    public let micros: Int64  // 0 ..< 86_400_000_000

    public init(date: LocalDate, hour: Int, minute: Int, second: Int = 0, micro: Int = 0) {
        self.date = date
        micros = Int64(((hour * 60 + minute) * 60 + second)) * 1_000_000 + Int64(micro)
    }

    init(date: LocalDate, micros: Int64) {
        let day: Int64 = 86_400_000_000
        var d = date, m = micros
        if m < 0 || m >= day {
            let shift = Int((m >= 0 ? m : m - day + 1) / day)
            d = d.adding(days: shift)
            m -= Int64(shift) * day
        }
        self.date = d
        self.micros = m
    }

    /// Wall time of an instant in a zone (the one zone-dependent step).
    public init(date instant: Date, timeZone: TimeZone) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: instant)
        self.init(date: LocalDate(c.year ?? 1970, c.month ?? 1, c.day ?? 1), hour: c.hour ?? 0, minute: c.minute ?? 0,
                  second: c.second ?? 0, micro: (c.nanosecond ?? 0) / 1000)
    }

    /// "YYYY-MM-DDTHH:MM[:SS]" local, no offset.
    public init?(isoLocal s: String) {
        let parts = s.split(separator: "T", maxSplits: 1)
        guard parts.count == 2, let d = LocalDate(iso: String(parts[0])) else { return nil }
        let t = parts[1].split(separator: ":")
        guard t.count >= 2, let h = Int(t[0]), let m = Int(t[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        let sec = t.count > 2 ? Int(t[2].prefix(2)) ?? 0 : 0
        self.init(date: d, hour: h, minute: m, second: sec)
    }

    public var hour: Int { Int(micros / 3_600_000_000) }
    public var minute: Int { Int((micros / 60_000_000) % 60) }

    public func adding(micros delta: Int64) -> WallClock { WallClock(date: date, micros: micros + delta) }

    /// "%H:%M"
    public var hhmm: String { String(format: "%02d:%02d", hour, minute) }

    /// strftime("%A %Y-%m-%d %H:%M")
    public var longStamp: String {
        let names = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
        return "\(names[date.weekday]) \(date.iso) \(hhmm)"
    }

    public static func < (a: WallClock, b: WallClock) -> Bool { (a.date.ordinal, a.micros) < (b.date.ordinal, b.micros) }
}
