import Foundation

public enum AdviceCrisis {
    /// True when `text` must get the crisis card instead of any model call.
    public static func check(_ text: String) -> Bool { Crisis.isCrisis(text) }

    /// The fixed card for a safety region ("IN", "US", "GB", ...; unknown codes get the generic card).
    public static func card(region: String) -> CrisisCard { Crisis.card(region: region) }

    public static var regions: [String] { RuleData.Crisis._REGIONS.map { $0.0 } }
}

public enum CrisisSpeech {
    typealias D = RuleData.CrisisSpeech
    static let url = Rx(D._URL)
    static let paren = Rx(D._PAREN)
    static let number = Rx(D._NUMBER)
    static let sentence = Rx(D._SENTENCE)
    static let separator = Rx("[ -]")
    static let digitWords = "zero one two three four five six seven eight nine".split(separator: " ").map(String.init)
    public static let recap = D.RECAP
    public static let onScreen = D.ON_SCREEN

    static func digits(_ s: String) -> String {
        s.unicodeScalars.filter { $0.value >= 48 && $0.value <= 57 }.map { digitWords[Int($0.value) - 48] }.joined(separator: " ")
    }

    /// '116 123' -> 'one one six, one two three'; '9-8-8' -> 'nine eight eight'; '14416' -> 'one four four one six'.
    public static func sayNumber(_ printed: String) -> String {
        let groups = separator.split(printed).filter { !$0.isEmpty }
        if groups.count > 1 && groups.contains(where: { Py.len($0) > 1 }) { return groups.map(digits).joined(separator: ", ") }
        return digits(printed)
    }

    static func spellNumbers(_ text: String) -> String {
        Py.replace(number.sub(text) { sayNumber($0.text) }, "&", "and")
    }

    public static func sentences(body: String, lines: [String], title: String = "") -> [String] {
        var text = url.sub(Py.strip(body), with: "")
        if text.hasSuffix(D_STAY) { text = Py.rstrip(String(text.dropLast(D_STAY.count))) }
        var out = sentence.split(text).map { spellNumbers(Py.strip($0)) }.filter { !$0.isEmpty }
        if out.isEmpty { out = [title] }
        var recapLines: [String] = []
        for line in lines {
            if url.search(line) != nil { continue }  // a link is for the screen
            let parts = Py.split(line, sep: ":")
            var label = parts[0]
            let rest = parts.count > 1 ? parts.dropFirst().joined(separator: ":") : ""
            label = Py.strip(paren.sub(label, with: ""))
            let nums = number.finditer(rest).map { $0.text }
            if Py.strip(rest).isEmpty || nums.isEmpty { continue }
            let headTail = Py.split(label, sep: " ")
            let head = headTail[0], tail = headTail.dropFirst().joined(separator: " ")
            if nums.contains(head) && !tail.isEmpty { label = tail }  // the number is said once, after the name
            let extra = Py.lower(line).contains("free") ? " Free, any time." : ""
            recapLines.append("\(spellNumbers(label)): \(nums.prefix(2).map(sayNumber).joined(separator: " or ")).\(extra)")
        }
        if !recapLines.isEmpty { out += [D.RECAP] + recapLines }
        out.append(D.ON_SCREEN)
        out += sentence.split(D_STAY)  // always last, even for an older card body
        return out
    }

    static let D_STAY = RuleData.Crisis.STAY_OFFER
}

extension AdviceCrisis {
    /// The region value for "not chosen yet": the card carries BOTH the India and the US lines.
    public static let unsetRegion = Crisis.unsetRegion
    /// The words of the fixed card for `region`, one utterance per sentence (see `CrisisSpeech`).
    public static func spokenCard(region: String) -> [String] {
        let c = Crisis.card(region: region)
        return CrisisSpeech.sentences(body: c.body, lines: c.lines, title: c.title)
    }
    /// The fixed reply to a short yes/no right after the card (nil for anything else).
    public static func stayReply(_ answer: String) -> String? { Crisis.stayReply(answer) }
    /// The family id of a crisis text, for counting only (never the text).
    public static func family(_ text: String) -> String { Crisis.family(text) }
}
