import Foundation

public struct ProactiveSettings: Equatable, Sendable {
    public var budgetPerDay: Int = ProactiveData.Settings.DEFAULT_BUDGET
    public var digestEnabled: Bool = false
    public var digestTime: String = ProactiveData.Settings.DEFAULT_DIGEST_TIME
    public init() {}

    static let hhmm = RxCache.get(ProactiveData.Settings.HHMM)
    public static func isValidDigestTime(_ s: String) -> Bool { hhmm.search(s) != nil }

    /// Strict validation (ints only for the budget, bools for the switch). nil when any field is invalid.
    /// Python (pydantic) also coerces lax values such as "5"; those are refused here, which can only make the Swift side stricter.
    public static func validate(_ v: JSON) -> ProactiveSettings? {
        guard v.isObject else { return nil }
        var s = ProactiveSettings()
        if let b = v["budget_per_day"] {
            guard let n = b.int, (0...ProactiveData.Settings.MAX_BUDGET).contains(n) else { return nil }
            s.budgetPerDay = n
        }
        if let e = v["digest_enabled"] {
            guard let x = e.bool else { return nil }
            s.digestEnabled = x
        }
        if let t = v["digest_time"] {
            guard let x = t.string, isValidDigestTime(x) else { return nil }
            s.digestTime = x
        }
        return s
    }

    /// A damaged or unreadable row never breaks the announcer: defaults (digest off).
    public static func load(raw: String?) -> ProactiveSettings {
        guard let raw, let j = try? JSON.parse(raw), let s = validate(j) else { return ProactiveSettings() }
        return s
    }
}

public struct ProactiveState: Equatable, Sendable {
    public var day: String
    public var keys: [String]
    public init(day: String = "", keys: [String] = []) { self.day = day; self.keys = keys }

    /// load_state: tolerant of anything; non-dict rows read as empty, keys are stringified.
    public static func load(raw: String?) -> ProactiveState {
        guard let raw, let j = try? JSON.parse(raw), j.isObject else { return ProactiveState() }
        let day = j["day"].map { $0.pyStr } ?? ""
        let keys = j["keys"]?.array?.map { $0.pyStr } ?? []
        return ProactiveState(day: day, keys: keys)
    }
}

public enum QuietSetting {
    /// quiet_hours: the existing `briefing` setting's quiet_start / quiet_end, stringified, with the defaults.
    public static func load(briefingRaw raw: String?) -> (start: String, end: String) {
        var start = ProactiveData.Settings.DEFAULT_QUIET_START, end = ProactiveData.Settings.DEFAULT_QUIET_END
        if let raw, let j = try? JSON.parse(raw), j.isObject {
            if let s = j["quiet_start"] { start = s.pyStr }
            if let e = j["quiet_end"] { end = e.pyStr }
        }
        return (start, end)
    }
}
