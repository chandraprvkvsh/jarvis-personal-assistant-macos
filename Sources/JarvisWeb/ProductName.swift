import Foundation

/// Which product a text is about. "Crompton DX 750W, 5 jars" and "Crompton Ameo 750W, 4 jars" share brand, power and jars; only DX and Ameo tell them apart.
/// Rules, not certainty: a text that may be about another product is left out.
public struct ProductName: Sendable, Equatable {
    /// Brand first, then what follows it, at most four. All of them must stand together for the product to be named.
    let words: [String]
    /// Every word of the name, and of the request ("electric kettle").
    private let all: Set<String>, kind: Set<String>
    /// "kettle"
    private let head: String?
    /// The chip and the model numbers, when the name has them. One "Acer Aspire 3" is a Ryzen 3 and another a Core i5, at other prices.
    private let marks: [Set<String>]
    let name: String

    private static let generic: Set<String> = Set("""
        the with and for new fast charging in of to by a an our this that it its your best top black white blue grey gray silver red green gold pink edition super portable india
        electric stainless steel plastic glass metal wireless bluetooth truly true smart digital automatic warranty renewed original latest gen generation premium powerful multipurpose heavy duty set combo model series
        type usb cordless rechargeable technology year years inch size power battery capacity ram ssd hdd intel amd core windows home android led lcd ac dc pd price amazon flipkart rs mrp rating ratings reviews review also yes no
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    /// After a name they make another product of it.
    private static let variants: Set<String> = ["pro", "plus", "max", "ultra", "lite", "mini", "neo", "se", "fe", "air", "prime", "turbo"]
    private static let spec = #"(?i)\b\d+(?:\.\d+)?[ -]?(?:mah|wh|gb|tb|w|watts?|hz|inch(?:es)?|mm|cm|kg|gms?|g|ml|l|ltr|lit(?:re|er)s?|v|volts?|k|jars?|ports?|cups?|years?|months?|stars?|blades?|speeds?|hours?|hrs?|h|pcs|pieces|pack|mp|rpm|nits|cores?|th|rd|nd|st|in)\b"#

    public init(_ name: String, ask: String) {
        self.name = name
        let thing = WebText.words(Researcher.thing(of: ask)).filter { !Self.generic.contains($0) }
        let asked = Set(WebText.words(ask))
        func own(_ s: String) -> [String] {
            var seen: Set<String> = []
            return Self.tokens(s.replacingOccurrences(of: Self.spec, with: " ", options: .regularExpression)).map(\.word).filter { !Self.generic.contains($0) && !asked.contains($0) && seen.insert($0).inserted }
        }
        // What stands before the first comma is the name; when that is only a brand, the rest is needed.
        let short = own(ResearchNotes.short(name)), w = short.count >= 2 ? short : own(name)
        words = Array((w.isEmpty ? Self.tokens(name).map(\.word) : w).prefix(4))
        marks = Self.marks(Self.tokens(name))
        all = Set(Self.tokens(name).map(\.word)); kind = asked; head = thing.last
    }

    /// Chip, number of the chip, number of the model.
    private static func marks(_ t: [Token]) -> [Set<String>] {
        var chip: Set<String> = [], cpu: Set<String> = [], model: Set<String> = []
        for (i, x) in t.enumerated() {
            let w = x.word
            if ["celeron", "pentium", "athlon", "snapdragon", "i3", "i5", "i7", "i9"].contains(w) { chip.insert(w) }
            if ["ryzen", "ultra"].contains(w), i + 1 < t.count, ["3", "5", "7", "9"].contains(t[i + 1].word) { chip.insert(w + t[i + 1].word) }
            if w.range(of: #"^\d{4,5}(?:u|h|hs|hx|g\d)$"#, options: .regularExpression) != nil { cpu.insert(w) } else if w.range(of: #"^[a-z]{1,3}\d{3,4}[a-z]?$"#, options: .regularExpression) != nil { model.insert(w) }
        }
        return [chip, cpu, model]
    }
    private func contradicts(_ other: [Set<String>]) -> Bool { zip(marks, other).contains { !$0.isEmpty && !$1.isEmpty && $0.isDisjoint(with: $1) } }
    func isSame(as o: ProductName) -> Bool { Set(words) == Set(o.words) && !contradicts(o.marks) }

    private struct Token { let word: String, at: NSRange, capital: Bool }
    private static let word = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+"#)
    private static func tokens(_ s: String) -> [Token] {
        let n = s as NSString
        return word.matches(in: s, range: NSRange(location: 0, length: n.length)).map { m in
            let w = n.substring(with: m.range)
            return Token(word: w.utf8.count == m.range.length ? w.lowercased() : WebText.fold(w), at: m.range, capital: w.first?.isUppercase == true || w.first?.isNumber == true)
        }
    }

    /// Where the product is named: from its brand to the last word that is needed.
    func places(in s: String) -> [NSRange] { places(Self.tokens(s)) }
    private func places(_ t: [Token]) -> [NSRange] {
        guard let brand = words.first else { return [] }
        var out: [NSRange] = []
        for i in t.indices where t[i].word == brand {
            var need = Set(words.dropFirst()), j = i
            while !need.isEmpty, j + 1 < t.count, t[j + 1].at.location - NSMaxRange(t[i].at) <= 220 {
                j += 1
                let w = t[j].word
                if w == brand { break }
                // "Slim 3" is no "Slim with 3 ports".
                if w.count <= 2, w.allSatisfy(\.isNumber), let k = words.firstIndex(of: w), k > 0, t[j - 1].word != words[k - 1] { continue }
                need.remove(w)
            }
            guard need.isEmpty else { continue }
            if j + 1 < t.count, Self.variants.contains(t[j + 1].word), !all.contains(t[j + 1].word), t[j + 1].at.location - NSMaxRange(t[j].at) <= 2 { continue }
            // The rest of the name, up to where the brand comes again.
            let rest = t[(j + 1)...].prefix(14).prefix { $0.word != brand && $0.at.location - NSMaxRange(t[j].at) <= 110 }
            if contradicts(Self.marks(Array(t[i...j]) + rest)) { continue }
            out.append(NSRange(location: t[i].at.location, length: NSMaxRange(t[j].at) - t[i].at.location))
        }
        return out
    }
    public func isNamed(in s: String) -> Bool { !places(in: s).isEmpty }

    /// Where another product begins: one of `others`, another of the same brand, a new number of a list, or "Pigeon Amaze Plus" before "kettle".
    private func foreign(_ s: String, _ others: [ProductName]) -> [Int] {
        let t = Self.tokens(s), own = Set(places(t).map(\.location))
        var out = others.flatMap { $0.places(t) }.map(\.location).filter { !own.contains($0) }
        for i in t.indices {
            if words.count > 1, t[i].word == words[0], !own.contains(t[i].at.location), i + 1 < t.count, t[i + 1].capital, t[i + 1].at.location - NSMaxRange(t[i].at) <= 2, isOther(t[i + 1].word) { out.append(t[i].at.location) }
            if let head, t[i].word == head || t[i].word == head + "s" {
                var j = i, run: [Token] = []
                while j > 0, i - j < 7, t[j - 1].capital, t[j].at.location - NSMaxRange(t[j - 1].at) <= 2 { j -= 1; run.append(t[j]) }
                let named = run.filter { !Self.generic.contains($0.word) && !kind.contains($0.word) && !QueryGuard.common.contains($0.word) && !$0.word.contains(where: \.isNumber) }
                if !named.isEmpty, named.allSatisfy({ !all.contains($0.word) }) { out.append(run.last!.at.location) }
            }
        }
        if let rx = try? NSRegularExpression(pattern: #"(?:^|[\s|])#?\d{1,2}[.)]\s+(?=[A-Z])"#) { out += rx.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)).map(\.range.location) }
        return out
    }
    private func isOther(_ w: String) -> Bool { !all.contains(w) && !Self.generic.contains(w) && !kind.contains(w) && !QueryGuard.common.contains(w) }

    /// What a page says about this product and no other. nil: nothing for certain.
    func part(of p: WebPages.Page, others: [ProductName]) -> WebPages.Page? {
        let itsPage = isNamed(in: p.source.title) && !others.contains { $0.isNamed(in: p.source.title) }
        var out: [String] = []
        for piece in p.text.components(separatedBy: " ... ") {
            let ends = foreign(piece, others).sorted(), n = piece as NSString
            if itsPage, ends.isEmpty { out.append(piece); continue }
            var from = 0
            for at in places(in: piece) where at.location >= from {
                let next = ends.first { $0 > at.location } ?? n.length, to = min(next, NSMaxRange(at) + 450, n.length)
                out.append(n.substring(with: NSRange(location: at.location, length: to - at.location)).trimmingCharacters(in: CharacterSet(charactersIn: " |"))); from = to
            }
        }
        let text = out.joined(separator: " ... ")
        return text.count >= 20 ? WebPages.Page(source: p.source, text: text) : nil
    }

    /// "Milton Euroline Go" of "Milton Euroline Go Electro Stainless Steel Electric Kettle 1.2L", as it is said.
    public var spoken: String {
        let s = ResearchNotes.short(name), t = Self.tokens(s)
        guard words.count >= 2, let last = t.lastIndex(where: { words.contains($0.word) }), t[...last].contains(where: { $0.word == words[0] }) else { return s }
        return (s as NSString).substring(to: NSMaxRange(t[last].at))
    }
    /// The sentence with the short name in place of the whole title of a shop.
    func shortened(_ sentence: String) -> String {
        guard let r = sentence.range(of: #"\b(?:has|have|is|are|comes?|offers?|holds?|weighs?|carries|supports?|uses|features|can|does|costs?|includes?|delivers?|provides?|charges?|takes?|runs?|lasts?)\b"#, options: .regularExpression), r.lowerBound > sentence.startIndex else { return sentence }
        let lead = String(sentence[..<r.lowerBound])
        guard isNamed(in: lead), Self.tokens(lead).allSatisfy({ all.contains($0.word) || Self.generic.contains($0.word) || kind.contains($0.word) || $0.word.contains(where: \.isNumber) }) else { return sentence }
        return "The \(spoken) " + sentence[r.lowerBound...]
    }

    /// Is this sentence about another product?
    func isAboutAnother(_ sentence: String, others: [ProductName]) -> Bool {
        if !foreign(sentence, others).isEmpty { return true }
        // "The Pigeon Amaze has ...": a name at the beginning without a word of this one.
        var t = Self.tokens(sentence)[...]
        while let f = t.first, ["the", "yes", "no"].contains(f.word) { t = t.dropFirst() }
        let lead = t.prefix { $0.capital }.filter { !Self.generic.contains($0.word) && !kind.contains($0.word) && !$0.word.allSatisfy(\.isNumber) }
        guard lead.allSatisfy({ !all.contains($0.word) }) else { return false }
        // "The ThinkBook's battery": one word is enough behind an article. "The IPS display" is a part.
        return lead.count >= 2 || lead.count == 1 && !QueryGuard.common.contains(lead[0].word) && WebText.has(#"^The [A-Z]\w*[a-z]"#, sentence) && sentence.hasPrefix("The ") && sentence.dropFirst(4).first?.isUppercase == true && sentence.dropFirst(5).first?.isLowercase == true
    }
}
