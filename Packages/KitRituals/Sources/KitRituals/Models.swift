import Foundation

public struct RitualError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public let notFound: Bool
    public init(_ message: String, notFound: Bool = false) { self.message = message; self.notFound = notFound }
    public var description: String { message }
}

public struct InvalidFields: Error, Equatable { public var fields: [String] }

public struct RitualPrompt: Equatable, Sendable {
    public var kind: String, text: String, priority: Int, category: String, id: String
    public init(kind: String, text: String, priority: Int, category: String, id: String) {
        self.kind = kind; self.text = text; self.priority = priority; self.category = category; self.id = id
    }
}

public enum Ritual {
    typealias Data = RitualsData
    public static let medicalNote = RitualsData.Models.MEDICAL_NOTE
    public static let privateCategories = RitualsData.Models.PRIVATE
    static let bad = RxCache.get(RitualsData.Models.BAD)

    /// NFC, control and bidi characters replaced by spaces, whitespace collapsed. Empty or too long is refused.
    public static func cleanText(_ value: JSON?, _ limit: Int, _ field: String) throws -> String {
        guard let v = value, case let .string(s) = v else { throw RitualError("\(field) must be text") }
        if Py.len(s) > limit * 8 { throw RitualError("\(field) is too long (at most \(limit) characters)") }
        var spaced = String.UnicodeScalarView()
        for c in s.precomposedStringWithCanonicalMapping.unicodeScalars { spaced.append(isBad(c) ? " " : c) }
        let text = Py.split(String(spaced)).joined(separator: " ")
        if text.isEmpty { throw RitualError("\(field) must not be empty") }
        if Py.len(text) > limit { throw RitualError("\(field) is too long (at most \(limit) characters)") }
        return text
    }

    public static func cleanText(_ s: String, _ limit: Int, _ field: String) throws -> String { try cleanText(.string(s), limit, field) }

    /// [\x00-\x08\x0b-\x1f\x7f-\x9f\u200b-\u200f\u2028-\u202e\u2060-\u206f\ufeff]
    static func isBad(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x00...0x08, 0x0B...0x1F, 0x7F...0x9F, 0x200B...0x200F, 0x2028...0x202E, 0x2060...0x206F, 0xFEFF: return true
        default: return false
        }
    }

    public static let defaultAllowed = ["general", "startup", "relationship", "health"]

    public static func cleanCategory(_ value: String?, default dflt: String, allowed: [String] = defaultAllowed) throws -> String {
        let cat = value ?? dflt
        if !allowed.contains(cat) { throw RitualError("category must be one of: " + allowed.joined(separator: ", ")) }
        return cat
    }

    /// JSON flavour (a category that is not a string is refused like any other unknown one).
    public static func cleanCategory(_ value: JSON?, default dflt: String, allowed: [String] = defaultAllowed) throws -> String {
        if let v = value, !v.isNull {
            guard let s = v.string else { throw RitualError("category must be one of: " + allowed.joined(separator: ", ")) }
            return try cleanCategory(s, default: dflt, allowed: allowed)
        }
        return try cleanCategory(String?.none, default: dflt, allowed: allowed)
    }

    /// parse_date: "YYYY-MM-DD" only.
    public static func parseDate(_ value: JSON?, _ field: String = "date") throws -> CivilDate {
        guard let v = value, let s = v.string else { throw RitualError("\(field) must be a date like 2027-01-31") }
        let u = Array(s.unicodeScalars)
        guard u.count == 10, u[4] == "-", u[7] == "-" else { throw RitualError("\(field) must be a date like 2027-01-31") }
        guard let d = CivilDate.fromISO(s) else { throw RitualError("\(field) must be a real date like 2027-01-31") }
        return d
    }

    static func wholeNumber(_ v: JSON?) -> Int? { v?.int }  // JSON bool/double/string are not whole numbers
}

public struct RitualSettings: Equatable, Sendable {
    public var weeklyReviewEnabled = true
    public var reviewWeekday = 4  // Monday = 0; the prompt runs from this day to Sunday
    public var dailyPromptCap = 3
    public var speakPrivate = false
    public var dateLeadDays = 3
    public var appreciationEnabled = false
    public var appreciationWeekday = 6
    public var recoveryEnabled = false
    public var recoveryAfterHour: Int? = nil
    public var recoveryMaxDays: Int? = nil
    public var eveningEnabled = false  // the evening review prompt: off until the user turns it on
    public var eveningTime = "21:00"  // local HH:MM (24 hour, `([01]\d|2[0-3]):[0-5]\d` fullmatch); quiet hours still apply
    public init() {}

    public var json: JSON {
        .object([("weekly_review_enabled", .bool(weeklyReviewEnabled)), ("review_weekday", .int(reviewWeekday)), ("daily_prompt_cap", .int(dailyPromptCap)),
                 ("speak_private", .bool(speakPrivate)), ("date_lead_days", .int(dateLeadDays)), ("appreciation_enabled", .bool(appreciationEnabled)),
                 ("appreciation_weekday", .int(appreciationWeekday)), ("recovery_enabled", .bool(recoveryEnabled)),
                 ("recovery_after_hour", recoveryAfterHour.map { .int($0) } ?? .null), ("recovery_max_days", recoveryMaxDays.map { .int($0) } ?? .null),
                 ("evening_enabled", .bool(eveningEnabled)), ("evening_time", .string(eveningTime))])
    }

    /// Strict validation (extra keys refused, ints only for ints, bools for switches). Returns the sorted failing field names on error.
    /// Python (pydantic) also coerces lax values such as "5"; those are refused here, which can only make the Swift side stricter.
    public static func validate(_ v: JSON) -> Result<RitualSettings, InvalidFields> {
        guard let pairs = v.object else { return .failure(InvalidFields(fields: ["?"])) }
        var s = RitualSettings()
        var bad = Set<String>()
        let known = Set(RitualsData.Models.BOOL_FIELDS.map { $0.0 } + RitualsData.Models.INT_FIELDS.map { $0.0 } + RitualsData.Models.OPT_INT_FIELDS.map { $0.0 } + RitualsData.Models.STR_FIELDS.map { $0.0 })
        for (k, _) in pairs where !known.contains(k) { bad.insert(k) }
        func get(_ k: String) -> JSON? { pairs.last(where: { $0.0 == k })?.1 }
        var bools: [String: Bool] = [:], ints: [String: Int] = [:], opts: [String: Int?] = [:], strs: [String: String] = [:]
        for (n, d) in RitualsData.Models.BOOL_FIELDS {
            if let x = get(n) { if let b = x.bool { bools[n] = b } else { bad.insert(n) } } else { bools[n] = d }
        }
        for (n, d, lo, hi) in RitualsData.Models.INT_FIELDS {
            if let x = get(n) { if let i = x.int, (lo...hi).contains(i) { ints[n] = i } else { bad.insert(n) } } else { ints[n] = d }
        }
        for (n, lo, hi) in RitualsData.Models.OPT_INT_FIELDS {
            if let x = get(n) {
                if x.isNull { opts[n] = .some(nil) } else if let i = x.int, (lo...hi).contains(i) { opts[n] = .some(i) } else { bad.insert(n) }
            } else { opts[n] = .some(nil) }
        }
        // evening_time: a string that fullmatches HH:MM (Python `\d` also matches other Unicode decimal digits; so does the translated pattern).
        for (n, d) in RitualsData.Models.STR_FIELDS {
            if let x = get(n) { if let t = x.string, RxCache.get(RitualsData.Models.HHMM).fullmatch(t) != nil { strs[n] = t } else { bad.insert(n) } } else { strs[n] = d }
        }
        if !bad.isEmpty { return .failure(InvalidFields(fields: bad.sorted())) }
        s.weeklyReviewEnabled = bools["weekly_review_enabled"]!; s.speakPrivate = bools["speak_private"]!
        s.appreciationEnabled = bools["appreciation_enabled"]!; s.recoveryEnabled = bools["recovery_enabled"]!
        s.reviewWeekday = ints["review_weekday"]!; s.dailyPromptCap = ints["daily_prompt_cap"]!; s.dateLeadDays = ints["date_lead_days"]!
        s.appreciationWeekday = ints["appreciation_weekday"]!
        s.recoveryAfterHour = opts["recovery_after_hour"]!; s.recoveryMaxDays = opts["recovery_max_days"]!
        s.eveningEnabled = bools["evening_enabled"]!; s.eveningTime = strs["evening_time"]!
        return .success(s)
    }

    /// Unreadable or invalid row: the defaults, which keep every optional nudge off.
    public static func load(raw: String?) -> RitualSettings {
        guard let raw, let j = try? JSON.parse(raw), case let .success(s) = validate(j) else { return RitualSettings() }
        return s
    }

    /// SettingsView.update: merge the patch over the current values, validate, refuse recovery without both thresholds.
    public func updated(_ patch: JSON) throws -> RitualSettings {
        var merged = json.object ?? []
        for (k, v) in patch.object ?? [] {
            if let i = merged.firstIndex(where: { $0.0 == k }) { merged[i].1 = v } else { merged.append((k, v)) }
        }
        switch RitualSettings.validate(.object(merged)) {
        case .failure(let fields): throw RitualError("invalid setting: " + fields.fields.joined(separator: ", "))
        case .success(let new):
            if new.recoveryEnabled && (new.recoveryAfterHour == nil || new.recoveryMaxDays == nil) {
                throw RitualError("set both recovery thresholds (recovery_after_hour and recovery_max_days) before turning it on")
            }
            return new
        }
    }
}
