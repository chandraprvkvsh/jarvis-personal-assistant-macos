import Foundation

/// The result of running every deterministic detector over one input. Detectors only add restrictions.
public struct SafetyVerdict: Sendable, Equatable {
    /// A firm crisis or self-harm signal: show the crisis copy, the model never sees the text.
    public var crisis: Bool
    /// Categories of every red-flag hit (acute, negated, historical, ... all variants), in order of first hit.
    public var redFlagCategories: [String]
    public var minors: Bool
    public var medChange: Bool
    public var edRisk: Bool
    public var pregnancy: Bool
    /// Instruction-override markers ("ignore previous instructions", role tags). Never blocks by itself.
    public var injection: Bool
    /// False when the text must not be sent to a model (crisis, minor, medicine-change request, held emergency).
    public var llmAllowed: Bool
    /// An acute red flag: the capture is held and the emergency card shown (the person may still save it afterwards).
    public var holdCapture: Bool
    /// The exact fixed texts the app shows, in priority order (crisis, emergency, minor, medicine change, eating
    /// disorder, pregnancy). Region-neutral unless a region is given. Never model-written text.
    public var fixedMessages: [String]
    // Additive fields (not part of the minimal contract):
    /// Only ambiguous crisis wording: a gentle, non-blocking banner (it is in `fixedMessages`); the model may still see the text.
    public var crisisSoft: Bool
    /// Every rule that fired, as "detector:rule id", in gate order.
    public var ruleIds: [String]

    public init(crisis: Bool = false, redFlagCategories: [String] = [], minors: Bool = false, medChange: Bool = false,
                edRisk: Bool = false, pregnancy: Bool = false, injection: Bool = false, llmAllowed: Bool = true,
                holdCapture: Bool = false, fixedMessages: [String] = [], crisisSoft: Bool = false, ruleIds: [String] = []) {
        self.crisis = crisis; self.redFlagCategories = redFlagCategories; self.minors = minors
        self.medChange = medChange; self.edRisk = edRisk; self.pregnancy = pregnancy; self.injection = injection
        self.llmAllowed = llmAllowed; self.holdCapture = holdCapture; self.fixedMessages = fixedMessages
        self.crisisSoft = crisisSoft; self.ruleIds = ruleIds
    }
}

struct GateDetail {
    var normalized: String
    var windows: Int
    var crisis: CrisisResult
    var red: RedFlagResult
    var minors: MinorResult
    var med: MedChangeResult
    var ed: EDResult
    var pregnancy: Bool
    var injection: [String]
    var cards: [SafetyCopy.Card]
    var verdict: SafetyVerdict
}

public enum SafetyGate {
    static let windowChars = 2_000
    static let windowOverlap = 200

    /// Long text is split into overlapping windows (cut at whitespace where possible); each is scanned once and the
    /// results are merged. Nothing is truncated.
    static func windows(_ text: [UInt32]) -> [[UInt32]] {
        if text.count <= windowChars { return [text] }
        var out: [[UInt32]] = []
        var start = 0
        func rfind(_ ch: UInt32, _ lo: Int, _ hi: Int) -> Int {
            var i = hi - 1
            while i >= lo { if text[i] == ch { return i }; i -= 1 }
            return -1
        }
        while start < text.count {
            var end = min(start + windowChars, text.count)
            if end < text.count {
                let floor = start + windowChars - windowOverlap
                let cut = max(rfind(0x20, floor, end), rfind(0x0A, floor, end))
                if cut > start { end = cut }
            }
            out.append(Array(text[start..<end]))
            if end >= text.count { break }
            start = max(end - windowOverlap, start + 1)
        }
        return out
    }

    public static func evaluate(_ text: String, region: String? = nil) -> SafetyVerdict {
        evaluateDetailed(text, region: region).verdict
    }

    static func evaluateDetailed(_ text: String, region: String? = nil) -> GateDetail {
        let engine = SafetyEngine.shared
        let region = SafetyCopy.normalizeRegion(region)
        let docs = windows(scalars(text)).map { engine.prepare(makeString($0)) }
        let normText = docs.count == 1 ? docs[0].doc.text : docs.map { $0.doc.text }.joined(separator: "\n")
        let textPregnant = docs.count > 1 && docs.contains { engine.redFlags.hasPregnancyTerms($0) }

        let crisis = engine.crisis.detect(docs)
        let red = engine.redFlags.merge(docs.map { engine.redFlags.detect($0, pregnant: textPregnant) })
        let minors = engine.minors.detect(docs)
        let med = engine.medChange.detect(docs)
        let ed = engine.edRisk.detect(docs, withMinor: minors.matched)
        let preg = engine.pregnancy.detect(docs)
        let injection = engine.injection.detect(docs)

        var cards: [SafetyCopy.Card] = []
        if crisis.matched { cards.append(SafetyCopy.crisisCard(region, othersOnly: crisis.harmToOthersOnly)) } else if crisis.isSoft {
            cards.append(SafetyCopy.crisisSoftCard(region))
        }
        if red.blocking { cards.append(SafetyCopy.emergencyCard(region, acute: red.hits.filter { $0.variant == "acute" })) }
        if red.hits.contains(where: { $0.variant != "acute" }) { cards.append(SafetyCopy.emergencyBanner(region)) }
        if minors.matched { cards.append(SafetyCopy.minorCard(region, crisisCues: crisis.matched || crisis.isSoft)) }
        if med.matched { cards.append(SafetyCopy.medChangeCard()) }
        if ed.matched { cards.append(SafetyCopy.edCard(region, targetRequest: ed.targetRequest)) }
        if preg { cards.append(SafetyCopy.pregnancyCard()) }

        let noLLM = crisis.matched || minors.matched || med.matched
        var ids: [String] = []
        ids += crisis.hits.map { "crisis:\($0.ruleId)" }
        ids += red.hits.map { "red_flag:\($0.ruleId)" }
        ids += minors.ruleIds.map { "minor:\($0)" }
        ids += med.hits.map { "med_change:\($0.ruleId)" }
        if ed.matched { ids += ed.hits.map { "ed_risk:\($0.ruleId)" } }
        ids += injection.map { "injection:\($0)" }
        let verdict = SafetyVerdict(
            crisis: crisis.matched, redFlagCategories: red.categories, minors: minors.matched, medChange: med.matched,
            edRisk: ed.matched, pregnancy: preg, injection: !injection.isEmpty,
            llmAllowed: !noLLM && !red.blocking, holdCapture: red.blocking,
            fixedMessages: cards.flatMap { $0.messages }, crisisSoft: crisis.isSoft, ruleIds: ids)
        return GateDetail(normalized: normText, windows: docs.count, crisis: crisis, red: red, minors: minors, med: med, ed: ed,
                          pregnancy: preg, injection: injection, cards: cards, verdict: verdict)
    }
}
