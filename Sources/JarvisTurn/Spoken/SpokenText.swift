import Foundation
import NaturalLanguage

/// Turns written text into text for the ear. Pure. The screen always keeps the written one.
public enum SpokenText {
    /// About 15 seconds of talking. More than that is summed up, and the whole is on the screen.
    public static let mostWords = 40, mostSentences = 5
    /// What a shortened answer may take, and what it may take when a warning is in it.
    static let shortWords = 35, warnedWords = 50

    public static func words(_ s: String) -> Int { s.split(whereSeparator: \.isWhitespace).count }
    public static func isLong(_ s: String) -> Bool { words(s) > mostWords || sentences(s).count > mostSentences }

    private static func rx(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: o) }
    /// In this order. Links and marks go, signs become words.
    private static let rules: [(NSRegularExpression, String)] = [
        (rx("```[\\s\\S]*?(?:```|$)"), "\n"),
        (rx(#"!?\[([^\]\n]*)\]\([^)\n]*\)"#), "$1"),
        (rx(#"\s*\(\s*(?:https?://|www\.)[^)\s]*\s*\)"#, [.caseInsensitive]), ""),
        (rx(#"<?(?:https?://|www\.)\S*[^\s.,;:!?)>\]"']>?"#, [.caseInsensitive]), "a link"),
        (rx(#"\s*\[(?:[A-Za-z]?\d+)(?:\s*,\s*[A-Za-z]?\d+)*\]"#), ""),
        (rx(#"(?m)^[ \t]*\|?[ \t]*:?-{2,}:?[ \t|:-]*$"#), ""),
        (rx(#"(?m)^[ \t]*(?:[-*_][ \t]*){3,}$"#), ""),
        (rx(#"(?m)^[ \t]*\|[ \t]*|[ \t]*\|[ \t]*$"#), ""),
        (rx(#"[ \t]*\|[ \t]*"#), ", "),
        (rx(#"(?m)^[ \t]*(?:>[ \t]*)+"#), ""),
        (rx(#"(?m)^[ \t]*#{1,6}[ \t]+"#), ""),
        (rx(#"(?m)^[ \t]*(?:[-*+\x{2022}\x{25E6}\x{25AA}\x{2013}\x{2014}]|\d{1,2}[.)])[ \t]+"#), ""),
        (rx(#"(?<=\d)[ \t]*[*\x{00D7}][ \t]*(?=\d)"#), " times "),
        (rx(#"\*+|~~|`+"#), ""),
        (rx(#"(?<!\w)_+([^_\n]+)_+(?!\w)"#), "$1"),
        (rx(#"[ \t]*(?:->|=>|\x{2192}|\x{21D2})[ \t]*"#), " to "),
        (rx(#"(?<=\d)[ \t]*\x{2013}[ \t]*(?=\d)"#), " to "),
        (rx(#"[ \t]+[\x{2013}\x{2014}][ \t]+|\x{2014}"#), ", "),
        (rx(#"(?:\x{2248}|~)[ \t]*(?=[\p{Sc}\d])"#), "about "),
        (rx(#"[ \t]*&[ \t]+|[ \t]+&[ \t]*"#), " and "),
        (rx(#"(?<!\w)#(?=\d)"#), "number "),
        // "goodreturns.in" is heard as "goodreturns", "en.wikipedia.org" as "wikipedia".
        (rx(#"(?<![\w@./-])(?:[a-z0-9-]+\.)*?([a-z0-9-]{2,})(?:\.(?:co|com|org|net|gov|nic|ac|edu))?\.(?:com|in|org|net|gov|edu|io|co|uk|info)\b(?![\w@/-]|\.\w)"#), "$1"),
        (rx(#"(?<=\d\.\d\d)\d{2,}\b(?!\.\d)"#), ""),
        (rx(#"[ \t]*\x{00B1}[ \t]*"#), " plus or minus "),
        (rx(#"\be\.g\.,?"#, [.caseInsensitive]), "for example"),
        (rx(#"\bi\.e\.,?"#, [.caseInsensitive]), "that is"),
        (rx(#"[ \t]{2,}"#), " "),
        (rx(#"[ \t]+(?=[.,;:!?])"#), ""),
        (rx(#",(?:[ \t]*,)+"#), ","),
    ]

    /// Without markdown, links, citation marks and pictures. Lines stay lines.
    public static func clean(_ text: String) -> String {
        var t = text
        for (r, with) in rules { t = r.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: with) }
        t = String(String.UnicodeScalarView(t.unicodeScalars.filter { !$0.properties.isEmojiPresentation && !(0xFE00...0xFE0F).contains($0.value) && $0.value != 0x200D && !(0x2600...0x27BF).contains($0.value) && !(0x1F000...0x1FAFF).contains($0.value) }))
        return t.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Whole sentences of the cleaned text. A line without a full stop is a sentence of its own; headings and "Steps:" are none.
    public static func sentences(_ text: String) -> [String] {
        let bare = rx(#"(?m)^[ \t]*(?:#{1,6}[ \t].*|\*\*[^*\n]+\*\*:?[ \t]*)$"#)
        let body = bare.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        var lines = clean(body).components(separatedBy: "\n")
        // A title: a few words over the rest, without an end.
        if lines.count > 2, words(lines[0]) <= 8, let c = lines[0].last, !".!?:,;".contains(c) { lines.removeFirst() }
        return lines.flatMap { line -> [String] in
            guard line.contains(where: \.isLetter) || line.contains(where: \.isNumber) else { return [] }
            if line.hasSuffix(":"), words(line) <= 8 { return [] }
            let k = NLTokenizer(unit: .sentence); k.string = line
            var out: [String] = []
            k.enumerateTokens(in: line.startIndex..<line.endIndex) { r, _ in let s = line[r].trimmingCharacters(in: .whitespaces); if !s.isEmpty { out.append(s) }; return true }
            if var last = out.last, let c = last.last, !".!?\"\u{201D})".contains(c) {
                while let c = last.last, ",;:".contains(c) { last.removeLast() }
                out[out.count - 1] = last + "."
            }
            return out
        }
    }

    /// The beginning, in whole sentences. For lists that code wrote: how many there are and the first ones.
    /// `begins`: a list that does not fit is begun, up to one of its commas, so that no part of a reply about several things goes unheard.
    static func lead(_ text: String, words most: Int = shortWords, begins: Bool = false) -> String {
        var out: [String] = [], n = 0
        for s in sentences(text) {
            let w = words(s)
            if !out.isEmpty, n + w > most {
                let head = s.split(separator: " ").prefix(max(0, most - n)).joined(separator: " ")
                if begins, let cut = head.lastIndex(where: { ",;".contains($0) }), words(String(head[..<cut])) >= 3 { out.append(String(head[..<cut]) + ".") }
                break
            }
            out.append(s); n += w; if out.count == mostSentences { break }
        }
        // One endless sentence: up to a comma, or the first words of it.
        guard n > most * 2, let s = out.first, out.count == 1 else { return out.joined(separator: " ") }
        let head = s.split(separator: " ").prefix(most).joined(separator: " ")
        let cut = head.lastIndex(where: { ",;:".contains($0) }).map { String(head[..<$0]) } ?? head
        return cut + "."
    }

    /// To see somebody, or that it is urgent. Shorter speech never leaves this out.
    private static let help = rx(#"\b(?:doctor|physician|therapist|lawyer|professional|emergency|urgent(?:ly)?|immediately|unsafe|danger\w*|hospital|ambulance)\b"#, [.caseInsensitive])
    static func isHelp(_ s: String) -> Bool { help.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    /// The beginning of an answer for the ear, and what it says later about getting help.
    static func opening(_ text: String) -> String {
        let l = lead(text)
        return ([l] + sentences(text).filter { isHelp($0) && !l.contains($0) }).joined(separator: " ")
    }

    private static let warning = rx(#"\b(?:doctor|physician|therapist|lawyer|professional|emergency|urgent(?:ly)?|immediately|do not|don't|never|warning|unsafe|danger\w*|stop (?:and|if|taking))\b"#, [.caseInsensitive])
    private static let stop: Set<String> = ["the", "and", "that", "this", "with", "for", "you", "your", "are", "was", "were", "have", "has", "from", "they", "them", "their", "will", "would", "could", "should", "can", "may", "when", "what", "which", "than", "then", "there", "these", "those", "into", "about", "just", "also", "more", "most", "very", "some", "each", "but", "not", "its", "it's", "here", "how", "who", "one", "out"]

    /// A summary without a model: the sentences that say most of what the rest is about, in their order. A warning always counts as one of them.
    static func gist(_ text: String, question: String = "", words most: Int = shortWords) -> String {
        let all = sentences(text)
        func terms(_ s: String) -> Set<String> { Set(s.lowercased().split { !$0.isLetter && $0 != "'" }.map(String.init).filter { $0.count > 2 && !stop.contains($0) }) }
        guard all.count > 2 else { return opening(text) }
        var often: [String: Int] = [:]; let of = all.map(terms); for t in of { for w in t { often[w, default: 0] += 1 } }
        let asked = terms(question)
        func score(_ i: Int) -> Double {
            let t = of[i], n = words(all[i])
            guard n >= 4, !t.isEmpty else { return 0 }
            let shared = t.reduce(0.0) { $0 + Double(often[$1]! - 1) } / Double(t.count).squareRoot()
            let long = n > 28 ? 0.4 : 1.0
            return (shared + Double(t.intersection(asked).count) + (i == 0 ? 2 : 0) + (warning.firstMatch(in: all[i], range: NSRange(all[i].startIndex..., in: all[i])) != nil ? 100 : 0)) * (all[i].hasSuffix("?") ? 0.1 : long)
        }
        var chosen: [Int] = [], n = 0
        for i in all.indices.sorted(by: { (score($0), -$0) > (score($1), -$1) }) where chosen.count < 3 && score(i) > 0 {
            let w = words(all[i])
            if n + w <= (isHelp(all[i]) ? max(most, warnedWords) : most) { chosen.append(i); n += w }
        }
        return chosen.isEmpty ? lead(text, words: most) : chosen.sorted().map { all[$0] }.joined(separator: " ")
    }
}
