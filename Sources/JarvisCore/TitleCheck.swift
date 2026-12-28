import Foundation

public enum TitleCheck {
    private static let points = FallbackParser.rx(#"\b(?:it|that|this|them|those|these|him|her)\b"#)
    private static let around = FallbackParser.rx(#"\b(?:back|again|up|over|off|out|now|then|please|to|with|about|for|on|do|the|an?|one|two|three|days?|weeks?|months?|hours?|minutes?|before|after|earlier|later|all)\b"#)

    /// "The one pushed", of "I need the Friday one pushed to Saturday": one of those on the list, and no name.
    private static let someOne = FallbackParser.rx(#"^(?:the |that |this |my )?(?:other |same )?(?:ones?|things?|stuff)(?: \w+(?:ed|en|ing|t|off|out|up|back|down)){0,2}$"#)
    /// "Renew it", "Call him back": a verb and a word that points at something this name leaves out.
    public static func isHollow(_ title: String) -> Bool {
        if FallbackParser.hit(someOne, title) { return true }
        guard FallbackParser.hit(points, title) else { return false }
        let rest = without(around, without(points, title))
        return rest.split { !($0.isLetter || $0.isNumber) }.count <= 1
    }

    /// "Our SSL certificate, I don't want that lapsing": what a sentence names first, set off by a comma, before it says what to do.
    private static let topic = FallbackParser.rx(#"^(?:(?:so|ok|okay|um+|uh+|and|also|hey|jarvis|please)[, ]+)*((?:the|my|our|this|that|those|these) (?:[\p{L}\p{N}&'-]+ ){0,4}[\p{L}\p{N}&'-]+)(?=\s*[,;:\x{2026}\x{2013}\x{2014}-])"#)
    /// "End it all by Friday, the GST stuff I mean".
    private static let meant = FallbackParser.rx(#"[,;.] *((?:the|my|our) (?:[\p{L}\p{N}&'-]+ ){0,3}[\p{L}\p{N}&'-]+),? i mean\b"#)
    private static let verbs = FallbackParser.rx(#"\b(?:is|are|was|were|has|have|had|will|would|can|need|needs|must|should|keeps?|says?|said|want|wants|expires?|ends?|and|or|if|when|that|i|we|he|she|they)\b"#)
    public static func topic(of sentence: String) -> String? {
        guard let m = meant.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)) ?? topic.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)) else { return nil }
        var t = (sentence as NSString).substring(with: m.range(at: 1))
        t = t.replacingOccurrences(of: #"(?i)^(?:this|that|those|these) "#, with: "the ", options: .regularExpression)
        return FallbackParser.hit(verbs, t) || OwnerWords.stems(t).isEmpty ? nil : t.prefix(1).lowercased() + t.dropFirst()
    }
    private static let thing = FallbackParser.rx(#"\b(?:it|that|this|them|those|these)(?: all)?\b"#)
    /// "Renew it" with "our SSL certificate" is "Renew our SSL certificate". Never a person: "him" is not what stands in front.
    public static func filled(_ title: String, from sentence: String) -> String? {
        guard isHollow(title), let t = topic(of: sentence), let m = thing.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) else { return nil }
        return (title as NSString).replacingCharacters(in: m.range, with: t)
    }
    public static func question(_ title: String) -> String { "\"\(title)\" does not say what it is about, so nothing is set. Please say it again with the name." }

    /// A new name for something on the list. What is added must be in this very sentence; when words are only taken away, those must be.
    /// "Put the earlier name back" says neither, whatever name the model remembers.
    public static func renames(_ old: String, to new: String, in sentence: String) -> Bool {
        let a = OwnerWords.stems(old), b = OwnerWords.stems(new), said = OwnerWords.stems(sentence)
        if !b.isEmpty, b.isSubset(of: said) { return true }
        let added = b.subtracting(a), gone = a.subtracting(b)
        if !added.isEmpty { return Double(added.intersection(said).count) / Double(added.count) >= 0.65 }
        return !gone.isEmpty && gone.isSubset(of: said)
    }

    private static let orders = [#"^(?:rename|relabel|retitle) (.+?) (?:to|as|into) (.+)$"#, #"^(?:change|edit|correct) the (?:name|title|wording) of (.+?) to (.+)$"#,
        #"^(?:the |my )?(.+?)(?: (?:one|task|reminder|entry|item))?,? should (?:say|read|be called) (.+)$"#, #"^(?:the |my )?(.+?)(?: (?:one|task|reminder|entry|item))?,? (?:(?:can|could) you )?(?:please )?call it (.+)$"#].map(FallbackParser.rx)
    private static let polite = FallbackParser.rx(#"^(?:(?:hey|ok|okay|so|and|jarvis|please|um+|uh+|(?:can|could|would) you)[, ]+)+|(?:[, ]+please)$"#)
    /// "Rename the eye check-up to eye test": which one, and its new name, read by code alone.
    public static func order(_ raw: String) -> (which: String, name: String)? {
        let t = without(polite, raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!"))).trimmingCharacters(in: .whitespaces)
        guard raw.count <= 200, !raw.contains("?") else { return nil }
        for r in orders {
            guard let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { continue }
            let which = (t as NSString).substring(with: m.range(at: 1)), name = TakenBack.name((t as NSString).substring(with: m.range(at: 2)))
            guard !OwnerWords.stems(which).isEmpty, !OwnerWords.stems(name).isEmpty, !isHollow(name), name.split(separator: " ").count <= 12, !name.contains(where: { ",;".contains($0) }) else { return nil }
            return (which, name)
        }
        return nil
    }
    private static func without(_ r: NSRegularExpression, _ s: String) -> String { r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "") }
}
