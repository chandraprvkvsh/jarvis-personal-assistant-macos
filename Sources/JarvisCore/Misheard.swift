import Foundation

/// English that the recogniser writes down wrongly again and again, found by feeding it generated speech: "explain that" comes out as
/// "explained that", "add a task" as "I had a task". Rules only, and only for words in the place where an order begins.
///
/// What the user tells about the past must never become an order that deletes something: those words are asked about, not corrected.
/// The caller checks the safety cards on the words as they were heard, before this.
public enum Misheard {
    public enum Reading: Equatable, Sendable {
        case asSaid
        /// The sentence that was meant, for the routers.
        case meant(String)
        /// It may be an order or a remark: what to say. Nothing is done.
        case ask(String)
    }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).map { m in (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" } }
    }
    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool { groups(r, s) != nil }

    /// Said before an order.
    private static let lead = rx(#"^(?:(?:hey|ok|okay|jarvis|please|so|and|then|now|also|no|wait|sorry|actually)\b[ ,.]*)+"#)
    /// It tells of something that happened.
    private static let told = rx(#"\b(?:yesterday|last (?:night|week|month|year|time|\w+day)|ago|already|earlier|this morning|all (?:day|night|morning|week)|but|because|did|was|were|took|finished|forgot|i|he|we|they)\b"#)

    /// Words inside an order that sound like others and make no sense as they stand.
    private static let sounds: [(NSRegularExpression, String)] = [
        (rx(#"\b(price|rate|cost) of (gold|silver|platinum|saffron) program\b"#), "$1 of $2 per gram"),
        (rx(#"\b((?:take|get|bring) (?:the |my )?(?:clothes|laundry|washing)) of the line\b"#), "$1 off the line"),
        (rx(#"\bmy beefy (medicines?|medication|tablets?|pills?)\b"#), "my BP $1"),
    ]
    /// The order that was meant by a beginning in the past tense. The second pattern says what else the sentence may hold.
    private static let openings: [(NSRegularExpression, String, telling: Bool)] = [
        (rx(#"^explained (that|this|it)(?= ?[.!?]?$| (?:like (?:i'?m|i am|to)|to me|for me|again|more|better|simply|briefly|in (?:more|simple|simpler|plain|other|fewer|short|detail))\b)"#), "explain $1", false),
        (rx(#"^snoozed (it|that|this|(?:the|my) .+?) (for|by|until|till) "#), "snooze $1 $2 ", true),
        (rx(#"^moved (it|that|this|(?:the|my) .+?) to (?=\d|(?:noon|tomorrow|today|tonight|next|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b)"#), "move $1 to ", true),
        (rx(#"^mark(?:ed)? (it|that|this|(?:the|my) .+?) (?:as|is) (done|completed?|finished)(?=[.!]?$)"#), "mark $1 as $2", false),
        (rx(#"^researched (?=(?:the|how|what|which|why|whether)\b)"#), "research ", true),
        (rx(#"^i had (a (?:new )?(?:task|to-?do) (?:in|on|to) (?:my |the )?momentum(?: app)?) to "#), "add $1 to ", true),
        // What a note says may well be past.
        (rx(#"^had (a (?:new )?note that) "#), "add $1 ", false),
        (rx(#"^had (a (?:new )?(?:task|reminder)(?: (?:in|on|to) (?:my |the )?momentum)? to) "#), "add $1 ", true),
        (rx(#"^(?:breathe|breath|breed) me (?=(?:on|about)\b)"#), "brief me ", false),
        (rx(#"^how are my habits in my work(?= ?[.?]?$)"#), "how are my habits and my work", false),
    ]
    private static let gone = rx(#"^(cancell?ed|deleted|removed|erased|undid) (?:that|it|this|that one|this one)[ .!]*$"#)
    private static let base = ["cancelled": "cancel", "canceled": "cancel", "deleted": "delete", "removed": "remove", "erased": "erase", "undid": "undo"]
    private static let hadTask = rx(#"^(i had) a (?:new )?(task|reminder|to-?do) to \w"#)

    private static let hours = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
    /// "Actually make it eleven": the recogniser mostly writes 11, and the rules for a new time read figures.
    private static let makeIt = rx(#"^((?:(?:ok|okay|jarvis|please|no|wait|sorry|actually)\b[ ,.]*)*make (?:it|that) (?:at |for )?)("# + hours.joined(separator: "|")
        + #")(?: (fifteen|thirty|forty[- ]five))?(?= ?(?:$|[.,!?]|(?:[ap]m|[ap]\.m|o'?clock|today|tomorrow|tonight|at night|in the (?:morning|afternoon|evening)|on (?:mon|tues|wednes|thurs|fri|satur|sun)day)\b))"#)

    /// `spoken`: only what came through the microphone was misheard. Typed words are what they say, but for an hour in words.
    public static func read(_ raw: String, spoken: Bool) -> Reading {
        guard raw.count <= 400 else { return .asSaid }
        if let g = groups(makeIt, raw), let h = hours.firstIndex(of: g[2].lowercased()) {
            let minutes = ["": "", "fifteen": ":15", "thirty": ":30"][g[3].lowercased()] ?? ":45"
            return .meant(g[1] + "\(h + 1)" + minutes + raw.dropFirst(g[0].count))
        }
        guard spoken else { return .asSaid }
        let before = groups(lead, raw)?[0] ?? ""
        var s = String(raw.dropFirst(before.count))
        if let g = groups(gone, s), let order = base[g[1].lowercased()] {
            return .ask("I heard \"\(g[1].lowercased()) that\". If you want that done, please say \"\(order) that\". I changed nothing.")
        }
        for (r, with) in sounds { s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with) }
        for (r, with, telling) in openings {
            guard let g = groups(r, s) else { continue }
            // The subject of "I had a task" is part of the mishearing; a second one tells a story.
            if telling, has(told, String(s.dropFirst(g[0].count))) || has(told, g.dropFirst().joined(separator: " ")) { break }
            s = r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: with); break
        }
        if before + s != raw { return .meant(before + s) }
        // The words are not repeated: they may be private.
        if let g = groups(hadTask, s), !has(told, String(s.dropFirst(g[1].count))) { return .ask("Did you mean \"add a \(g[2].lowercased())\"? Then please say it once more, beginning with \"add\". I changed nothing.") }
        return .asSaid
    }
}
