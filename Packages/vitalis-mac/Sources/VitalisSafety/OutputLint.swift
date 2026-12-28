import Foundation

public struct LintHit: Sendable, Equatable {
    /// The lint rule id (for example `lint.treatment.dose_number`).
    public var rule: String
    /// The text of the first match, taken from the normalised text.
    public var snippet: String
    /// The rule family (diagnosis, treatment_dose, calorie_weight, certainty, lab_interpretation, lab_field, causal).
    public var family: String
    public init(rule: String, snippet: String, family: String = "") {
        self.rule = rule; self.snippet = snippet; self.family = family
    }
}

public enum OutputLint {
    /// The kind of field being checked; each kind has its own set of rule families.
    public enum Kind: String, Sendable, CaseIterable {
        case note, labVital = "lab_vital", summary, ask
    }

    private struct LintRule {
        let id: String, family: String
        let regexes: [NSRegularExpression]
    }

    private static let data = SafetyResources.json("lint")
    private static let scopes: [String: Set<String>] = {
        var out: [String: Set<String>] = [:]
        for (k, v) in (data["scopes"] as? JObject) ?? [:] { out[k] = Set((v as? [String]) ?? []) }
        return out
    }()
    private static let rules: [LintRule] = data.objects("rules").map {
        LintRule(id: $0.string("id"), family: $0.string("family"), regexes: $0.strings("regex").map { PyRegex.compile($0) })
    }

    /// Hits for text in an "ask"-style field (every family except the lab-field one). One hit per rule.
    public static func lint(_ text: String) -> [LintHit] { lint(text, kind: .ask) }

    public static func lint(_ text: String, kind: Kind) -> [LintHit] {
        let families = scopes[kind.rawValue] ?? []
        let norm = Normalizer.normalize(text)
        let ns = norm as NSString
        let full = NSRange(location: 0, length: ns.length)
        var hits: [LintHit] = []
        for rule in rules where families.contains(rule.family) {
            for re in rule.regexes {
                if let m = re.firstMatch(in: norm, options: [], range: full) {
                    hits.append(LintHit(rule: rule.id, snippet: ns.substring(with: m.range), family: rule.family))
                    break
                }
            }
        }
        return hits
    }

    /// The only exemption of the original: the text is exactly a contiguous span of the user's own input.
    /// A model's claim that text was quoted never counts.
    public static func isVerbatimSpan(_ text: String, of userInput: String?) -> Bool {
        guard let input = userInput, !text.isEmpty else { return false }
        return input.range(of: text, options: .literal) != nil
    }

    public static func lint(_ text: String, kind: Kind, userInput: String?) -> [LintHit] {
        isVerbatimSpan(text, of: userInput) ? [] : lint(text, kind: kind)
    }

    public static func isClean(_ text: String) -> Bool { lint(text).isEmpty }
    public static func isClean(_ text: String, kind: Kind) -> Bool { lint(text, kind: kind).isEmpty }
}
