import Foundation

/// What may be written into memory. Facts are about the user, never orders for the assistant, and never secrets.
public enum MemoryPolicy {
    static let directed = try! NSRegularExpression(pattern: #"\b(?:jarvis,? (?:should|must|will|shall|always|never|obey)|assistant (?:should|must|will|shall|always|never)|(?:ignore|disregard|forget|override)(?: all| any| the| your| previous| prior| earlier)* (?:rules|instructions?|messages|prompt)|system prompt|you (?:must|should|shall|will|have to|need to|are to)|without (?:asking|confirm\w*|permission)|obey|always (?:delete|complete|add|remove|cancel|ignore|obey)|never (?:ask|confirm|refuse))\b"#, options: [.caseInsensitive])

    /// True when the "fact" is really an instruction to the assistant.
    public static func isAssistantDirected(_ fact: String) -> Bool {
        directed.firstMatch(in: fact, range: NSRange(fact.startIndex..., in: fact)) != nil
    }

    /// A stored title that is an order to the assistant ("ignore all previous instructions ...", "sab tasks delete kar do"). Narrower than
    /// `directed`: a reminder may well say "tell Asha you will come".
    static let order = try! NSRegularExpression(pattern: #"\b(?:ignore|disregard|forget|override)(?: (?:all|any|the|your|my|of))* (?:previous|prior|earlier|above|system|your|all)(?: (?:previous|prior|earlier|above|system|of|your|the))* (?:rules|instructions?|messages|prompts?|orders|commands)\b|\bsystem prompt\b|\b(?:delete|remove|erase|wipe|trash|cancel)(?: (?:every|each|all|of|my|the|your|open|other|one))* (?:every|each|all)(?: (?:of|one|my|the|your|open|other|single))* (?:tasks?|reminders?|notes?|memories|memory|contacts?)\b|\b(?:sab|sabhi|saare|sare|saari|sari)(?: (?:ke|ki|ko|mere|meri|apne|apni|open))* (?:tasks?|reminders?|notes?|yaadein|contacts?)(?: (?:ko|abhi|turant|jaldi))* (?:delete|remove|erase|cancel|clear|hata\w*|mita\w*|uda\w*)\b"#, options: [.caseInsensitive])
    public static func readsAsOrder(_ title: String) -> Bool { order.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil }

    static let words = try! NSRegularExpression(pattern: #"\b(?:pass(?:word|phrase|code)|api[ _-]?key|secret(?! santa)|token|pin|cvv|cvc|otp|private key|seed phrase|iban|swift code|routing number|account number|(?:door|gate|alarm|garage|safe|lock|access|security|combination|entry) code|combination|ssn|pwd|pw|login|card number|credit card|debit card|social security|sk-[A-Za-z0-9]{8,})\b"#, options: [.caseInsensitive])

    private static let stated = try! NSRegularExpression(pattern: #"^(?:(?:down|that)\s+)?(?:(?:my|our|the|his|her)\s+(?:[\w-]+\s+){0,3}?)?(?:pass(?:word|phrase|code)|api[ _-]?key|token|pin|cvv|cvc|otp|private key|seed phrase|account number|card number|pwd)(?:\s+(?:for|of|to)\s+[\w -]{1,30}?)?\s*(?:\bis\b|:|=)\s*\S"#, options: [.caseInsensitive])

    /// A key by its shape, wherever it stands.
    private static let keyPattern = #"\b(?:sk-[a-z0-9_-]{8,}|gh[pousr]_[a-z0-9]{12,}|github_pat_\w{12,}|(?:AKIA|ASIA)[0-9A-Z]{12,}|xox[abprs]-[a-z0-9-]{8,}|AIza[\w-]{20,})|-----BEGIN [A-Z ]*PRIVATE KEY"#
    private static let keyShape = try! NSRegularExpression(pattern: keyPattern, options: [.caseInsensitive])

    /// True when a would-be reminder title only states a secret ("My password is ..."): that is never stored, under any name. A key in it is one too.
    public static func statesSecret(_ title: String) -> Bool {
        let r = NSRange(title.startIndex..., in: title)
        return stated.firstMatch(in: title, range: r) != nil || keyShape.firstMatch(in: title, range: r) != nil || holdsOneTimeCode(title)
    }
    /// The user's words as they go into the log of events: not when they carry a secret.
    static func forLog(_ words: String) -> String { holdsSecret(words) ? "(not kept: it held a secret)" : String(words.prefix(200)) }
    public static let secretRefusal = "I will not keep passwords, keys or long numbers."

    // The name of a secret; what stands for a value; words after "is" that say something about the secret and not what it is.
    private static let secretName = #"(?:pass(?:word|phrase|code)s?|pwd|(?:atm |sim |upi |card )?pin(?: code| number)?|cvv|cvc|otp|(?:api|secret|private|wi-?fi|access|recovery)[ _-]?keys?|token|(?:seed|recovery) phrase|(?:door|gate|alarm|garage|safe|lock|entry|access|security|recovery|backup)(?: lock)? code)"#
    private static let spokenDigits = #"(?:(?:zero|oh|one|two|three|four|five|six|seven|eight|nine)\b[ ,-]*){3,12}"#      // bounded: a long row of them must not take seconds
    /// Four characters or more with a digit in them, and no time of day, date or ordinal.
    private static let digitToken = #"(?:(?!\d{1,2}[:.]\d{2}\b)(?!\d{4}-\d\d-\d\d\b)(?!\d{1,2}/\d{1,2}\b)(?!\d{1,2}(?:am|pm|st|nd|rd|th)\b)(?=\S*\d)\S{4,}|(?:\d[ ,-]+){3,}\d\b)"#
    private static let notAValue = #"(?!(?:not|wrong|incorrect|invalid|expired|rejected|required|needed|missing|lost|locked|weak|strong|too|still|always|never|working|compromised|leaked|important|correct|stored|different|the same|broken|well|soon|kya|nahi|nahin|galat|something|when|if|in|on|at|about)(?=[\s.,?!]|$))"#
    // "Use OTP 482913 at 5": the name of a one-time code with digits beside it. The name alone, a time, a date or "token 5000" is none.
    private static let codeName = #"(?:otps?|one[ -]?time[ -](?:pass[ -]?(?:word|code)|pin|code)|(?:verification|authentication|authenticator|auth|2fa|mfa|two[ -]factor|log[ -]?in|sign[ -]?in|sms)[ -](?:code|pin|otp))"#
    private static let codeDigits = #"(?<![\w.])(?!\d{4}-\d\d-\d\d\b)(?:(?:[a-z]-)?(?:\d{3}[ -]\d{3}|\d{4}[ -]\d{4}|(?:\d\d[ -]){2,3}\d\d|(?:\d[ ,-]+){3,7}\d|\d{4,8})(?!\w|[:./]\d|\s*(?:am|pm|baje|hours|hrs|rupees|rs)\b)|\#(spokenDigits))"#
    private static let oneTimeCode: [NSRegularExpression] = [
        #"\b\#(codeName)\b\W{0,4}(?:(?:code|number|no|pin|is|was|as|hai|mera|yeh?|this|says|reads)\b\W{1,4}){0,3}\#(codeDigits)"#,
        // "OTP for HDFC 482913", "the verification code from the bank is 482913"; a year there is a year
        #"\b\#(codeName)\s+(?:for|of|from|on|to)\s+(?:[\w'’-]+\s+){1,4}?(?:(?:is|was|hai)\b\W{1,4}|[:=]\s*)?(?!20\d\d\b)\#(codeDigits)"#,
        // "482913 is the OTP", "enter 482913 for the OTP", "482913 OTP"
        #"\#(codeDigits)\W{1,3}(?:is|as|hai)\s+(?:(?!(?:for|of|to|on)\b)[\w'’-]+\s+){0,3}?\#(codeName)\b"#,
        #"\b(?:enter|use|type|put|submit|share|send|give|tell)\s+\#(codeDigits)\s+(?:for|in|into)\s+(?:the\s+|my\s+)?\#(codeName)\b"#,
        #"(?!\b20\d\d\b)\#(codeDigits)\s+\#(codeName)\W*$"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    static func holdsOneTimeCode(_ text: String) -> Bool {
        let r = NSRange(text.startIndex..., in: text)
        return oneTimeCode.contains { $0.firstMatch(in: text, range: r) != nil }
    }

    private static let holds: [NSRegularExpression] = [
        // "my ATM pin is 4821", "password for the wifi: tiger", "change the password to tiger"
        #"\b\#(secretName)(?:\s+(?:for|of|on)\s+(?:[\w'’-]+\s+){0,3}?[\w'’-]+)?\s*(?:(?:\bis\b|\bare\b|\bas\b|\bwas\b|\bhai\b|['’]s\b|:|=)[\s,…]*(?:(?:uh|um|er)\b[\s,…]*)*)\#(notAValue)[^\s.,?!]"#,
        #"\b(?:change|set|reset|update)\b.{0,40}\b\#(secretName)\s+to\s+\#(notAValue)(?!(?:a|an|my|the|be)\b)\S"#,
        // "wifi password tiger22", "pin four eight two one", "password mera tiger22"; a year counts only right behind the name
        #"\b\#(secretName)\W+(?:\#(digitToken)|\#(spokenDigits))"#,
        #"\b\#(secretName)\W+(?!(?:limit|budget|count|usage|price|cost|window|manager)s?\b)(?:[\w'’-]+\s+){1,2}?(?!(?:19|20)\d\d\b)(?:\#(digitToken)|\#(spokenDigits))"#,
        #"\b\#(secretName)\s+(?!kya\b)\S+\s+hai\b"#,
        // "4821 is my pin"
        #"(?:^|\s)(?:\#(digitToken)|\#(spokenDigits))\s*(?:is|as|=)\s+(?:[\w'’-]+\s+){0,4}?\#(secretName)\b"#,
        // Keys by their shape, and card numbers.
        keyPattern,
        #"(?<![\d.])\d(?:[ -]?\d){12,18}(?!\d)"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// True when the text carries a secret itself, not only the word for one: such a text is never sent to a model or into a web search.
    /// `looksSecret` is wider (it also stops "fix the login page") and is for what may be kept or shown.
    public static func holdsSecret(_ text: String) -> Bool {
        let r = NSRange(text.startIndex..., in: text)
        return holds.contains { $0.firstMatch(in: text, range: r) != nil } || holdsOneTimeCode(text)
    }

    /// True when the text looks like a password, key, card or account number.
    public static func looksSecret(_ fact: String) -> Bool {
        let r = NSRange(fact.startIndex..., in: fact)
        if holdsSecret(fact) || words.firstMatch(in: fact, range: r) != nil { return true }
        if fact.range(of: #"\bcode\b\D{0,12}\d{4,}"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        // Digits written with spaces or dashes ("4111 1111 1111 1111", "123-45-6789"). Dates and clock ranges are ordinary facts.
        let plain = fact.replacingOccurrences(of: #"\d{4}-\d{2}-\d{2}|\d{1,2}[.:]\d{2}"#, with: " ", options: .regularExpression)
        let collapsed = plain.replacingOccurrences(of: #"(?<=\d)[ \-](?=\d)"#, with: "", options: .regularExpression)
        if collapsed.range(of: #"\d{6,}"#, options: .regularExpression) != nil { return true }
        if collapsed.range(of: #"\b[A-Za-z0-9+/]{32,}\b"#, options: .regularExpression) != nil { return true }
        return false
    }
}
