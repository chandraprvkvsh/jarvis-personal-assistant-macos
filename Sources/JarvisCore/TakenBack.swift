import Foundation

/// "1:20, no sorry, 1:40": of a time that is corrected in the same breath only the last version counts. Read once, by code, before any time is
/// worked out, so the rules and the check of what the model wrote see the same sentence.
///
/// Both sides of the "no" have to be a time. "Tell Ajay no, we can't do six" has none in front of it and stays as it is. What the second time leaves
/// out comes from the first: "tomorrow at nine, no, ten" is tomorrow.
public enum TakenBack {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    private static func all(_ r: NSRegularExpression, _ s: String) -> String { r.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { (s as NSString).substring(with: $0.range) }.joined(separator: " ") }
    private static func without(_ r: NSRegularExpression, _ s: String) -> String { r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " ") }

    // MARK: words of a time

    private static let units = #"(?:sec(?:ond)?s?|min(?:ute)?s?|hours?|hrs?|days?|weeks?|months?|ghant[ae]|ghanton|din|hafte?|hafta)"#
    private static let ones = "one|two|three|four|five|six|seven|eight|nine"
    private static let number = "(?:\\d{1,2}(?:[:.][0-5]\\d)?|(?:twenty|thirty|forty|fifty)(?:[ -](?:" + ones + "))?|" + ones + "|ten|eleven|twelve|fifteen|ek|do(?= baje| ghant)|teen|chaa?r|paa?nch|chh?eh?|chhah|saat|aath|nau|das|dus|gyaa?rah?|baa?rah?|pandrah|bees|pachees|tees|chalis|paintalis)"
    private static let ordinal = "(?:\\d{1,2}(?:st|nd|rd|th)|\\d{1,2} (?:tareekh|tarikh)|(?:twenty |thirty )?(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth)|tenth|eleventh|twelfth|(?:thir|four|fif|six|seven|eigh|nine)teenth|twentieth|thirtieth)"
    private static let months = "(?:jan(?:uary)?|feb(?:ruary)?|march|april|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
    private static let day = "(?:(?:the )?day after tomorrow|tomorrow|today|tonight|(?:this |next |coming )?(?:mon|tues|wednes|thurs|fri|satur|sun)day|(?:this |next |the )?weekend|next week|next month|aaj|kal|parson?|(?:som|mangal|budh|guru|shukra?|shani|ravi|it)[vw]a+r"
        + "|(?:the )?" + ordinal + "(?: (?:of )?" + months + ")?|" + months + " \\d{1,2}(?:st|nd|rd|th)?|\\d{1,2} " + months + ")"
    private static let part = #"(?:[ap]\.? ?m\b\.?|(?:in the |this )?(?:morning|afternoon|evening)|(?:at )?night|subah|dopahar|shaam|raat)"#
    private static let clock = "(?:(?:half |quarter |(?:five|ten|twenty|\\d{1,2})(?: minutes?)? )(?:past|to) " + number + "|(?:saa?dhe|saa?de|sav?wa|sava|paune) " + number + "|dedh|dhai|noon|midday|midnight|" + number + #")(?: ?o'?clock)?(?: baje)?"#
    private static let glue = "(?:at|by|on|in|for|to|from|till|until|around|about|the|of|ko|ke|half an|an|a|and a half|half)"

    private static let token = "(?:" + day + #"|\d{1,2}(?::[0-5]\d)? ?[ap]\.?m\b\.?|"# + clock + "|" + part + "|" + units + "|" + glue + ")"
    private static let before = rx(#"(?<![\w:])"# + token + #"(?:,? "# + token + #")*$"#), after = rx("^" + token + #"(?:,? "# + token + #")*(?![\w:])"#)
    private static let lead = rx(#"^(?:(?:at|by|on|in|for|to|from|till|until|around|about|ko) )+"#), tail = rx(#"(?:,? (?:at|by|on|in|for|to|from|till|until|around|about|the|of|a|an|ko|ke))+$"#)
    private static let dayRx = rx("(?<![\\w:])" + day + "(?!\\w)"), partRx = rx("(?<![a-z])" + part + "(?!\\w)"), clockRx = rx("(?<![\\w:])" + clock + "(?!\\w)"), unitRx = rx("\\b" + units + "\\b")

    // MARK: the word that takes back

    private static let hum = #"(?:uh+|u+m+|hmm+|oh|or|and|well|oops|arr?ey?e*|yaa+r|bhai|boss)"#
    private static let word = #"(?:no|nope|nah|nahi+n?|sorry|wait|actually|i mean|i meant|make (?:that|it)|scratch that|correction|my (?:bad|mistake)|rather|matlab|hold on|hang on)"#
    private static let marker = rx("[ ,.;\u{2026}\u{2013}\u{2014}-]+(?:" + hum + "[ ,.]+)*" + word + "(?:[ ,.;\u{2026}\u{2013}\u{2014}-]+(?:" + word + "|" + hum + "|it's|it is|say|let's say|let's make it|not that))*[ ,.;:\u{2026}\u{2013}\u{2014}-]+")
    /// A bare number is an hour only where nothing is counted by it: "at five, actually three people come".
    private static let stands = rx(#"^ *(?:$|[,.;!?]|(?:to|on|in|at|for|today|tomorrow|tonight|please|jarvis|remind|and|ko|i|we|yaad|mujhe|that|about)\b)"#)
    private static let bare = rx("^" + number + "$")

    /// The sentence with only the last version of every time in it.
    public static func times(in raw: String) -> String {
        var s = plain(raw)
        for _ in 0..<3 { guard let next = once(s) else { break }; s = next }
        return s
    }
    /// "Not tomorrow, the day after", "Friday, not Thursday", "kal ke bajaye Friday": the day that is not meant goes. And one spelling for the quarters
    /// and halves of Hindi before "baje", so that none is passed over and the full hour saved.
    private static func plain(_ s: String) -> String {
        let word = "(?:" + dayName + ")"
        return [(#"\b(?:pau+nn?(?:a|e|ey|ay|i)?|pon(?:a|e|ey)|pow?ne)(?= [\w:]+ baj)"#, "paune"), (#"\bsaa?[dr]d?h?[ae]y?(?= [\w:]+ baj)"#, "saadhe"), (#"\bs[au]?[vw]+aa?(?= [\w:]+ baj)"#, "sava"), (#"\bbaj(?:ey|ay|eh)\b"#, "baje"),
         (#"(?<!why )(?<!if )\bnot (?:on )?tomorrow[, ]+(?:but |rather |but rather )?(?:on )?the day after(?= *(?:[,.;]|$)| (?:at|in the|by|around|morning|evening|afternoon|subah|shaam) )"#, "the day after tomorrow"),
         ("(?<!why )(?<!if )\\bnot (?:on )?" + word + "[, ]+(?:but |rather |but rather )?(?:on )?(?=" + word + ")", ""),
         ("(?<=" + "day|today|tomorrow|tonight),? (?:and )?not (?:on |for )?" + word + "(?=[ ,.]|$)", ""),
         ("\\b" + word + " (?:ke|ki) (?:bajaye?|bajai|bajae|jagah)(?: par| pe)?[, ]+(?=(?:ko )?" + word + ")", ""),
         // "Chaar baje se hata ke chhe baje": from four to six.
         (#"\b(?:(?:aaj|kal|subah|shaam|dopahar|raat)(?: ko)? )*(?:(?:saadhe|sava|paune) )?[\w:]+ (?:baje )?se (?:hata|badal|utha|shift kar|move kar) ?(?:ke|kar)[, ]+(?=[^,.;]*\bbaj)"#, ""),
         (",? (?:instead of|rather than) (?:on )?" + word + "(?=[ ,.]|$)", "")]
            .reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: [.regularExpression, .caseInsensitive]) }
    }
    private static let dayName = "today|tonight|tomorrow|(?:the )?day after tomorrow|(?:this |next |coming )?(?:mon|tues|wednes|thurs|fri|satur|sun)day|aaj|kal|parson?|(?:som|mangal|budh|guru|shukra?|shani|ravi|it)[vw]a+r"

    private static func once(_ s: String) -> String? {
        let ns = s as NSString
        for m in marker.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let head = ns.substring(to: m.range.location), rest = ns.substring(from: m.range.location + m.range.length)
            guard let y = after.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), case let new = without(tail, (rest as NSString).substring(with: y.range)).trimmingCharacters(in: .whitespaces), !new.isEmpty else { continue }
            let core = without(lead, new).trimmingCharacters(in: .whitespaces)
            // What the time words were cut off again belongs to the sentence behind them.
            let behind = (rest as NSString).substring(from: (new as NSString).length), n = core as NSString
            if bare.firstMatch(in: core, range: NSRange(location: 0, length: n.length)) != nil, !has(stands, behind) { continue }
            if let x = before.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)), case let old = (head as NSString).substring(with: x.range), let merged = merge(old, core) {
                let front = (head as NSString).substring(to: x.range.location)
                return front + merged + behind
            }
            // "Tomorrow at five remind me to post the ad, no, at four": the correction ends the sentence, and only one time is there to correct.
            guard behind.trimmingCharacters(in: CharacterSet(charactersIn: " .!,")).isEmpty, ns.substring(with: m.range).contains(where: { ",.;\u{2026}\u{2013}\u{2014}-".contains($0) }), let x = only(head), let merged = merge((head as NSString).substring(with: x), core) else { continue }
            return (head as NSString).replacingCharacters(in: x, with: merged)
        }
        return nil
    }
    private static let runs = rx(#"(?<![\w:])"# + token + #"(?:,? "# + token + #")*(?![\w:])"#)
    /// The one place in the sentence that says when. An hour counts only with its "at", "am" or a day.
    private static func only(_ s: String) -> NSRange? {
        let found = runs.matches(in: s, range: NSRange(s.startIndex..., in: s)).filter { m in
            let t = (s as NSString).substring(with: m.range)
            return has(dayRx, t) || has(clockRx, t) && (has(partRx, t) || has(unitRx, t) || t.contains(":") || has(rx("^(?:at|by) "), t) || has(rx("baje|noon|midnight"), t))
        }
        guard found.count == 1 else { return nil }
        // Without the small words at its end, which belong to what follows.
        let t = (s as NSString).substring(with: found[0].range), cut = tail.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        return NSRange(location: found[0].range.location, length: (cut as NSString).length)
    }

    /// The new time, with what it does not say taken from the old one. nil: these are not two versions of one time.
    private static func merge(_ old: String, _ new: String) -> String? {
        let start = lead.firstMatch(in: old, range: NSRange(old.startIndex..., in: old)).map { (old as NSString).substring(with: $0.range) } ?? "", o = (old as NSString).substring(from: (start as NSString).length)
        func parts(_ s: String) -> (day: String, part: String, clock: String) { let d = all(dayRx, s), l = without(dayRx, s), p = all(partRx, l), c = all(clockRx, without(partRx, l)); return (d, p, c) }
        let a = parts(o), b = parts(new)
        // Lengths: "in twenty minutes, no, forty".
        if has(unitRx, o) || has(unitRx, new) {
            guard !b.clock.isEmpty || has(unitRx, new), !a.clock.isEmpty || has(unitRx, o) else { return nil }
            return start + (has(unitRx, new) || !b.part.isEmpty ? new : new + " " + all(unitRx, o))
        }
        let night = b.day.lowercased() == "tonight"
        if !b.clock.isEmpty {
            guard !a.clock.isEmpty || !a.day.isEmpty else { return nil }
            // A day corrected to an hour is no correction: "on Friday, no, at five".
            var half = b.part.isEmpty && !night ? a.part : ""
            if half.lowercased().hasPrefix("a"), let h = Int(b.clock.prefix { $0.isNumber }) ?? TimeWords.number(b.clock).map({ Int($0) }), h == 12 || h < 5 { half = "" }
            let day = b.day.isEmpty ? a.day : "", short = half.count <= 5 && has(rx(#"^[ap]\.? ?m"#), half)
            if day.isEmpty && half.isEmpty { return start + new }
            return start + [day, short ? "" : half, (day.isEmpty && (short || half.isEmpty) || has(rx("baje|^(?:noon|midday|midnight)"), new) ? "" : "at ") + new, short ? half : ""].filter { !$0.isEmpty }.joined(separator: " ")
        }
        // Only another day: the hour stays.
        guard !b.day.isEmpty, !a.day.isEmpty else { return nil }
        let half = b.part.isEmpty && !night ? a.part : "", short = has(rx(#"^[ap]\.? ?m"#), half)
        return start + [new, short ? "" : half, a.clock.isEmpty ? "" : (has(rx("baje"), a.clock) ? "" : "at ") + a.clock, short ? half : ""].filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: a word taken back in a name

    private static let refused = rx(#"[,;.] *(?:(?:no|sorry|wait|nahi+n?|and|but|actually|i mean)[, ]+)*(?:not|nahi+n?) (?:the |my |that |this )?((?:[\w'-]+ ?){1,4}?)(?= *(?:[,;.]|$))"#)
    /// "Remove the rent, no, sorry, not rent, remove the GST return": the names that are not meant ("rent").
    public static func notMeant(in sentence: String) -> [String] {
        refused.matches(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)).map { (sentence as NSString).substring(with: $0.range(at: 1)) }
    }

    private static let swap = rx(#"^(.*?)(\S+?)[ ,.;]+(?:(?:uh+|um+|oh|or|hmm+)[ ,]+)*(?:no|nahi+n?|sorry|wait|actually|i mean|i meant|make that|scratch that|correction|rather|matlab)(?:[ ,]+(?:no|nahi+n?|sorry|wait|actually|i mean|i meant|not that))*[ ,]+(.+)$"#)
    private static let loose = rx(#"[,;.] *(?:no|nahi+n?|wait) [^ ,]+$"#)
    private static let pause = rx(#"[,;.] *(?:(?:uh+|um+|oh|or|hmm+)[ ,]+)*(?:no|nahi+n?|sorry|wait|actually|i mean|i meant|make that|scratch that|correction|rather|matlab)\b"#)
    /// "Buy cables, I mean adapters" is "Buy adapters". Only where the replaced word is sure: one word for one word, or a beginning said again
    /// ("email the vendor, no, email the landlord"). Everything else stays, and is read out as it is.
    public static func name(_ title: String) -> String {
        guard has(pause, title), let m = swap.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) else { return title }
        let ns = title as NSString, front = ns.substring(with: m.range(at: 1)), old = ns.substring(with: m.range(at: 2)), new = ns.substring(with: m.range(at: 3))
        let words = (front + old).split(separator: " ").map(String.init), next = new.split(separator: " ").map(String.init)
        func same(_ a: String, _ b: String) -> Bool { a.lowercased().trimmingCharacters(in: .punctuationCharacters) == b.lowercased().trimmingCharacters(in: .punctuationCharacters) }
        if let at = words.lastIndex(where: { same($0, next[0]) }), words.count - at <= 6 { return (words[..<at] + next).joined(separator: " ") }
        // "Ritu ko, no, Rekha ko": the end is said again.
        if next.count > 1, words.count > 1, same(words[words.count - 1], next[1]) { return (words.dropLast(2) + next).joined(separator: " ") }
        // "Ask Ravi, no rush" takes nothing back.
        guard next.count == 1 || next[0].hasSuffix(","), !has(loose, title) else { return title }
        return (words.dropLast() + [next[0].trimmingCharacters(in: .punctuationCharacters)] + next.dropFirst()).joined(separator: " ")
    }
}
