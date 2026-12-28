import Foundation

public enum ClaimLint {
    public static let line = "I have not changed anything."

    static let past = "added|created|sent|emailed|messaged|texted|deleted|removed|moved|rescheduled|postponed|scheduled|booked|set|saved|logged|marked|completed|finished|cancell?ed|"
        + "updated|changed|cleared|turned (?:on|off)|opened|closed|paid|ordered|submitted|posted|shared|replied|reminded|noted|recorded|stored|arranged|notified|archived|restored"
    static let base = "add|create|send|email|message|text|delete|remove|move|reschedule|postpone|schedule|book|set|save|log|mark|complete|finish|cancel|"
        + "update|change|clear|turn (?:on|off)|open|close|pay|order|submit|post|share|reply|remind|note|record|store|arrange|notify|archive|restore"
    static let adverb = "(?: (?:just|already|now|also|successfully|definitely|certainly|immediately|gone ahead and|went ahead and|quickly))*"
    /// "I have added", "I just sent", "I'll remind", "I'm adding".
    static let ownPattern = "\\b(?:I|we)(?:'ve| have|'d already| had)?\(adverb) (?:\(past))\\b|\\b(?:I|we)(?:'ll| will|'m going to| am going to|'re going to| are going to)\(adverb) (?:\(base))\\b"
        + "|\\bI(?:'m| am)\(adverb) (?:adding|creating|sending|emailing|messaging|texting|deleting|removing|moving|rescheduling|scheduling|booking|setting|saving|logging|marking|cancell?ing|updating)\\b"
        + "|\\bmaine\\b.{0,60}\\b(?:kar|bhej|hata|daal|dal|laga|rakh|likh|bana) (?:diya|di|diye|dia)\\b"
    static let own = Rx(ownPattern, ci: true)
    /// "The reminder has been set", "Reminder added", "Done!" with nothing cited. With a citation it repeats what the user's data says.
    static let barePattern = "\\b(?:has|have)\(adverb) been\(adverb) (?:\(past))\\b|\\bis now\(adverb) (?:\(past))\\b|\\b(?:reminder|task|note|event|email|message|meeting|invite|entry)s?\(adverb) (?:\(past))\\b"
        + "|^\\W*(?:(?:all )?done|all set|sorted|ho gaya|kar diya)\\b\\W*$"
    static let bare = Rx(barePattern, ci: true)

    /// True when the sentence says that something was or will be done. Checked in every form in which it could be shown or heard.
    public static func claims(_ sentence: String) -> Bool {
        let cited = AnswerChecks.cite.search(sentence) != nil
        let plain = AnswerChecks.cite.sub(sentence, with: "").replacingOccurrences(of: "\u{2019}", with: "'")
        return HealthGate.displayForms(plain).contains { own.search($0) != nil || !cited && bare.search($0) != nil }
    }

    public static func clean(_ text: String) -> String {
        let all = AnswerChecks.claims(text)
        guard all.contains(where: claims) else { return text }
        var out: [String] = []
        for s in all { if !claims(s) { out.append(s) } else if out.last != line { out.append(line) } }
        return out.joined(separator: " ")
    }
}
