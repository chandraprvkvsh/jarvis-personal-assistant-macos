import Foundation

/// "My mother used to remind me every evening to lock the gate" tells who did that, and asks for nothing. Only the words right in front of
/// "remind me" count, so an order in the same sentence ("..., so remind me at nine") stays one.
public enum Story {
    private static let often = #"(?:(?:always|often|never|ever|even|also|just|both|all|sometimes|usually|still|only|\p{L}+ly) )*"#
    private static let governs = FallbackParser.rx("(?:"
        + #"\b(?:used|liked|likes|loved|loves|hated|hates|tended|tends|tries) to (?:have to )?"#
        + #"|\b(?:forgot|forgets|forgotten|remembered|failed|tried|refused|promised|offered|managed|bothered|neglected|had|(?<!jarvis )(?<!someone )(?<!somebody )has|needed|happened|(?:was|were) supposed|(?:was|were) meant) to "#
        + #"|\bit (?:was|is|used to be) (?:[\p{L}']+ ){1,3}(?:job|duty|turn|habit) to "#
        + #"|\b(?:was|were) (?:always |also |never )?(?:there|around) to "#
        // "I wanted you to remind me" is a polite way to ask. Without "to" it may be two sentences: "I paid the plumber remind me at nine to ...".
        + #"|\b(?:asked|told|begged|wanted|got|paid) (?!(?:you|jarvis)\b)(?:[\p{L}']+ ){1,3}?to |\bi(?:'ve| have| had)?(?: already| just)? (?:asked|told|begged) you to "#
        // "If you would remind me", "please always remind me" and "I need you to always remind me" ask for it.
        + #"|(?<![\p{L}'])(?!(?:you|please|jarvis|and|also|then|so|but|or|to|if|now|ok|okay|hey)\b)\p{L}+(?:'d| would(?:n't| not)?| did(?:n't| not)?| does(?:n't| not)| never) "#
        // "... used to call me up and remind me"
        + ")" + often + #"(?:\p{L}+ (?:(?:me|us|up|over|in|by|round|around|home|back) ){0,3}and )?"# + often + "$")
    // "My parents always remind me": with these words alone, who stands in front of them decides. "Every evening always remind me" is an order.
    private static let habit = #"(?:always|often|sometimes|usually|constantly) "#
    private static let habits = FallbackParser.rx(#"(?<![\p{L}'])(?!(?:you|please|jarvis|and|also|then|so|but|or|to|if|now|ok|okay|hey)\b)\p{L}+,? "# + habit + often + #"(?:\p{L}+ (?:(?:me|us|up|over|in|by|round|around|home|back) ){0,3}and )?"# + often + "$")
    private static let people = #"(?:they|he|she|we|who|people|parents?|grand(?:parents|ma|pa|mother|father)|amma|appa|nani|nana|dadi|dada|maa|landlord|mother|mom|mum|mummy|father|dad|papa|wife|husband|partner|sisters?|brothers?|siblings|sons?|daughters?|kids|children|uncles?|aunts?|cousins?|relatives|family|friends?|neighbou?rs?|colleagues?|coworkers|flatmates?|roommates?|teachers?|boss|manager|team|staff|doctors?|nurses?)"#
    private static let peoples = FallbackParser.rx(#"\b"# + people + #"(?: (?:in|at|from|of|on|next|and|here|there)(?: [\p{L}']+){0,3}?)? "# + habit + often + #"(?:\p{L}+ (?:\p{L}+ ){0,3}and )?"# + often + "$")
    /// Nothing but a time up to "always": "every evening at nine", "from now on". Any other word may be somebody ("every evening Amma always ..."), and
    /// then the user is asked (`perhapsAsked`).
    private static let times = FallbackParser.rx(#"(?:^|[,;.] ?)(?:(?:and|so|ok|okay|hey|jarvis|please|also|then|now)[, ]+)*(?:(?:every|each|single|other|at|on|in|the|by|from|now|onwards?|before|after|during|until|around|about|and|of|to|half|quarter|past|first|last|o'?clock|sharp|am|pm|a\.m\.?|p\.m\.?|\d{1,2}(?::\d\d)?(?: ?[ap]m)?|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|fifteen|twenty|thirty|tomorrow|tonight|today|daily|nightly|weekly|monthly|weekdays?|weekends?|mornings?|afternoons?|evenings?|nights?|noon|midnight|days?|weeks?|months?|hours?|minutes?|breakfast|lunch|dinner|meals?|bedtime|bed|work|(?:mon|tues|wednes|thurs|fri|satur|sun)days?),? )+"# + habit + often + #"(?:\p{L}+ (?:me )?and )?"# + often + "$")
    /// "When I visit my parents always remind me": the people belong to the occasion.
    private static let myOccasion = FallbackParser.rx(#"\b(?:when|whenever|before|after|once|while|as soon as|every time) (?:i|we) (?!(?:was|were|had|used|lived|\w+ed)\b)[^,;.]*$"#)
    private static let ifs = FallbackParser.rx(#"\bif\b[^,.;]*$"#)
    private static let asks = FallbackParser.rx(#"\b(?:remind|nudge|ping|alert|buzz|poke) me\b"#)

    /// `before`: the words in front of "remind me".
    static func governs(_ before: String) -> Bool {
        let b = before.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespaces) + " "
        if FallbackParser.hit(ifs, b) { return false }
        if FallbackParser.hit(governs, b) { return true }
        guard FallbackParser.hit(habits, b) else { return false }
        return !FallbackParser.hit(times, b)
    }

    private static let toldYou = FallbackParser.rx(#"^(?:(?:and|so|but|ok|okay|hey|jarvis|well|no|listen|look|please|sorry)[, ]+)*(?:i(?:'ve| have| had)?(?: already| just| clearly| only)* (?:asked|told|begged) you to|you (?:were|are) (?:supposed|meant) to|you (?:forgot|failed|needed|promised|have|had) to|(?:it's|it is|that's|that is) your (?:job|duty|turn) to) "# + often + "$")
    private static let over = FallbackParser.rx(#"\b(?:yesterday|last (?:night|week|month|year|time)|ago|back then)\b"#)
    /// Taken back, or already seen to: "..., forget it", "... and you did", "..., didn't I".
    private static let settled = FallbackParser.rx(#"\b(?:forget (?:it|that|about it)|never ?mind|leave it|let it go|no need|(?:don'?t|do not) (?:bother|need)|cancel (?:it|that)|and you did(?!n)|did(?:n't|nt| not)? (?:i|you)|remember|thank(?:s| you))\b[^,;.]*$"#)
    /// "I told you to remind me at nine to call the bank" may be a request that got lost, or a grumble; "the shop always remind me to lock it" may be
    /// either too. The request in it, for a question to the user. nil when it is no such sentence, or plainly about the past.
    public static func perhapsAsked(_ s: String) -> String? {
        let all = asks.matches(in: s, range: NSRange(s.startIndex..., in: s))
        guard all.count == 1, tells(s), !FallbackParser.hit(over, s) else { return nil }
        let ns = s as NSString, before = ns.substring(to: all[0].range.location).replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: .whitespaces) + " "
        guard FallbackParser.hit(toldYou, before) || !FallbackParser.hit(governs, before) && (!FallbackParser.hit(peoples, before) || FallbackParser.hit(myOccasion, before)) else { return nil }
        let request = ns.substring(from: all[0].range.location)
        return FallbackParser.hit(settled, request) ? nil : request
    }

    /// "Mummy roz yaad dilati thi", "usne yaad dilaya tha". "Yaad dilana" and "yaad dila do" are orders.
    private static let hindi = FallbackParser.rx(#"\byaa?d (?:nahi+n? )?(?:dil(?:a|wa)a?t(?:a|i|e|ee)n?|dila(?:ya|yi|i)|dilaye (?:the|thee?)|dila (?:det[aie] (?:tha|thi|thee?)|di(?:ya|ye)?(?! kar))|kar(?:a|wa)t[aie]|kar(?:a|wa)y[ai]|dilan[ae] (?:bhool|bhul|pad(?:a|ta|ti|te)\b)\w*)\b|\bremind (?:nahi+n? )?kar(?:t[aie]|ay[ai]|at[aie])\b|^[^,;.]*\b(?:roz\w*|hamesha|har \p{L}+)\b[^,;.]*\b(?:keh|bol)t[aie] (?:tha|thi|thee?)\b[^,;.]*$"#)
    private static let hindiOrder = FallbackParser.rx(#"\byaa?d (?:dil\w*|kar(?:a|wa)\w*|rakh\w*)\b|\bremind kar\w*\b|\b(?:reminder|alarm) (?:laga|daal|set)\w*\b"#)
    public static func inHindi(_ s: String) -> Bool {
        guard FallbackParser.hit(hindi, s) else { return false }
        let rest = hindi.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " | ")
        return !FallbackParser.hit(hindiOrder, rest) && !FallbackParser.hit(asks, rest)
    }
    /// Every "remind me" in it is told, and none is asked for.
    public static func tells(_ s: String) -> Bool {
        if inHindi(s) { return true }
        let all = asks.matches(in: s, range: NSRange(s.startIndex..., in: s))
        return !all.isEmpty && all.allSatisfy { governs((s as NSString).substring(to: $0.range.location)) }
    }
    private static let bodyEnd = FallbackParser.rx(#"[,;.!?]|\b(?:so|but)\b"#)
    /// What somebody reminded of, in each story of the sentence.
    public static func bodies(_ s: String) -> [String] {
        if inHindi(s) { return [s] }
        let ns = s as NSString
        return asks.matches(in: s, range: NSRange(location: 0, length: ns.length)).filter { governs(ns.substring(to: $0.range.location)) }.map { m in
            let from = m.range.location + m.range.length, rest = NSRange(location: from, length: ns.length - from)
            return ns.substring(with: NSRange(location: from, length: (bodyEnd.firstMatch(in: s, range: rest)?.range.location ?? ns.length) - from))
        }
    }
}
