import Foundation

public struct ActivityRow: Equatable, Sendable {
    public var day: String, lastHour: Int, count: Int
    public init(day: String, lastHour: Int, count: Int) { self.day = day; self.lastHour = lastHour; self.count = count }
}

public struct RecoveryState: Equatable {
    public var enabled: Bool, configured: Bool, streak: Int, streakStart: String?, due: Bool
}

public enum Recovery {
    public static func validateActivity(day: JSON?, lastHour: JSON?, count: JSON?) throws -> ActivityRow {
        let d = try Ritual.parseDate(day, "day").iso
        guard let h = lastHour?.int else { throw RitualError("hour must be a whole number") }
        guard let c = count?.int else { throw RitualError("count must be a whole number") }
        if !(0...23).contains(h) { throw RitualError("hour must be 0 to 23") }
        if !(0...99_999).contains(c) { throw RitualError("count must be 0 or more") }
        return ActivityRow(day: d, lastHour: h, count: c)
    }

    public static func state(settings s: RitualSettings, activity: [ActivityRow], today: CivilDate) -> RecoveryState {
        let configured = s.recoveryAfterHour != nil && s.recoveryMaxDays != nil
        var streak = 0
        var start: String?
        if configured, let after = s.recoveryAfterHour {
            let lo = today.adding(days: -60)!.iso, hi = today.iso
            var rows: [String: ActivityRow] = [:]
            for r in activity where r.day >= lo && r.day <= hi { rows[r.day] = r }
            func late(_ d: CivilDate) -> Bool { if let r = rows[d.iso] { return r.count > 0 && r.lastHour >= after }; return false }
            let yesterday = today.adding(days: -1)!
            let end: CivilDate? = late(today) ? today : (late(yesterday) ? yesterday : nil)
            if var d = end {
                while late(d) {
                    streak += 1
                    start = d.iso
                    guard let p = d.adding(days: -1) else { break }
                    d = p
                }
            }
        }
        let due = s.recoveryEnabled && configured && (s.recoveryMaxDays.map { streak >= $0 } ?? false)
        return RecoveryState(enabled: s.recoveryEnabled, configured: configured, streak: streak, streakStart: start, due: due)
    }

    public static func text(streak: Int, afterHour: Int) -> String {
        "You have worked past \(String(format: "%02d", afterHour)):00 on \(streak) days in a row. "
            + "A day with nothing planned might be worth thinking about, if it suits you. " + Ritual.medicalNote
    }
}
