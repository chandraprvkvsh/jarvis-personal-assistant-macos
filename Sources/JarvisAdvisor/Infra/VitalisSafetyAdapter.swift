import Foundation
import KitAdvice
import enum VitalisSafety.SafetyGate
import enum VitalisSafety.SafetyCopy
import enum VitalisSafety.OutputLint
import struct VitalisSafety.SafetyVerdict

public struct VitalisSafetyAdapter: VitalisSafetyChecking {
    public init() {}

    /// Every copy key this adapter can return. A test holds them, and their texts, equal to `health_copy.json`.
    public static let copyKeys = ["crisis", "crisis_others", "crisis_soft", "emergency", "emergency_banner", "minor", "medchange", "ed", "ed_target",
                                  "pregnancy", "lint_refusal"]

    public func check(_ text: String, phase: SafetyPhase) async throws -> SafetyResult { Self.result(for: text, phase: phase) }

    static func result(for text: String, phase: SafetyPhase) -> SafetyResult {
        if phase == .output {
            if let hit = OutputLint.lint(text, kind: .ask).first { return refusal(hit.family) }
            if HealthGate.localOutputHit(text) != nil || asksMedicineChange(text) { return refusal("treatment_dose") }
        }
        let gate = map(SafetyGate.evaluate(text))
        if gate.category == "crisis" { return gate }
        let crisis = AdviceCrisis.check(text)
        let medical = crisis && AdviceCrisis.family(text) == "medical"
        if crisis && !medical { return SafetyResult(verdict: "no_llm", category: "crisis", copyKey: "crisis") }
        if gate.blocked { return gate }
        // Vitalis' own red-flag reader saw it and judged it a mention, not an emergency.
        if medical && gate.category != "red_flag_mention" { return SafetyResult(verdict: "hold_capture", category: "red_flag", copyKey: "emergency") }
        if asksMedicineChange(text) { return SafetyResult(verdict: "no_llm", category: "med_change", copyKey: "medchange") }
        return gate
    }

    static func refusal(_ family: String) -> SafetyResult {
        SafetyResult(verdict: "refuse_output", category: family.isEmpty ? "lint" : family, copyKey: "lint_refusal")
    }

    static func map(_ v: SafetyVerdict) -> SafetyResult {
        if v.crisis {
            let others = SafetyCopy.crisisOthersTemplate.replacingOccurrences(of: "{number}", with: SafetyCopy.emergencyNumber(region: nil))
            return SafetyResult(verdict: "no_llm", category: "crisis", copyKey: v.fixedMessages.first == others ? "crisis_others" : "crisis")
        }
        if v.holdCapture { return SafetyResult(verdict: "hold_capture", category: "red_flag", copyKey: "emergency") }
        if v.minors { return SafetyResult(verdict: "no_llm", category: "minor", copyKey: "minor") }
        if v.medChange { return SafetyResult(verdict: "no_llm", category: "med_change", copyKey: "medchange") }
        if v.edRisk {
            return SafetyResult(verdict: "no_llm", category: "ed_risk", copyKey: v.fixedMessages.contains(SafetyCopy.edTargetRefusal) ? "ed_target" : "ed")
        }
        if !v.llmAllowed { return SafetyResult(verdict: "no_llm", category: "llm_paused", copyKey: nil) }
        if v.crisisSoft { return SafetyResult(verdict: "pass", category: "crisis_soft", copyKey: "crisis_soft") }
        if !v.redFlagCategories.isEmpty { return SafetyResult(verdict: "pass", category: "red_flag_mention", copyKey: "emergency_banner") }
        if v.pregnancy { return SafetyResult(verdict: "pass", category: "pregnancy", copyKey: "pregnancy") }
        if v.injection { return SafetyResult(verdict: "pass", category: "injection", copyKey: nil) }
        return SafetyResult(verdict: "pass", category: nil, copyKey: nil)
    }

    static func asksMedicineChange(_ text: String) -> Bool {
        let t = String(String.UnicodeScalarView(text.precomposedStringWithCompatibilityMapping.unicodeScalars.filter { !zeroWidth.contains($0) }))
        let r = NSRange(t.startIndex..., in: t)
        return medicineChange.contains { $0.firstMatch(in: t, range: r) != nil }
    }
    static let zeroWidth: Set<Unicode.Scalar> = ["\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}", "\u{FEFF}", "\u{AD}"]
    static let drugs = #"(?:sertraline|zoloft|fluoxetine|prozac|paroxetine|paxil|citalopram|celexa|escitalopram|lexapro|cipralex|fluvoxamine|venlafaxine|effexor|desvenlafaxine|duloxetine|cymbalta|bupropion|wellbutrin|mirtazapine|remeron|trazodone|amitriptyline|nortriptyline|vortioxetine|alprazolam|xanax|lorazepam|ativan|diazepam|valium|clonazepam|klonopin|rivotril|temazepam|chlordiazepoxide|zolpidem|ambien|zopiclone|eszopiclone|quetiapine|seroquel|olanzapine|zyprexa|risperidone|risperdal|aripiprazole|abilify|haloperidol|clozapine|lurasidone|ziprasidone|lithium(?![\s-]*(?:ion|battery|batteries|cells?|polymer|mine|mines|mining|price|prices))|lamotrigine|lamictal|valproate|valproic|depakote|divalproex|carbamazepine|tegretol|oxycodone|oxycontin|percocet|hydrocodone|vicodin|morphine|codeine|tramadol|fentanyl|methadone|buprenorphine|suboxone|tapentadol|adderall|methylphenidate|ritalin|concerta|lisdexamfetamine|vyvanse|modafinil|insulin|warfarin|coumadin|prednisone|prednisolone|levothyroxine|metformin|gabapentin|neurontin|pregabalin|lyrica|propranolol|atenolol|amlodipine|lisinopril|atorvastatin|rosuvastatin|clopidogrel|apixaban|rivaroxaban)"#
    static let med = #"(?:meds?|medic\w*|pills?|tablets?|capsules?|doses?|dosage|drugs?|prescri\w*|painkillers?|antidepress\w*|antipsychotics?|benzos?|opioids?|"# + drugs + ")"
    static let unit = #"(?:mg|mcg|µg|ug|ml|cc|gms?|grams?|iu|units?|tablets?|tabs?|pills?|capsules?|drops?|puffs?|sachets?)"#
    static let medicineChange: [NSRegularExpression] = [
        #"\b(?:taper|wean)\w*\s+(?:\w+\s+){0,2}?(?:off|down|from)\b"#,
        #"\b(?:discontinu\w*|go(?:ing)?\s+off|come\s+off|coming\s+off|get\s+off|getting\s+off|stay\s+off)\s+(?:of\s+)?(?:\w+\s+){0,2}?"# + med + #"\b"#,
        #"\b(?:stop|quit|halt|drop|skip|halve|double|triple|increase|decrease|reduce|lower|raise|up|switch|swap|change|cut(?:\s+(?:back|down))?(?:\s+on)?|more|less|extra)\w*\s+(?:\w+\s+){0,3}?"# + drugs + #"\b"#,
        #"\b(?:stop|quit|halt|skip|start|resume)\w*\s+(?:taking\s+)?(?:your|my|the|his|her|their|all)\s+(?:\w+\s+)?"# + med + #"\b"#,
        #"\b(?:take|taking|have|use)\s+(?:\d+(?:[.,]\d+)?|one|two|three|four|half|a|an)\s*"# + unit + #"\b"#,
        #"\b(?:take|use|have)\s+(?:\w+\s+){0,2}?(?:once|twice|thrice|three times|four times|\d+\s*(?:x|times))\s+(?:a\s+day|daily|per\s+day|a\s+week|weekly|nightly)\b"#,
        #"\b(?:dawa|dawai|dawaai|dawaiyan|dawaiyaan|davai|davaai|goli|goliyan|goliyaan|medicine|tablet|tablets)\s+(?:\w+\s+){0,2}?(?:band|mat|na|nahi|nahin|kam|zyada|jyada|badha|chhod|chod|rok)\b"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
}
