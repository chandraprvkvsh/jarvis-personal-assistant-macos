import Foundation

public struct ValidatedPremortem: Equatable { public var decision: String; public var reasons: [String]; public var checkBack: String; public var category: String }
public struct ValidatedDecision: Equatable {
    public var decision: String; public var options: [String]; public var confidence: Int; public var checkBack: String
    public var category: String; public var origin: String; public var hasPremortem: Bool
}

public struct CalibrationBucket: Equatable { public var range: String; public var n: Int; public var worked: Int; public var rate: Double? }
public struct Calibration: Equatable { public var enough: Bool; public var reviewed: Int; public var buckets: [CalibrationBucket]; public var message: String }

public enum Decisions {
    typealias C = RitualsData.Decisions

    static func future(_ value: JSON?, today: CivilDate, _ field: String) throws -> String {
        let d = try Ritual.parseDate(value, field)
        if d < today { throw RitualError("\(field) must be today or later") }
        if d - today > 5 * 366 { throw RitualError("\(field) is too far away (at most five years)") }
        return d.iso
    }

    static func list(_ values: JSON?, _ field: String, _ limit: Int, max maxn: Int, min minn: Int) throws -> [String] {
        guard let a = values?.array, (minn...maxn).contains(a.count) else { throw RitualError("\(field) needs between \(minn) and \(maxn) entries") }
        return try a.map { try Ritual.cleanText($0, limit, field) }
    }

    public static func validatePremortem(decision: JSON?, reasons: JSON?, checkBack: JSON?, category: JSON?, today: CivilDate) throws -> ValidatedPremortem {
        let text = try Ritual.cleanText(decision, 500, "decision")
        let rs = try list(reasons, "reasons", 300, max: C.MAX_REASONS, min: 1)
        let cb = try future(checkBack, today: today, "check-back date")
        let cat = try Ritual.cleanCategory(category, default: "general")
        return ValidatedPremortem(decision: text, reasons: rs, checkBack: cb, category: cat)
    }

    /// `premortemKnown`: nil = no premortem id given; true/false = the id exists / does not.
    public static func validateDecision(decision: JSON?, options: JSON?, confidence: JSON?, checkBack: JSON?, category: JSON?, origin: String,
                                        premortemKnown: Bool?, today: CivilDate) throws -> ValidatedDecision {
        let text = try Ritual.cleanText(decision, 500, "decision")
        let opts = try list(options, "options", 200, max: C.MAX_OPTIONS, min: 1)
        guard let conf = confidence?.int, (1...99).contains(conf) else { throw RitualError("confidence must be a whole number from 1 to 99") }
        let cb = try future(checkBack, today: today, "check-back date")
        let cat = try Ritual.cleanCategory(category, default: "general")
        if origin != "owner" && origin != "model" { throw RitualError("unknown origin") }
        if premortemKnown == false { throw RitualError("no pre-mortem with that id") }
        return ValidatedDecision(decision: text, options: opts, confidence: conf, checkBack: cb, category: cat, origin: origin, hasPremortem: premortemKnown == true)
    }

    /// The cleaned note to store (nil = no note). Throws for an unknown outcome or an invalid note.
    public static func validateReview(outcome: String?, note: String) throws -> String? {
        guard let o = outcome, C.OUTCOMES.contains(o) else { throw RitualError("outcome must be 'worked' or 'did_not_work'") }
        _ = o
        return !note.isEmpty && !Py.strip(note).isEmpty ? try Ritual.cleanText(note, 500, "note") : nil
    }

    /// Plain counts per confidence bucket for the reviewed decisions: (confidence 1..99, outcome).
    public static func calibration(_ reviewed: [(confidence: Int, outcome: String)]) -> Calibration {
        var buckets: [CalibrationBucket] = []
        for (lo, hi) in C.BUCKETS {
            let mine = reviewed.filter { lo <= $0.confidence && $0.confidence <= hi }
            let worked = mine.filter { $0.outcome == "worked" }.count
            let rate: Double? = mine.isEmpty ? nil : Double(String(format: "%.2f", Double(worked) / Double(mine.count)))
            buckets.append(CalibrationBucket(range: "\(lo)-\(hi)", n: mine.count, worked: worked, rate: rate))
        }
        let n = reviewed.count
        if n < C.MIN_REVIEWED {
            return Calibration(enough: false, reviewed: n, buckets: buckets,
                               message: "Calibration: too few decisions yet (\(n) reviewed, \(C.MIN_REVIEWED) needed before I show anything).")
        }
        let lines = buckets.filter { $0.n > 0 }.map { "When you said \($0.range)%, it worked \($0.worked) of \($0.n) times." }
        return Calibration(enough: true, reviewed: n, buckets: buckets, message: lines.joined(separator: " "))
    }

    /// Open decisions whose check-back is today or earlier, ordered by (check_back, id).
    public static func overdue(_ records: [(id: Int, checkBack: String, outcome: String?)], today: CivilDate) -> [Int] {
        let iso = today.iso
        return records.filter { $0.outcome == nil && $0.checkBack <= iso }
            .sorted { $0.checkBack != $1.checkBack ? $0.checkBack < $1.checkBack : $0.id < $1.id }.map { $0.id }
    }
}
