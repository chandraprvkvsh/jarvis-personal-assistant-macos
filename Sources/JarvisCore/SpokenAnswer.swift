import Foundation

/// The ways people say yes and no to one question that was just read out ("yeah, go ahead", "haan, kar do", "yes, the bank one").
/// It answers that question only: a yes that names something else, or more than was asked, is no answer.
public enum SpokenAnswer {
    /// "Okay" and "thanks" are also said to end a conversation. They approve nothing.
    private static let strong = FallbackParser.rx(#"\b(?:yes|yeah|yep|yup|yea|sure|do it|do that|confirm(?:ed)?|go ahead|go for it|please do|absolutely|definitely|haan|haa|han|bilkul|kar do|kardo|kar dijiye|correct|exactly|bang on|spot on|perfect|aage badho|that'?s (?:right|correct|it|the one))\b"#)
    private static let named = FallbackParser.rx(#"^(?:yes|yeah|yep|yup|yea|haan|haa|han)(?: please)?[, ]+(?:(?:delete|remove|clear|i (?:mean|meant)) )?(?:the |my )?(.+?)(?: (?:one|task|reminder|wala|wali))?(?: please)?$"#)
    private static let removes = FallbackParser.rx(#"\b(?:delete|remove|forget|clear)\b"#), takeOut = FallbackParser.rx(#"^(?:haan|haa|han|yes|yeah|the+k hai|thik hai)(?: ji)?[, ]+(?:(?:use|usko|isko|ise|wo|woh) )?(?:nika+l|hata+|mita+|uda+|(?:delete|remove) kar)(?: hi)? ?(?:do|dena|dijiye|de)$"#)
    private static let verbOnly = FallbackParser.rx(#"^(?:(?:yes|yeah|yep|yup|yea|sure|ok|okay|haan|haa|han|correct|exactly|right|perfect|(?:yes,? )?that'?s (?:right|correct|it|the one)|please|go ahead)(?: please)?[, ]+)+(?:and )?(?:please )?(?:delete|remove|clear|forget|drop|bin|scrap|trash|wipe|erase|discard|dump|kill|get rid of|throw (?=(?:it|that) (?:out|away)))(?: (?:it|that|that one|this))?(?: (?:out|away|now))?(?: please)?$"#)
    /// The recogniser changes the tense: "yes. Deleted." came back for "yes, delete it". Only behind a plain yes, and with nothing named: "it was deleted" is a report.
    private static let otherTense = FallbackParser.rx(#"^(?:yes|yeah|yep|yup|yea|sure|haan|haa|han)(?: please)?[, ]+(?:deleted|deletes|removed|removes|cleared|clears|erased|erases)(?: (?:it|that|that one|this))?(?: please)?$"#)
    private static let several = FallbackParser.rx(#"\b(?:all|both|them|these|those|every\w*)\b"#), two = FallbackParser.rx(#"\b(?:both|2|two)\b"#)

    private static let polite = [(#"^(?:mm+-? ?hm+|uh-? ?huh|mhm+)[, ]+(?=(?:go ahead|yes|do it|delete it)\b)"#, ""), (#"[,. ]+(?:thanks|thank you|thankyou)(?: (?:so|very) much| a lot)?(?: (?:jarvis|sir))?$"#, ""), (#"\bthat is (?=right|correct|the one|it\b)"#, "that's "), (#"^(haan|haa|han) ji\b"#, "$1"), (#"^((?:haan|haa|han|yes|yeah)[, ]+)(?:wahi|wohi)(?: wala| wali)?[, ]+(?=\S)"#, "$1"), (#"\bgo ahead and (?=(?:delete|remove|do)\b)"#, "go ahead, ")]

    /// `question`: what was read out, for example `Shall I delete "Call the bank". Yes or no.` nil: the words are no plain answer to it.
    public static func read(_ raw: String, to question: String) -> Bool? {
        let t = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!,\t\n")).replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: #"[.!]\s+"#, with: ", ", options: .regularExpression)
        guard !t.isEmpty, t.count <= 80, !t.contains("?") else { return nil }
        // "Yes, please do. Thank you so much.", "haan ji, wahi, nikaal do", "that is the one": the same yes in more words.
        let short = polite.reduce(t) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: [.regularExpression, .caseInsensitive]) }.trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
        if short != t, !short.isEmpty { return read(short, to: question) }
        if FallbackParser.hit(FallbackParser.no, t) { return false }
        let titles = quoted(question)
        // What was asked, without the names: a title may say "all" as well.
        let frame = question.replacingOccurrences(of: #""[^"]*""#, with: "", options: .regularExpression)
        if FallbackParser.hit(several, t) {
            guard FallbackParser.hit(several, frame), !FallbackParser.hit(two, t) || FallbackParser.hit(two, frame) else { return nil }
            // "Yes, both": a yes, and how many it is for.
            let bare = t.replacingOccurrences(of: #"(?i)[, ]+(?:both|all|everything|every one|every single one)(?: of (?:them|those|these|it))?$"#, with: "", options: .regularExpression)
            if bare != t, FallbackParser.hit(FallbackParser.yes, bare), FallbackParser.hit(strong, bare) { return true }
        }
        // "Haan, nikaal do": a yes with the verb of the question.
        if FallbackParser.hit(removes, frame), FallbackParser.hit(takeOut, t) { return true }
        // "Yep, delete", "yes, remove it".
        if FallbackParser.hit(removes, frame), FallbackParser.hit(verbOnly, t) || FallbackParser.hit(otherTense, t) { return true }
        if FallbackParser.hit(FallbackParser.yes, t) { return FallbackParser.hit(strong, t) ? true : nil }
        if FallbackParser.hit(removes, frame), titles.count == 1, inPieces(t, titles[0]) { return true }
        guard titles.count == 1, let m = named.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        // Every single word is in the name, small ones too: "yes, I was at the bank" is a sentence of its own.
        func words(_ s: String) -> [String] { s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty } }
        let want = (t as NSString).substring(with: m.range(at: 1)), title = Set(words(titles[0])), stems = Set(TaskMatcher.tokens(titles[0]))
        return !TaskMatcher.tokens(want).isEmpty && words(want).allSatisfy { w in title.contains(w) || !TaskMatcher.tokens(w).isEmpty && stems.isSuperset(of: TaskMatcher.tokens(w)) } ? true : nil
    }
    /// "Yeah that one, remove", "yes please, it can go", "go on, delete that": every piece is a yes, points at the one thing asked about, or asks for it
    /// to go. One word about anything else, a "but" or a "not", and it is no answer.
    private static func inPieces(_ s: String, _ title: String) -> Bool {
        var rest = s.lowercased().replacingOccurrences(of: #"[,.;!\s]+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        var agreed = false, asked = false
        let name = Set(title.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init))
        while !rest.isEmpty {
            if let l = begins(gone, rest) { asked = true; rest = cut(rest, l) }
            else if let l = begins(agree, rest) { agreed = true; rest = cut(rest, l) }
            else if let l = begins(filler, rest) { rest = cut(rest, l) }
            else if let w = rest.split(separator: " ").first.map(String.init), name.contains(w), asked { rest = cut(rest, w.count) }
            else { return false }
        }
        return asked && (agreed || FallbackParser.hit(order, s.trimmingCharacters(in: .whitespaces)))
    }
    private static func begins(_ r: NSRegularExpression, _ s: String) -> Int? { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).map(\.range.length) }
    private static func cut(_ s: String, _ n: Int) -> String { (s as NSString).substring(from: n).trimmingCharacters(in: .whitespaces) }
    private static let point = "(?:(?:that|this|the) (?:one|task|reminder|entry|thing)|it|that|this)"
    private static let gone = FallbackParser.rx("^(?:(?:delete|remove|erase|drop|bin|scrap|trash|wipe|discard|dump|clear|get rid of)(?: " + point + ")?(?: (?:out|away|off(?: (?:the|my) list)?|from (?:the|my) list))?|(?:take|throw|strike|cross|knock) " + point + " (?:out|away|off(?: (?:the|my) list)?)|" + point + " (?:can|should|may|must|has to) go)(?= |$)")
    private static let agree = FallbackParser.rx(#"^(?:yes|yeah|yep|yup|yea|sure|correct|exactly|right|absolutely|definitely|go (?:on|ahead)|go for it|do it|please do|haan|haa|han|ji|bilkul|that'?s (?:right|correct|it|the one))(?= |$)"#)
    private static let filler = FallbackParser.rx("^(?:please|ok|okay|and|then|now|just|so|the|sir|jarvis|thanks|thank you|entirely|completely|for good|i (?:mean|meant)|" + point + ")(?= |$)")
    private static let order = FallbackParser.rx("^(?:(?:please|ok|okay|just|so|jarvis)[, ]+)*(?:delete|remove|erase|bin|trash|wipe|discard|get rid of|take|throw) " + point + #"\b"#)

    private static func quoted(_ s: String) -> [String] { s.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element) }
}
