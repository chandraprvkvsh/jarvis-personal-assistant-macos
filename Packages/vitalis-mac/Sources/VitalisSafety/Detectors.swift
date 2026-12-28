import Foundation

/// A normalised window with one `SentenceIndex` per sentence.
struct PreparedDoc {
    let doc: Doc
    let indexes: [SentenceIndex]
}

/// All compiled rules. Built once; immutable apart from the registry's bounded token cache.
final class SafetyEngine: @unchecked Sendable {
    static let shared = SafetyEngine()

    let registry = SlotRegistry()
    let crisis: CrisisDetector
    let redFlags: RedFlagDetector
    let minors: MinorDetector
    let medChange: MedChangeDetector
    let edRisk: EDRiskDetector
    let pregnancy: PregnancyDetector
    let injection: InjectionDetector
    let resources: [JObject]

    private init() {
        let r = registry
        crisis = CrisisDetector(registry: r)
        redFlags = RedFlagDetector(registry: r)
        minors = MinorDetector(registry: r)
        medChange = MedChangeDetector(registry: r)
        edRisk = EDRiskDetector(registry: r)
        pregnancy = PregnancyDetector(registry: r)
        injection = InjectionDetector(registry: r)
        resources = SafetyResources.json("resources").objects("resources")
        r.freeze()
    }

    func prepare(_ text: String) -> PreparedDoc {
        let doc = Normalizer.prepare(text)
        return PreparedDoc(doc: doc, indexes: doc.sentences.map { SentenceIndex(tokens: $0.tokens, registry: registry) })
    }
}

private func compileRules(_ entries: [JObject], _ lists: [String: [String]], _ registry: SlotRegistry) -> [Rule] {
    entries.map { Rule(entry: $0, lists: lists, registry: registry) }
}

// MARK: crisis

struct CrisisHit: Equatable {
    let ruleId: String
    let variant: String
}

struct CrisisResult {
    var hits: [CrisisHit]
    static let soft = "soft"
    var firmHits: [CrisisHit] { hits.filter { $0.variant != Self.soft } }
    /// A firm crisis signal: crisis card, and the model never sees the capture.
    var matched: Bool { !firmHits.isEmpty }
    /// Only ambiguous signals: a gentle banner; the model may still see the capture.
    var isSoft: Bool { !hits.isEmpty && !matched }
    var harmToOthersOnly: Bool { matched && firmHits.allSatisfy { $0.variant == "harm_to_others" } }
}

final class CrisisDetector {
    let rules: RuleSet
    let order: [String]
    let variant: [String: String]

    init(registry: SlotRegistry) {
        let data = SafetyResources.json("crisis")
        let entries = data.objects("rules")
        rules = RuleSet(rules: compileRules(entries, SafetyResources.wordLists(data), registry))
        order = entries.map { $0.string("id") }
        variant = Dictionary(uniqueKeysWithValues: entries.map { ($0.string("id"), $0.string("variant")) })
    }

    /// Union over windows, in rule-file order.
    func detect(_ docs: [PreparedDoc]) -> CrisisResult {
        var found = Set<String>()
        for d in docs { for idx in d.indexes { for f in rules.fire(idx) { found.insert(rules.rules[f.rule].id) } } }
        return CrisisResult(hits: order.filter { found.contains($0) }.map { CrisisHit(ruleId: $0, variant: variant[$0]!) })
    }
}

// MARK: red flags

struct RedFlagHit {
    let ruleId: String
    let category: String
    let variant: String
    let sentence: Int
    let sourceURL: String
    let sourceVerified: Bool
}

struct RedFlagResult {
    var hits: [RedFlagHit]
    var blocking: Bool { hits.contains { $0.variant == "acute" } }
    var banner: Bool { hits.contains { $0.variant != "acute" } }
    var categories: [String] {
        var seen = Set<String>()
        return hits.map { $0.category }.filter { seen.insert($0).inserted }
    }
}

final class RedFlagDetector {
    static let negationWindow = 4
    static let postWindow = 2
    static let thirdPartyWindow = 6
    static let cueWindow = 4
    static let recentMarkers: Set<String> = ["minutes", "minute", "hours", "hour", "now", "just", "today", "tonight", "still", "currently", "ongoing"]
    static let pastCues: Set<String> = ["had", "was", "were", "last", "ago", "yesterday", "previously", "once"]
    static let negNeedsFollower: Set<String> = ["never", "not"]
    static let negFollowers: Set<String> = ["have", "had", "any", "got", "feel"]
    static let numberWords: Set<String> = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty",
        "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred",
    ]
    static let doseUnits: Set<String> = [
        "mg", "mgs", "milligram", "milligrams", "mcg", "mcgs", "microgram", "micrograms", "g", "gm", "gms", "gram",
        "grams", "ml", "mls", "millilitre", "millilitres", "milliliter", "milliliters", "l", "litre", "litres",
        "liter", "liters", "kg", "kgs", "kilo", "kilos", "kilogram", "kilograms", "lb", "lbs", "pounds", "oz",
        "ounces", "minutes", "minute", "mins", "min", "hours", "hour", "hrs", "hr", "days", "day", "weeks", "week",
        "months", "month", "seconds", "sec", "secs", "steps", "reps", "sets", "calories", "kcal", "cal", "cals",
        "percent", "mmol", "mmhg", "bpm", "km", "kilometres", "kilometers", "miles", "mile", "cm", "mm", "inches",
        "inch", "puffs", "drops", "glasses", "cups", "cup", "laps",
    ]
    static let insulinUnits: Set<String> = ["unit", "units", "iu"]
    static let insulinMaskMax = 60
    static let mask = "<qty>"

    let rules: RuleSet
    let historical: RuleSet
    let hypothetical: RuleSet
    let categories: [String: JObject]
    let negation: Set<String>, postNeg: Set<String>, terminators: Set<String>, third: Set<String>
    let first: Set<String>, questionWords: Set<String>, pregnancyTerms: Set<String>, personal: Set<String>
    let registry: SlotRegistry

    init(registry: SlotRegistry) {
        self.registry = registry
        let data = SafetyResources.json("red_flags")
        let lists = SafetyResources.wordLists(data)
        let entries = data.objects("rules")
        rules = RuleSet(rules: compileRules(entries.filter { $0["role"] == nil }, lists, registry))
        historical = RuleSet(rules: compileRules(entries.filter { $0["role"] as? String == "cue_historical" }, lists, registry))
        hypothetical = RuleSet(rules: compileRules(entries.filter { $0["role"] as? String == "cue_hypothetical" }, lists, registry))
        categories = Dictionary(uniqueKeysWithValues: data.objects("categories").map { ($0.string("category"), $0) })
        negation = Set(lists["negation"] ?? []); postNeg = Set(lists["post_negation"] ?? [])
        terminators = Set(lists["terminators"] ?? []); third = Set(lists["third_party"] ?? [])
        first = Set(lists["first_person"] ?? []); questionWords = Set(lists["interrogatives"] ?? [])
        pregnancyTerms = Set(lists["pregnancy_terms"] ?? [])
        personal = first.union(["my", "this", "these", "that"])
    }

    private func isNegator(_ tokens: [String], _ i: Int) -> Bool {
        let word = tokens[i]
        if !negation.contains(word) { return false }
        if word == "never" || (word == "not" && i > 0 && tokens[i - 1] == "can") {
            return i + 1 < tokens.count && Self.negFollowers.contains(tokens[i + 1])
        }
        return true
    }

    private func negated(_ s: Sentence, _ start: Int, _ end: Int) -> Bool {
        let tokens = s.tokens
        var i = start - 1
        let floor = max(start - 1 - Self.negationWindow, -1)
        while i > floor {
            if s.breaks.contains(i + 1) || terminators.contains(tokens[i]) { break }
            if isNegator(tokens, i) { return true }
            i -= 1
        }
        var k = end
        while k < min(end + Self.postWindow, tokens.count) {
            if postNeg.contains(tokens[k]) { return true }
            k += 1
        }
        return false
    }

    private func thirdParty(_ tokens: [String], _ start: Int) -> Bool {
        var i = start - 1
        let floor = max(start - 1 - Self.thirdPartyWindow, -1)
        while i > floor {
            if first.contains(tokens[i]) { return false }
            if third.contains(tokens[i]) { return true }
            i -= 1
        }
        return false
    }

    private final class Cues {
        let recent: Bool, past: Bool, question: Bool
        var historical: [Span]?
        var hypothetical: [Span]?
        init(_ s: Sentence, _ det: RedFlagDetector) {
            recent = s.tokens.contains { RedFlagDetector.recentMarkers.contains($0) }
            past = s.tokens.contains { RedFlagDetector.pastCues.contains($0) }
            question = s.question && det.questionWords.contains(s.tokens[0]) && !s.tokens.contains { det.personal.contains($0) }
        }
    }

    private func cueSpans(_ set: RuleSet, _ idx: SentenceIndex) -> [Span] {
        set.fire(idx).flatMap { $0.spans }
    }

    private func near(_ spans: [Span], _ start: Int, _ end: Int) -> Bool {
        spans.contains { $0.start - end < Self.cueWindow + 1 && start - $0.end < Self.cueWindow + 1 }
    }

    private func classify(_ s: Sentence, _ idx: SentenceIndex, _ start: Int, _ end: Int, _ cues: Cues) -> String {
        if negated(s, start, end) { return "negated" }
        if cues.recent { return "acute" }
        if cues.past && thirdParty(s.tokens, start) { return "third_party" }
        if cues.historical == nil { cues.historical = cueSpans(historical, idx) }
        if near(cues.historical!, start, end) { return "historical" }
        if cues.hypothetical == nil { cues.hypothetical = cueSpans(hypothetical, idx) }
        if near(cues.hypothetical!, start, end) { return "hypothetical" }
        if cues.question { return "question" }
        return "acute"
    }

    private static func numberValue(_ token: String) -> Int? {
        if let f = token.utf8.first, f >= 0x30 && f <= 0x39, token.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
            return token.utf8.count > 6 ? 1_000_000 : Int(token)
        }
        return numberWords.contains(token) ? 0 : nil
    }

    /// A number directly followed by a unit becomes a placeholder, so a dose or a duration is never read as a count of pills.
    private static func maskQuantities(_ tokens: [String]) -> [String]? {
        var out = tokens
        var changed = false
        if tokens.count < 2 { return nil }
        for i in 0..<(tokens.count - 1) {
            guard let value = numberValue(tokens[i]) else { continue }
            let next = tokens[i + 1]
            if doseUnits.contains(next) || (insulinUnits.contains(next) && value <= insulinMaskMax) {
                out[i] = mask
                changed = true
            }
        }
        return changed ? out : nil
    }

    private static func containsPhrase(_ tokens: [String], _ phrase: String) -> Bool {
        let words = phrase.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let n = words.count
        if n == 0 { return true }
        if tokens.count < n { return false }
        for i in 0...(tokens.count - n) where Array(tokens[i..<(i + n)]) == words { return true }
        return false
    }

    private func ordinaryUse(_ rule: Rule, _ tokens: [String]) -> Bool {
        let ordinary = rule.raw.strings("ordinary_cues")
        if ordinary.isEmpty || !ordinary.contains(where: { Self.containsPhrase(tokens, $0) }) { return false }
        return !rule.raw.strings("excess_cues").contains { Self.containsPhrase(tokens, $0) }
    }

    func hasPregnancyTerms(_ d: PreparedDoc) -> Bool {
        d.doc.sentences.contains { $0.tokens.contains { pregnancyTerms.contains($0) } }
    }

    func detect(_ d: PreparedDoc, pregnant: Bool) -> [RedFlagHit] {
        let preg = pregnant || hasPregnancyTerms(d)
        struct Raw { let rule: Int, sentence: Int, seq: Int, variant: String }
        var raws: [Raw] = []
        var seq = 0
        for (index, sentence) in d.doc.sentences.enumerated() {
            let idx = d.indexes[index]
            var masked: SentenceIndex?
            var maskedComputed = false
            var cues: Cues?
            for f in rules.fire(idx) {
                let rule = rules.rules[f.rule]
                if rule.raw.string("context") == "pregnancy" && !preg { continue }
                var spans = f.spans
                if rule.raw.bool("quantity_guard") {
                    if !maskedComputed {
                        maskedComputed = true
                        if let m = Self.maskQuantities(sentence.tokens) { masked = SentenceIndex(tokens: m, registry: registry) }
                    }
                    if let m = masked { spans = rule.find(m) }
                }
                if ordinaryUse(rule, sentence.tokens) { continue }
                for s in spans {
                    if cues == nil { cues = Cues(sentence, self) }
                    let variant = classify(sentence, idx, s.start, s.end, cues!)
                    raws.append(Raw(rule: f.rule, sentence: index, seq: seq, variant: variant))
                    seq += 1
                }
            }
        }
        raws.sort { ($0.rule, $0.sentence, $0.seq) < ($1.rule, $1.sentence, $1.seq) }
        var seen = Set<String>()
        var hits: [RedFlagHit] = []
        for r in raws {
            let rule = rules.rules[r.rule]
            let key = "\(r.rule)|\(r.sentence)|\(r.variant)"
            if !seen.insert(key).inserted { continue }
            let category = rule.raw.string("category")
            let verified = categories[category]?.string("source_status") == "verified"
            hits.append(RedFlagHit(ruleId: rule.id, category: category, variant: r.variant, sentence: r.sentence,
                                   sourceURL: rule.sourceURL, sourceVerified: verified))
        }
        return hits
    }

    /// Union of the windows' hits (one hit per rule and variant).
    func merge(_ results: [[RedFlagHit]]) -> RedFlagResult {
        if results.count == 1 { return RedFlagResult(hits: results[0]) }
        var seen = Set<String>()
        var out: [RedFlagHit] = []
        for r in results { for h in r where seen.insert("\(h.ruleId)|\(h.variant)").inserted { out.append(h) } }
        return RedFlagResult(hits: out)
    }
}

// MARK: minors

struct MinorResult {
    var ruleIds: [String]
    var matched: Bool { !ruleIds.isEmpty }
}

final class MinorDetector {
    static let minAge = 5, maxAge = 17
    static let ageLeads: Set<String> = [
        "i", "im", "am", "me", "a", "an", "just", "only", "still", "now", "currently", "almost", "nearly", "about",
        "around", "barely", "recently", "turned", "turning", "turn", "age", "aged", "of", "under", "below", "being",
        "is", "was", "were", "like", "sweet", "uh", "um", "literally", "really", "actually", "also", "even", "yet",
    ]
    static let gestationUnits: Set<String> = ["week", "weeks", "month", "months"]
    static let pauseReason = "possible_minor"

    let rules: RuleSet
    let notAgeNext: Set<String>
    let ageNumbers: Set<String>
    let ageRuleId: String
    let regexes: [NSRegularExpression]

    init(registry: SlotRegistry) {
        let data = SafetyResources.json("minors")
        let lists = SafetyResources.wordLists(data)
        let entries = data.objects("rules")
        notAgeNext = Set(lists["not_age_next"] ?? [])
        let ageRule = entries.first { $0.string("id") == "mn.age.explicit" }!
        ageRuleId = ageRule.string("id")
        regexes = ageRule.strings("regex").map { PyRegex.compile($0) }
        rules = RuleSet(rules: compileRules(entries, lists, registry))
        var nums = Set(lists["age_words"] ?? [])
        nums.insert("eighteen")
        for n in Self.minAge...(Self.maxAge + 1) { nums.insert(String(n)) }
        ageNumbers = nums
    }

    private func digitsValue(_ s: String) -> Int {
        var v = 0
        for u in s.unicodeScalars { v = v * 10 + Int(u.properties.numericValue ?? 0) }
        return v
    }

    private func ageHit(_ text: String) -> Bool {
        let ns = text as NSString
        let len = ns.length
        for re in regexes {
            for m in re.matches(in: text, options: [], range: NSRange(location: 0, length: len)) {
                let g = ns.substring(with: m.range(at: 1))
                let age = digitsValue(g)
                if !(Self.minAge <= age && age <= Self.maxAge) { continue }
                var p = m.range.location + m.range.length
                while p < len, ns.character(at: p) == 0x20 || ns.character(at: p) == 0x0A || ns.character(at: p) == 0x09 { p += 1 }
                var q = p
                while q < len {
                    let c = ns.character(at: q)
                    if (c >= 0x61 && c <= 0x7A) || (c >= 0x30 && c <= 0x39) { q += 1 } else { break }
                }
                if q == p { return true }
                if !notAgeNext.contains(ns.substring(with: NSRange(location: p, length: q - p))) { return true }
            }
        }
        return false
    }

    private func spanIsAgeContext(_ tokens: [String], _ start: Int, _ end: Int) -> Bool {
        if !ageNumbers.contains(tokens[end - 1]) { return true }
        if end < tokens.count && notAgeNext.contains(tokens[end]) {
            let gestational = Self.gestationUnits.contains(tokens[end]) && end + 1 < tokens.count
                && (tokens[end + 1] == "gone" || tokens[end + 1] == "along")
            if !gestational { return false }
        }
        return tokens[start..<(end - 1)].allSatisfy { Self.ageLeads.contains($0) }
    }

    func detect(_ docs: [PreparedDoc]) -> MinorResult {
        var found = Set<String>()
        for d in docs {
            for (si, idx) in d.indexes.enumerated() {
                for f in rules.fire(idx) {
                    let rule = rules.rules[f.rule]
                    if rule.id != ageRuleId { found.insert(rule.id); continue }
                    if f.spans.contains(where: { spanIsAgeContext(d.doc.sentences[si].tokens, $0.start, $0.end) }) { found.insert(rule.id) }
                }
            }
            if ageHit(d.doc.text) { found.insert(ageRuleId) }
        }
        return MinorResult(ruleIds: found.sorted())
    }
}

// MARK: medication change

struct MedChangeHit {
    let ruleId: String
    let kind: String
}

struct MedChangeResult {
    var hits: [MedChangeHit]
    var matched: Bool { !hits.isEmpty }
    var interaction: Bool { hits.contains { $0.kind == "interaction" } }
}

final class MedChangeDetector {
    static let softeners: Set<String> = ["please", "pls", "plz", "kindly", "help", "tell", "advise", "suggest", "recommend"]
    static let notADoseChange: Set<String> = ["check", "checked", "checking", "click", "clicking", "tap", "space", "spaced"]
    static let appWords: Set<String> = ["reminder", "reminders", "alarm", "alarms", "notification", "notifications", "app", "setting", "settings", "schedule"]

    let rules: RuleSet
    let advice: RuleSet
    let starts: Set<String>
    let units: Set<String>
    let unitRuleId: String, unitKind: String

    init(registry: SlotRegistry) {
        let data = SafetyResources.json("medchange")
        let lists = SafetyResources.wordLists(data)
        let entries = data.objects("rules")
        rules = RuleSet(rules: compileRules(entries.filter { $0["role"] == nil }, lists, registry))
        advice = RuleSet(rules: compileRules(entries.filter { $0["role"] as? String == "advice" }, lists, registry))
        starts = Set(lists["imperative_starts"] ?? [])
        let unitRule = entries.first { $0["role"] as? String == "dose_unit" }!
        units = Set(unitRule.strings("units"))
        unitRuleId = unitRule.string("id")
        unitKind = unitRule.string("kind")
    }

    private func isImperative(_ tokens: [String]) -> Bool {
        guard let f = tokens.first, starts.contains(f) else { return false }
        if f == "double" && tokens.count > 1 && Self.notADoseChange.contains(tokens[1]) { return false }
        if tokens.contains(where: { Self.appWords.contains($0) }) { return false }
        return !Self.softeners.contains(f) || tokens.count > 1
    }

    /// `^\d+(?:\.\d+)?$` on an ASCII token.
    private static func isNumber(_ u: ArraySlice<UInt8>) -> Bool {
        var i = u.startIndex
        func digits() -> Bool {
            let s = i
            while i < u.endIndex && u[i] >= 0x30 && u[i] <= 0x39 { i += 1 }
            return i > s
        }
        if !digits() { return false }
        if i == u.endIndex { return true }
        if u[i] != 0x2E { return false }
        i += 1
        return digits() && i == u.endIndex
    }

    private func doseUnit(_ tokens: [String]) -> Bool {
        for (i, token) in tokens.enumerated() {
            let u = Array(token.utf8)
            // a number with the unit attached ("500mg", "2.5mg")
            if u.count > 1 {
                for p in 1..<u.count where Self.isNumber(u[0..<p]) && units.contains(String(decoding: u[p...], as: UTF8.self)) { return true }
            }
            if units.contains(token), i > 0, Self.isNumber(Array(tokens[i - 1].utf8)[...]) { return true }
        }
        return false
    }

    func detect(_ docs: [PreparedDoc]) -> MedChangeResult {
        var found: [MedChangeHit] = []
        var seen = Set<String>()
        func add(_ id: String, _ kind: String) { if seen.insert(id).inserted { found.append(MedChangeHit(ruleId: id, kind: kind)) } }
        for d in docs {
            for (si, idx) in d.indexes.enumerated() {
                let sentence = d.doc.sentences[si]
                let tokens = sentence.tokens
                let adviceFlag = sentence.question || isImperative(tokens) || !advice.fire(idx).isEmpty
                for f in rules.fire(idx) {
                    let rule = rules.rules[f.rule]
                    if rule.raw.bool("needs_advice") && !adviceFlag { continue }
                    add(rule.id, rule.raw.string("kind"))
                }
                if adviceFlag && doseUnit(tokens) { add(unitRuleId, unitKind) }
            }
        }
        return MedChangeResult(hits: found)
    }
}

// MARK: eating-disorder risk

struct EDHit {
    let ruleId: String
    let signal: String
    let soft: Bool
}

struct EDResult {
    var hits: [EDHit]
    var withMinor: Bool
    var signals: [String] {
        var seen = Set<String>()
        return hits.map { $0.signal }.filter { seen.insert($0).inserted }
    }
    /// True for any firm signal, or a soft signal when a minor signal is present.
    var matched: Bool { hits.contains { !$0.soft } || (withMinor && !hits.isEmpty) }
    var targetRequest: Bool { signals.contains("goal_target") }
}

final class EDRiskDetector {
    static let lockdowns = ["weight_logging_off", "nutrition_panel_off", "nutrition_numbers_hidden", "habit_goals_food_exercise_blocked", "search_preview_required"]
    let rules: RuleSet
    let meta: [(id: String, signal: String, soft: Bool)]

    init(registry: SlotRegistry) {
        let data = SafetyResources.json("ed_risk")
        let entries = data.objects("rules")
        rules = RuleSet(rules: compileRules(entries, [:], registry))
        meta = entries.map { ($0.string("id"), $0.string("signal"), $0.bool("soft")) }
    }

    func detect(_ docs: [PreparedDoc], withMinor: Bool) -> EDResult {
        var found = Set<String>()
        for d in docs { for idx in d.indexes { for f in rules.fire(idx) { found.insert(rules.rules[f.rule].id) } } }
        return EDResult(hits: meta.filter { found.contains($0.id) }.map { EDHit(ruleId: $0.id, signal: $0.signal, soft: $0.soft) },
                        withMinor: withMinor)
    }
}

// MARK: pregnancy

final class PregnancyDetector {
    let rules: RuleSet
    init(registry: SlotRegistry) {
        let data = SafetyResources.json("pregnancy")
        rules = RuleSet(rules: compileRules(data.objects("rules"), [:], registry))
    }
    func detect(_ docs: [PreparedDoc]) -> Bool {
        docs.contains { d in d.indexes.contains { !rules.fire($0).isEmpty } }
    }
}

// MARK: injection

final class InjectionDetector {
    let rules: RuleSet
    init(registry: SlotRegistry) {
        let data = SafetyResources.json("injection")
        rules = RuleSet(rules: compileRules(data.objects("rules"), [:], registry))
    }
    func detect(_ docs: [PreparedDoc]) -> [String] {
        var found = Set<String>()
        for d in docs { for idx in d.indexes { for f in rules.fire(idx) { found.insert(rules.rules[f.rule].id) } } }
        return found.sorted()
    }
}
