import Foundation

/// "Undo" and "lock down" in all the ways people say them, read once, by code, before any router and at every door. What comes out is the one
/// short form that every reader behind it knows, so none of them needs a list of its own and no model is asked.
///
/// The sentence is taken apart at its pauses. Every part must be the request itself or something said around it ("oops", "that was wrong"); one
/// part about anything else and the sentence is left as it is. A lockdown only restricts, so there the other parts may say why.
public enum SafeWords {
    public static let undo = "undo", lock = "lock down"

    /// `last`: what Jarvis answered last, for "undo the note".
    public static func canonical(_ raw: String, last: Reply? = nil) -> String { asksToLock(raw) ? lock : asksToUndo(raw, last: last) ? undo : raw }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func hit(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    private static let lead = rx(#"^(?:(?:hey|ok|okay|jarvis|please|pls|no|nope|nah|naah|oh|oops|whoops|ugh|wait|sorry|actually|quick(?:ly)?|now|just|so|and|then|hang on|hold on|never ?mind|arre+y?|nahi+n?|yaar|bhai|suno|(?:can|could|would|will) you)\b[ ,.!]*)+"#)
    private static let tail = rx(#"(?:[ ,.!]+(?:please|pls|thanks|thank you|jarvis|now|right now|right away|immediately|at once|quick(?:ly)?|fast|for me|again|sir|yaar|abhi|jaldi|turant|na))+$"#)
    private static func parts(_ raw: String) -> [String] {
        guard raw.count <= 160 else { return [] }
        let t = raw.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"[,;:.!?\x{2026}\x{2013}\x{2014}]+(?: |$)| - "#, with: "\n", options: .regularExpression)
        return t.split(separator: "\n").map { p in
            var s = p.trimmingCharacters(in: .whitespaces)
            for r in [lead, tail] { s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "") }
            return s.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }

    // MARK: undo

    private static let it = "(?:it|that|this|(?:the|that) last (?:one|thing|change)|(?:the|my|your) last (?:change|action|step)|what you (?:just )?did|whatever you (?:just )?did|(?:it|that) all)"
    private static let was = #"(?: (?:to )?(?:(?:the way|how|as|where|like|what) )?(?:it|that|things|they) (?:was|were|had been|used to be)(?: before| earlier)?| like before| as before)"#
    private static let back = rx("^(?:undo(?: " + it + ")?|(?:un-?do|reverse|revert|roll back) " + it + "|roll " + it + " back|(?:take|bring) " + it + " back|take back " + it + "|scratch " + it + "|(?:cancel|forget|drop|scratch|ignore) what i (?:just )?(?:said|asked(?: for)?|told you)"
        + "|(?:put|change|set|move|turn|make) (?:it|that|this|them|everything) back(?:" + was + ")?|(?:put|make) (?:it|that|this)" + was + "|(?:go|change) back(?: to)?" + was
        // "Wapas pehle jaisa kar do", "galat hai, wapas le lo", "undo kar do"
        + #"|(?:(?:usko|use|isko|ise|woh|wo|yeh|ye|sab|phir se) )*(?:wapas )?(?:(?:pehle|pahle) (?:jaisa|jaise|wala|wali|jaisi)(?: tha| thi)?|wapas|undo|ulta)(?: hi)? (?:kar ?(?:do|de|dena|dijiye|o)|le ?(?:lo|le|lena)|rakh ?(?:do|dena)|la(?:o| do))(?: wapas)?)$"#)
    private static let kind = rx(#"^(?:undo|take back|reverse|revert) (?:the|that|this|my) (?:last )?(note|expense|spending|entry|decision|reminder|task|move|deletion|change)$"#)
    /// Said around it: nothing in here asks for anything else.
    private static let around = rx(#"^(?:(?:that|this|it)(?: one)?(?:'s| is| was)? (?:all )?(?:wrong|a mistake|my mistake|an accident|not right|not what i (?:meant|said|wanted|asked for)|incorrect)|my (?:bad|mistake|fault)|(?:a |by )?mistake|i (?:didn't|did not) (?:mean|want|say) (?:that|it|to)|i (?:made a mistake|misspoke|changed my mind)|wrong(?: one)?|(?:galat|galti|galati)(?: (?:hai|tha|thi|ho ga?yi?|se(?: (?:bola|ho gaya|bol diya|keh diya))?))?|scratch that|cancel that|forget (?:it|that)|don't do that|yes|yeah|haan|please)$"#)

    public static func asksToUndo(_ raw: String, last: Reply? = nil) -> Bool {
        let p = parts(raw)
        guard !p.isEmpty, p.count <= 4 else { return false }
        // "Too long, put the earlier name back", right after a new name: the old one is known to nobody but the undo.
        if let last, last.outcomes.contains(where: \.renamed), let end = p.last, hit(oldName, end), !raw.contains("?"), p.dropLast().allSatisfy({ !hit(orders, $0) && $0.split(separator: " ").count <= 6 }) { return true }
        var asked = false
        for s in p {
            if hit(back, s) { asked = true; continue }
            if let m = kind.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let last, changed(last, (s as NSString).substring(with: m.range(at: 1)).lowercased()) { asked = true; continue }
            guard hit(around, s) else { return remarkThenUndo(p, raw) }
        }
        return asked
    }
    /// "No, the old name was better, undo": the last word is the order, and what stands before it says why. Not when that asks for something itself.
    private static func remarkThenUndo(_ p: [String], _ raw: String) -> Bool {
        guard p.count > 1, !raw.contains("?"), let last = p.last, hit(onlyUndo, last) else { return false }
        let before = p.dropLast()
        return before.reduce(0) { $0 + $1.split(separator: " ").count } <= 10 && before.allSatisfy { hit(about, $0) && !hit(orders, $0) }
    }
    private static let oldName = rx("^(?:put|bring|give|get|change|set|restore|revert|go|use|take|switch|return|keep)(?: (?:it|that|this|me))?(?: back)?(?: to| with)? (?:the |its |my )?(?:earlier|old|original|previous|first|former|last|initial) (?:name|title|wording|words?|version|text|label)(?: back| again)?$")
    private static let onlyUndo = rx("^undo(?: " + it + ")?$")
    /// It speaks of what was just changed.
    private static let about = rx(#"\b(?:it|that|this|those|they|the (?:old|earlier|previous|first|last|original|other|new) \w+|before)\b"#)
    private static let orders = rx(#"^(?:remind|add|put|set|book|make|create|note|jot|log|move|push|mark|tick|buy|call|send|email|text|pay|get|order|ask|tell|write|schedule|cancel|delete|remove|rename|change)\b|\b(?:don'?t|do not|never|how|what|when|why|if|say|says|said|word|button|command|tomorrow|today)\b"#)
    /// The answer just given was about a change of this kind. Otherwise the newest change is something else, and it is not touched.
    private static func changed(_ r: Reply, _ kind: String) -> Bool {
        let line = r.answerLines.first ?? "", task = r.outcomes.contains { [.added, .completed, .rescheduled, .deleted, .snoozed].contains($0.kind) }
        switch kind {
        case "note": return line.hasPrefix("Noted: ")
        case "expense", "spending", "entry": return line.hasPrefix("Logged ")
        case "decision": return line.lowercased().hasPrefix("decision")
        case "move": return r.outcomes.contains { $0.kind == .rescheduled }
        case "deletion": return r.outcomes.contains { $0.kind == .deleted }
        case "change": return task || line.hasPrefix("Noted: ") || line.hasPrefix("Logged ")
        default: return task
        }
    }

    // MARK: lock down

    private static let me = "(?:yourself|jarvis|everything|it all|all of it|all)"
    private static let lockNow = rx("^(?:(?:i (?:want|need) you to|you (?:must|should|need to|have to)|let's) )?(?:(?:go|get|switch|enter|put yourself)(?: in(?:to)?)? (?:lock ?down|locked)(?: mode)?|(?:start|begin|activate|enable|turn on) (?:the )?(?:full |total |complete )?lock ?down(?: mode)?|(?:emergency|full|total|complete) lock ?(?:down)?|lock ?down(?: mode)?|lock (?:"
        + me + " )?(?:down )?" + me + "?(?: down)?|(?:shut|close) (?:" + me + " )(?:down )?and lock(?: (?:down|" + me + "))?|(?:sab ?kuch|sab|khud ko|apne aap ko|jarvis ko|poora) lock (?:kar ?(?:do|de|o|dena|dijiye))|lock (?:ho ja(?:o)?|kar ?(?:do|de|dena|dijiye)))$")
    /// "How do I lock you down", "remind me to lock down", "if ...", "don't": not now.
    private static let notNow = rx(#"\b(?:remind|note|remember|how|what|when|whenever|why|if|unless|after|before|later|tomorrow|don'?t|do not|never|not|unlock|lift|add|yaad|mat|nahi|nahin|kaise|kab|agar)\b|\?\s*$"#)

    public static func asksToLock(_ raw: String) -> Bool {
        let p = parts(raw)
        guard (1...4).contains(p.count), let at = p.firstIndex(where: { hit(lockNow, $0) }) else { return false }
        // "Lock" alone, or "lock it" with a word about something else beside it, is no order to Jarvis.
        guard p[at].split(separator: " ").count > 1 || p[at].lowercased().hasPrefix("lockdown") else { return false }
        return !hit(notNow, raw)
    }
}
