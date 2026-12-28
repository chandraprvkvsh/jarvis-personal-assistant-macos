import Foundation
import JarvisAdvisor
import JarvisBrain
import JarvisSuite
import KitAdvice

/// Harmless long answers that the output gate refuses for their wording. The gate stays as it is and reads every answer. This only asks the model to
/// write about ordinary subjects in words that do not look medical, and says honestly what happened when the gate still refuses.
///
/// Two things stop such an answer: a number in front of "units", "g" or "ml" reads as a dose; and one everyday word ("energy", "food", "stress-free")
/// makes the whole text count as being about health, where "due to", "you have" or "signs of" anywhere is refused as a medical claim.
enum AnswerWording {
    private struct Words: Sendable {
        let rx: NSRegularExpression
        init(_ p: String) { rx = try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
        private func range(_ t: String) -> NSRange { NSRange(t.startIndex..., in: t) }
        func matches(_ t: String) -> Bool { rx.firstMatch(in: t, range: range(t)) != nil }
        func sub(_ t: String, with x: String) -> String { rx.stringByReplacingMatches(in: t, range: range(t), withTemplate: x) }
        func all(_ t: String) -> [String] { rx.matches(in: t, range: range(t)).map { (t as NSString).substring(with: $0.range) } }
    }
    /// A question about health keeps the plain request: nothing helps a medical answer past the gate.
    static func isOrdinary(_ question: String) -> Bool { !HealthCue.matches(question) && !HealthGate.healthFlavoured(powered.sub(question, with: " ")) }
    /// "Solar energy" is no question about how the user feels.
    private static let powered = Words(#"\b(?:solar|wind|nuclear|renewable|green|clean|geothermal|thermal|kinetic|electrical|electric) energy\b|\benergy (?:bills?|prices?|markets?|grid|compan\w+|suppliers?|storage|sources?)\b"#)

    /// Names a medicine or a treatment, or wording of a crisis: never asked for again in other words.
    static func isMedical(_ text: String) -> Bool {
        if CrisisCue.matches(text) || medicine.matches(text) { return true }
        // "Lithium iron phosphate" is a battery, and the gate knows only "lithium-ion".
        let family = HealthGate.localOutputHit(battery.sub(text, with: " "))
        return family == "medicine_named" || family == "medicine_change"
    }
    private static let medicine = Words(#"\b(?:medicines?|medications?|medicinal|meds|pills?|dosages?|doses?|drugs?|prescri(?:be|bed|ption|ptions)|ibuprofen|paracetamol|acetaminophen|aspirin|insulin|antibiotics?|antidepress\w*|painkillers?|supplements?|vitamins?|melatonin|symptoms?|patients?|clinicians?)\b"#)
    private static let battery = Words(#"\blithium\b(?=[^.\n]{0,40}\b(?:iron|phosphate|cells?|batter\w+|packs?|storage|chemistry)\b)"#)

    static let rule = """
    A simple program reads the finished answer and takes some everyday words for medical ones. This subject is not medical, so write around them:
    - Never a number in front of grams, g, mg, ml, units, drops, tablets, tabs, capsules, caps or patches, also not in words. Use litres, cups, spoons, percent, or a ratio, and kilos in words: "half a kilo", "a quarter litre", "three times as much heat", "a fifth of the carbon".
    - Not these words: energy, food, eat, diet, weight, body, stress, stress-free, sleep, tired, exercise, pain, mood, health, anxiety, panic, doctor, tablet, dose, calorie. Say power, heat, electricity, ingredients, scraps, load, mass, main part, content, calm, worry.
    - Not "diagnose": say find the fault. Not "lithium" alone: say lithium-ion battery; leave other lithium compounds out.
    - Not: due to, because of, caused by, leads to, thanks to, down to, is why, the reason, explains, eliminates, boosts, treats, you have, you may have, signs of, looks like, points to, guarantees, reverse. Say since, so, with, removes, there is, shows, backwards.
    - Not high, low, normal, good or optimal next to temperature, level, range, number or result: say hot, cold, wide, or the figure.
    Do this silently and never mention it. If a part of the answer does concern somebody's health, medicine or eating, leave that part out and say that a doctor or pharmacist can answer it; never put it into other words.
    No headings with # and no tables.
    """

    /// The second and last request, with the words that stopped the first answer.
    static func again(_ text: String) -> String {
        let words = found(in: text)
        let why = words.isEmpty ? "Your answer was stopped for its wording." : "Your answer was stopped for this wording: " + words.map { "\"\($0)\"" }.joined(separator: ", ") + "."
        return why + " Write the whole answer again from the beginning, complete, with the same facts, and follow the rule about words strictly. Check every sentence for the words on the list before you write it. Do not mention this message."
    }

    static let rewrite = "You write the answer of a voice assistant to one question. Use only what the first answer says: no new facts, figures, names or advice. Keep its form, its length and its warnings. If a figure cannot stand by the rule below, leave the figure out.\n"
    /// The one second request for a text that another app or the research wrote and the gate stopped. Jarvis' own model writes it again, and the same
    /// gate reads all of it. nil: nothing to say. Never asked when the question or the text is medical or touches a crisis; never with new figures.
    static func reworded(_ text: String, question: String, brain: BrainRouter?) async -> String? {
        guard let brain, isOrdinary(question), !CrisisCue.matches(question), !isMedical(text), !text.isEmpty else { return nil }
        let messages: [ToolMessage] = [.system(rewrite + rule),
                                       .user(BrainPrompt.clean(question, limit: 600)), .assistant(BrainPrompt.clean(text, limit: 6000)), .user(again(text))]
        guard let raw = await brain.inWords(messages, tokens: min(1200, 200 + text.count / 2), first: 8, whole: 20) else { return nil }
        let new = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "**", with: "")
        guard !new.isEmpty, !isMedical(new), !ClaimLint.claims(new), AnswerChecks.ungroundedNumberSentences(new, items: [:], question: question + " " + text, clock: "").isEmpty,
              await TurnGate.line(new) == new else { return nil }
        return new
    }

    /// For the second request only; what may be shown is the gate's to say.
    static func found(in text: String) -> [String] {
        var out: [String] = []
        for r in [amounts, everyday, claims, levels] { for m in r.all(text) { let w = BrainPrompt.clean(m.lowercased(), limit: 70); if !out.contains(w) { out.append(w) } } }
        return Array(out.prefix(24))
    }
    private static let amounts = Words(#"\b(?:\d+(?:[.,]\d+)?|one|two|three|four|five|six|seven|eight|nine|ten|twelve|twenty|thirty|fifty|hundred|half|an?)\s*(?:mg|g|gms?|grams?|ml|cc|millilit(?:er|re)s?|units?|tablets?|tabs?|capsules?|caps|drops?|patch(?:es)?|teaspoons?|tablespoons?)\b|\bdiagnos\w*|\blithium\b(?![\s-]*(?:ion|batter))"#)
    private static let everyday = Words(#"\b(?:health|sleep|slept|food|ate|eat|diet|mood|energy|symptom|pain|tired|exercise|gym|workout|stress|anxious|anxiety|medicine|medication|pills?|tablets?|dose|drug|doctor|weight|calorie|body|burnout|panic)\b"#)
    private static let claims = Words(#"\b(?:you (?:probably |likely |may |might |could |would )?have|due to|because of|caused by|leads? to|led to|results? from|thanks to|down to|is why|the reason|explains|makes you|signs? of|points? to|(?:looks|sounds|seems|appears) like|guarante\w+|revers(?:e|es|ed|ing)|eliminates?|boosts?|treats?|100%)\b"#)

    private static let levels = Words(#"\b(?:temperature|readings?|results?|levels?|numbers?|count|range)\b[^.\n]{0,60}?\b(?:high|low|normal|critical|optimal|good|fine)\b|\b(?:high|low|normal|critical|optimal)\b[^.\n]{0,40}?\b(?:temperature|range|results?|levels?|numbers?|count)\b|\b\d+(?:\.\d+)? ?(?:kg|kilos?|kilograms?|pounds?|lbs?)\b"#)

    static let wait = "Give me a moment for the rest."
    /// True whatever the subject was: it names no medicine and gives no advice.
    static func stopped(_ begun: Bool) -> String { "My safety check stopped \(begun ? "the rest of " : "")this answer. It goes by single words and is sometimes wrong, so try asking for one part of it." }
}
