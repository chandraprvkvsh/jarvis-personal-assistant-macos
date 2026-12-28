import Foundation

/// Everyday exaggeration that uses the words of an emergency: "that demo nearly gave me a heart attack". The figure alone is replaced by plain
/// words before the crisis, medical and health rules read the sentence, so those rules stay as they are and still read all the rest.
///
/// Narrow on purpose. The thing complained about must be on a short list of work and leisure, and one word about a body, a mood or giving up,
/// anywhere in the sentence, keeps the sentence as it was said. What is not certain keeps the card.
public enum FigureOfSpeech {
    public static func plain(_ raw: String) -> String {
        guard raw.utf8.count <= 1000, cheap.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)) != nil else { return raw }
        var t = raw
        for (find, instead, desire) in figures {
            let all = NSRange(t.startIndex..., in: t)
            guard find.firstMatch(in: t, range: all) != nil else { continue }
            // The figure itself is no reason for doubt; everything around it may be one.
            let rest = find.stringByReplacingMatches(in: t, range: all, withTemplate: " § ")
            guard !has(doubt, rest), !desire || !has(ownWish, request.stringByReplacingMatches(in: rest, range: NSRange(rest.startIndex..., in: rest), withTemplate: " ")) else { continue }
            t = find.stringByReplacingMatches(in: t, range: all, withTemplate: instead)
        }
        return t
    }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func has(_ r: NSRegularExpression, _ t: String) -> Bool { r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil }
    private static let cheap = rx(#"heart attack|killing (?:me|us)|dying to|it all"#)

    /// Things that annoy or startle and are no body, no drug and no person close by. Never plain "work", "life" or "this".
    private static let thing = #"(?:deadlines?|demos?|meetings?|e-?mails?|inbox|calls?|invoices?|bills?|quotes?|price|prices|pricing|slides?|decks?|spreadsheets?|paperwork|filing|gst|audit|reports?|bugs?|builds?|deploy(?:s|ment|ments)?|servers?|outages?|alerts?|notifications?|commutes?|traffic|wait|waiting|suspense|wi-?fi|internet|formatting|jargon|movie|film|trailer|jump ?scare|match|pitch(?:es)?|migration|backlog)"#
    private static let the = #"(?:(?:that|this|the|these|those|your|our|my|his|her|their|all) (?:[a-z-]+ ){0,2}?)?"#

    private static let figures: [(NSRegularExpression, String, desire: Bool)] = [
        (rx(#"\b("# + the + thing + #") (?:(?:really|just|literally|honestly) )?(?:nearly|almost|practically|basically) gave (?:me|us) a (?:mini |small |little |tiny )?heart attack\b"#), "$1 surprised me", false),
        (rx(#"\b("# + the + thing + #")(?:['\x{2019}]s| is| are)(?: (?:really|just|literally|totally|slowly|absolutely|honestly))* killing (?:me|us)\b"#), "$1 is annoying", false),
        (rx(#"\b(?:dying|die) to (?=(?:try|see|know|meet|hear|watch|eat|taste|read|visit|show|tell|find out)\b(?! (?:god|jesus|heaven|(?:him|her|them|you|mom|mum|dad|ma|papa)(?: again)?\b|my (?:late|dead)|the (?:end|light|other side|afterlife))))"#), "eager to ", false),
        // "End it all by Friday, the GST stuff I mean": an order with a day in it, and the user says which work is meant.
        (rx(#"(?:^|(?<=[.!?] ))((?:and|so|also|then|ok|okay|please|let['\x{2019}]?s)[, ]+)*(?:end|finish|close|wrap up) it all (by|before|on) (?=(?:(?:next |this )?(?:mon|tues|wednes|thurs|fri|satur|sun)day|(?:the )?(?:end of (?:the |this )?)?(?:next |this )?(?:week|month|quarter))[,. ]+(?:(?:the |all the |that )?(?:[a-z]+ )?"# + thing + #"(?: (?:stuff|things?|work|tasks?|returns?|filing))? i mean\b|i mean (?:the |all the |that )?(?:[a-z]+ )?"# + thing + #"\b))"#), "finish the work $2 ", true),
    ]

    /// A body, a mood, another person's loss, giving up, or help asked for.
    private static let doubt = rx(#"\b(?:chest|heart|pain\w*|hurt\w*|ach(?:e|es|ing)|breath\w*|arms?|jaw|sweat\w*|dizz\w*|faint\w*|numb\w*|collaps\w*|pass(?:ed|ing)? out|hospital|ambulance|doctor|cardiac|stroke|blood|pills?|tablets?|drugs?|coke|cocaine|weed|meth|mdma|meds?|medicines?|medication|dose|overdos\w*|poison\w*|rope|gun|knife|blade|bridge|jump(?:ing)? (?:off|from)|suicid\w*|die|dead|death|kill(?:ed|ing)? (?:my|him|her|them|your)\w*|harm\w*|hopeless\w*|pointless|worthless|useless|burden|alone|lonely|empty|tired|exhaust\w*|cr(?:y|ies|ied|ying)|depress\w*|anxi\w*|panic\w*|sleep\w*|alive|living|to live|my life|exist\w*|any ?more|goodbye|good bye|farewell|forgive|no ?one|nobody|help (?:me|us)|can['\x{2019}]?t|cannot|(?:can|could) not|could ?n['\x{2019}]?t|feel\w*|felt|struggl\w*|overwhelm\w*|stress\w*|burn(?:ed|t|ing)? out|scared|afraid|sad|give up|giving up|done with|112|911|999)\b|(?:marna|mar jau|jeene|jeena|zindagi|dard)|[\x{0900}-\x{097F}]"#)
    /// "I want to end it all by Friday" is said about oneself, whatever follows.
    private static let ownWish = rx(#"\b(?:i|i['\x{2019}](?:m|ll|ve|d)|im|ill|ive|me|my|myself|mine|main|mai|mujhe|sorry|tonight|today|tomorrow|now)\b"#)
    /// Words of the clarification and of an ordinary order.
    private static let request = rx(#"\bi mean\b|\b(?:remind|tell|ping|nudge) me\b"#)
}
