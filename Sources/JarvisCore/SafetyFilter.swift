import Foundation

/// Text the model writes (chat replies, future persona lines) is checked before it is shown or spoken.
/// Templates are the floor; anything the filter rejects is replaced by a template.
public enum SafetyFilter {
    static let blocked = try! NSRegularExpression(pattern: [
        #"\b(body|weight|fat|obese|ugly|skinny|looks)\b"#,
        #"\b(family|mother|mom|mum|father|dad|wife|husband|kids?|children|girlfriend|boyfriend|marriage|divorce)\b"#,
        #"\b(health|ill|illness|sick|disease|cancer|doctor|death|die|dying|dead|suicide|kill|funeral)\b"#,
        #"\b(debt|loan|loans|broke|poor|bankrupt|bankruptcy|salary|poverty|rent money)\b"#,
        #"\b(idiot|stupid|moron|dumb|worthless|useless|pathetic|loser|hate you|shut up)\b"#,
        #"https?://|www\\.|\\.com\\b|\\.org\\b|\\.net\\b"#,
        #"\bi\s+(?:have\s+|had\s+|just\s+|already\s+)?(?:emailed|called|texted|told|notified|informed|messaged|sent|reported|alerted)\b"#,
    ].joined(separator: "|"), options: [.caseInsensitive])

    /// Words that say something was or will be done. The model only proposes, and its own words are shown only when nothing was changed, so
    /// there they are always untrue ("Deleted the Wake up reminder." after the deletion had been dropped).
    static let claim = try! NSRegularExpression(pattern: [
        #"\b(?:deleted|removed|cleared|cancell?ed|added|created|scheduled|rescheduled|moved|snoozed|postponed|marked|completed|updated|saved|noted|undone|restored|reminder set|crossed off|taken (?:off|care))\b"#,
        #"^(?:all )?done\b|\b(?:it'?s|it is|that'?s|they'?re|consider (?:it|that)) (?:now )?(?:done|gone|set)\b"#,
        #"\b(?:i'?ll|i will|i'?ve|i have|i'?m|i am|let me)\s+(?:now |just |go ahead and |going to |gonna )*(?:delet|remov|clear|cancel|add|creat|set|schedul|reschedul|mov|snooz|mark|remind|undo|updat|drop|get rid|getting rid|tak|not(?:e|ing)\b|remember|sav|postpon)\w*"#,
    ].joined(separator: "|"), options: [.caseInsensitive])
    public static func claimsAChange(_ text: String) -> Bool { claim.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }

    /// The cleaned text, or nil when it must not be shown. Long text is cut at 180 characters.
    public static func clean(_ text: String, limit: Int = 180) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard !t.isEmpty else { return nil }
        if blocked.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return nil }
        if t.contains(where: { "{}[]<>".contains($0) }) { return nil }
        return String(t.prefix(limit))
    }

    /// A form of address ("sir", "boss"): one short plain word or two, no insults, nothing sensitive.
    public static func cleanAddress(_ value: String) -> String? {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard v.count >= 2, v.count <= 12, v.range(of: #"^[A-Za-z][A-Za-z '\\-]*$"#, options: .regularExpression) != nil else { return nil }
        return clean(v)
    }
}
