import Foundation
import JarvisAdvisor
import JarvisCore
import JarvisSuite

/// A sentence about what is on the user's own list, although its words sound like health: "move the dentist call an hour later". The words are
/// the name of a reminder and nothing is told about anybody's health, so it is not passed to Vitalis.
///
/// The model may not read such a name, and it does not: the name is replaced by the reminder's reference, and what is left has to pass the same
/// consent rule as every other sentence. Anything told besides ("my tooth hurts") fails it, and the health step has the sentence as before.
enum ListTalk {
    /// `sentence`: with references for the names. `tasks`: what they stand for.
    struct Named { let sentence: String, tasks: [TaskItem], tested: String }

    /// "Check-up" is one word, and its "-up" goes with the name.
    private static let after = #"(?:-(?:up|in|out|on|off|down)\b)?(?:(?:'s)?(?: (?:appointment|visit|reminder|task|thing|one|call|meeting|session|wal[aie]|kaam|ka|ki|ko))*)"#

    /// nil: no open task is named in it.
    static func named(_ raw: String, _ open: [TaskItem], ref: (UUID) -> String) -> Named? {
        let text = raw.replacingOccurrences(of: "\u{2019}", with: "'")
        let words = text.split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
        var out = text, plain = text, found: [TaskItem] = []
        // The task with most of its words in the sentence first. Two that fit alike stand there together: which one is asked later, by code.
        var groups: [Set<String>: [TaskItem]] = [:]
        for t in open { let hits = OwnerWords.stems(t.title).intersection(OwnerWords.stems(raw)); if !hits.isEmpty { groups[hits, default: []].append(t) } }
        var used = Set<String>()
        for (hits, tasks) in groups.sorted(by: { ($0.key.count, $1.key.sorted().joined()) > ($1.key.count, $0.key.sorted().joined()) }) {
            guard hits.isDisjoint(with: used), tasks.count <= 3 else { continue }
            let own = words.filter { !OwnerWords.stems($0).isDisjoint(with: hits) }.map { NSRegularExpression.escapedPattern(for: $0.hasSuffix("'s") ? String($0.dropLast(2)) : $0) }
            guard !own.isEmpty else { continue }
            let any = "(?:" + Set(own).sorted { $0.count > $1.count }.joined(separator: "|") + ")"
            let rx = try! NSRegularExpression(pattern: #"\b"# + any + #"\b(?: (?:(?:the|my|a|an|to|with|about|for|of|and) )*"# + any + #"\b)*"# + after, options: [.caseInsensitive])
            func put(_ s: String, _ x: String) -> String { rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: x) }
            out = put(out, "reminder " + tasks.map { ref($0.id) }.joined(separator: " or ")); plain = put(plain, "project")
            used.formUnion(hits); found += tasks
        }
        return found.isEmpty ? nil : Named(sentence: out, tasks: found, tested: plain)
    }

    /// What people do with a list. Taking, feeling and hurting are not in here.
    private static let deals = Rx(#"\b(?:mov(?:e|ed|ing)|push|shift|postpone|reschedule|bring|delay|change|set|make|rename|mark|tick|check off|cross|complete[d]?|done|finished|filed|sorted|taken care of|over|delete|remove|cancel|clear|drop|scrap|bin|erase|get rid|take .+ off|off (?:my|the) list|(?:don'?t|no longer) need|snooze|when|what time|what day|at what|do i have|did i|have i|is there|is .+ (?:on|still|due|already)|haven'?t|not .+ yet|went to|been to|attended|called|sent|paid|bought|got|reminder|my list|the list|hata\w*|hatt?a do|(?:kar|ho|le|bhej|bhar|de) (?:do|dena|diya|di|gaya|gayi|aaya|aayi|liya|li)|kab|kitne baje|kis din|kaun ?se din|d[ae]+l (?:do|dena)|badal\w*|khisk\w*|aage|nika+l\w*)\b"#)

    /// What was or was not eaten, drunk, taken or felt is told, whatever the reminder is called.
    private static let told = Rx(#"\b(?:feel\w*|felt|drink|drank|drunk|eat|ate|eaten|take my|took|taken my|sleep|slept|hurts?|pain|(?:did i|have i|haven'?t|didn'?t) (?:take|had|have)|neglect\w*|pee|pi li\w*|kha li\w*)\b"#)

    /// The sentence deals with something on the list, and without its name it is no health sentence.
    static func about(_ raw: String, _ open: [TaskItem], ref: (UUID) -> String = { _ in "t" }) -> Named? {
        guard raw.count <= 300, let n = named(raw, open, ref: ref), deals.matches(n.tested), !told.matches(raw), Sensitivity.category(of: raw, default: "general") != "relationship", !HealthCue.matches(n.tested), !HealthClauses.matches(n.tested), !CrisisCue.matches(raw) else { return nil }
        return n
    }

    private static let asks = Rx(#"\b(?:remind me|(?:a|the|another) reminder|nudge me|ping me|alert me|yaad dil\w*|reminder (?:laga|daal|set)\w*)\b"#)
    private static let provider = Rx(#"\b(?:doctors?|dr\.?|dentists?|physio(?:therapist)?|dermatologist|cardiologist|check-?up|pharmacy|chemist)\b"#)
    private static let errand = Rx(#"\b(?:call|ring|phone|book|email|message|text|visit|go to|meet|see|pay|collect|pick up|appointment)\b"#)
    /// "Remind me to call the dentist at ten": an errand like any other. Medicine, symptoms and doses are not.
    static func isErrand(_ raw: String) -> Bool {
        guard asks.matches(raw), provider.matches(raw), errand.matches(raw) else { return false }
        let rest = provider.removing(from: raw, with: "office")
        return !HealthCue.matches(rest) && !HealthClauses.matches(rest) && !CrisisCue.matches(raw)
    }
}
