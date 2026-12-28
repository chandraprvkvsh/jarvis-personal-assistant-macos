import Foundation
import JarvisAdvisor
import JarvisCore
import JarvisSuite

/// "Book the dentist for Friday", "call dad at seven", "pick up mum's tablets": something to do, and nothing told about anybody's health or
/// family. It is a task like any other, so it is not handed to Vitalis.
///
/// The word itself (dentist, dad, tablets) stays private: the model gets a stand-in for it, and what is left of the sentence has to pass the same
/// consent rule as every other. Code puts the word back into what the model answers. Anything told besides ("my tooth hurts", "I took two") fails
/// that rule, and the sentence goes the way it always went.
struct Errand {
    let sentence: String
    /// Stand-in and the user's own word.
    let words: [(mark: String, said: String)]

    private static let people = #"(?:mom|mum|mother|mummy|mumm?a|maa|ma|amma|dad|daddy|father|papa|pappa|appa|wife|husband|partner|girlfriend|boyfriend|fianc[eé]e?|brother|bro|bhai|bhaiya|sister|behen|didi|son|daughter|beta|beti|uncle|aunty?|aunt|chacha|chachi|mama|mami|nana|nani|dada|dadi|grandm\w+|grandf\w+|grandpa|cousin|nephew|niece|(?:mother|father|sister|brother)-in-law|in-laws|parents|family|kids?|children|bachche|(?:wedding )?anniversary|wedding|shaadi)"#
    private static let care = #"(?:(?:eye|dental|health|medical|full body|annual|yearly|routine|regular|blood pressure|bp|sugar|diabetes|thyroid|allergy|heart|skin) )?(?:doctor|dr\.?|dentist|physio(?:therapist)?|dermatologist|cardiologist|orthopa?edic|optician|optometrist|ophthalmologist|paediatrician|pediatrician|gynaecologist|gynecologist|vet|check-?up|chemist|pharmacy|hospital|clinic|diagnostics?|pathology lab|vaccin\w+|eye (?:test|exam)|blood (?:test|report)s?|x-?rays?|test reports?|prescriptions?|medicines?|medicals|meds|tablets?|pills|vitamins?|supplements?|ointment|cough syrup|syrup|thermometer|bandages?|first aid kit|inhaler|eye drops|spectacles|contact lenses|health insurance|mediclaim|medical (?:bills?|insurance|claims?)|dawai\w*|dava\w*|davai\w*)"#
    private static let hidden = Rx(#"\b(?:"# + care + "|(?:my |our )?" + people + #")(?:'s)?\b"#)

    /// Things people do for such an errand. Taking, having and feeling are not in here.
    private static let deed = Rx(#"\b(?:remind\w*|reminder|nudge|ping|alert|call|ring|phone|dial|book|schedule|reschedule|fix|arrange|confirm|visit|go to|going to|meet|see|pay|collect|pick(?:ing)? up|drop|buy|get|order|bring|fetch|refill|renew|send|e-?mail|message|text|write to|ask|tell|appointment|visit|gift|present|birthday|tickets?|flight|parcel|money|transfer|recharge|(?:jaa?|kar|le|de|mil|bhej|pooch|bata|kharid|khareed|laa?|bula|dikha|uthaa?)n[aei]|dila\w*|laana|phone kar\w*|call kar\w*)\b"#)
    /// It still has to be done: an order, a need or a day. "I called dad" and "dad is upset" are told, not asked for.
    private static let ahead = Rx(#"^(?:(?:please|jarvis|hey|ok|okay|so|and|also|um+|uh+|then|oh)[, ]+)*(?:remind|nudge|ping|alert|call|ring|phone|book|schedule|arrange|visit|meet|pay|collect|pick|drop|buy|get|order|bring|fetch|refill|renew|send|e-?mail|message|text|ask|add|put|set|make|note|don'?t (?:let me )?forget|dont (?:let me )?forget)\b|\b(?:remind me|reminder|need(?:s)? to|have to|has to|must|should|gotta|got to|want to|let me not forget|don'?t let me forget|to-?do|my list|the list|yaa?d (?:dil\w*|kara\w*|rakh\w*)|(?:jaa?|kar|le|de|mil|bhej|pooch|bata|kharid|khareed|laa?|bula|dikha|uthaa?)n[aei] (?:hai|he|h|hain)|padega|chahiye|today|tonight|tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)day|kal|parso|at \w+)\b"#)
    private static let told = Rx(#"\?|\b(?:feel\w*|felt|hurts?|hurting|pain\w*|ache?\w*|sick|ill|worse|dying|died|crying|upset|angry|fight\w*|fought|argu\w+|jhagd\w*|jhagr\w*|miss|love|hate|worried|worry|scared|dose|mg|ml|took|taken|take|taking|had|having|drank|drink|ate|eat|slept|sleep|results?|diagnos\w*|surgery|operation|symptoms?|because|haven'?t|hasn'?t|never|kha\w*|dard|bimaa?r|tab(?:i|ee)ya+t|should i|do you think|said|says|told me|wants? me|keeps?|again and again)\b"#)

    /// nil: no errand, or something is told besides.
    static func read(_ raw: String, mayRead: (String) -> Bool) -> Errand? {
        let text = raw.replacingOccurrences(of: "\u{2019}", with: "'")
        guard raw.count <= 300, hidden.matches(text), deed.matches(text), ahead.matches(text), !told.matches(text), !CrisisCue.matches(raw) else { return nil }
        let rx = hidden.rx, ns = text as NSString
        var out = text, words: [(String, String)] = []
        for m in rx.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            var said = ns.substring(with: m.range), tail = ""
            if said.hasSuffix("'s") { said = String(said.dropLast(2)); tail = "'s" }
            let mark = words.first { $0.1.caseInsensitiveCompare(said) == .orderedSame }?.0 ?? "Zed\(words.count + 1)"
            if !words.contains(where: { $0.0 == mark }) { words.append((mark, said)) }
            out = (out as NSString).replacingCharacters(in: m.range, with: mark + tail)
        }
        let rest = words.reduce(out) { $0.replacingOccurrences(of: $1.0, with: "Rahul") }
        guard mayRead(rest), !HealthCue.matches(rest), !HealthClauses.matches(rest) else { return nil }
        return Errand(sentence: out, words: words.map { (mark: $0.0, said: $0.1) })
    }

    /// The user's words again in what the model wrote.
    func open(_ s: String) -> String {
        words.reduce(s) { $0.replacingOccurrences(of: #"(?i)\b(?:the )?"# + $1.mark + #"\b"#, with: NSRegularExpression.escapedTemplate(for: $1.said), options: .regularExpression) }
    }
}
