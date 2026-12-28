import Foundation

enum WebText {
    /// One line, without control, invisible or direction-changing characters.
    static func clean(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: out.append(" ")
            case .format, .privateUse, .surrogate, .unassigned: continue
            default: out.append(u)
            }
        }
        return String(out).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    /// Lower case, no accents, Latin letters: "Rāhul", "राहुल" and "RAHUL" come out (nearly) the same.
    static func fold(_ s: String) -> String {
        let t = clean(s.precomposedStringWithCompatibilityMapping)
        let latin = t.unicodeScalars.allSatisfy(\.isASCII) ? t : (t.applyingTransform(.toLatin, reverse: false) ?? t)
        return latin.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US")).lowercased()
    }
    /// A page of a shop without its menus and repetitions, so that more of its products fit: "Filters | Brand | Processor | Key Highlights | Key Highlights".
    static func dense(_ s: String) -> String {
        var seen: Set<String> = []
        return s.components(separatedBy: " ... ").map { chunk in
            var out: [String] = [], menu: [String] = []
            func flush() { if menu.count < 5 { out += menu }; menu = [] }
            for part in chunk.components(separatedBy: " | ") {
                let figure = part.contains(where: \.isNumber)
                if !figure, !seen.insert(part).inserted { continue }
                if !figure, part.split(separator: " ").count <= 3 { menu.append(part) } else { flush(); out.append(part) }
            }
            flush(); return out.joined(separator: " | ")
        }.filter { !$0.isEmpty }.joined(separator: " ... ")
    }
    static func words(_ s: String) -> [String] { fold(s).split { !($0.isLetter || $0.isNumber) }.map(String.init) }

    static func matches(_ pattern: String, _ s: String) -> [String] {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return rx.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }
    static func has(_ pattern: String, _ s: String) -> Bool { s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

    private static let short: Set<String> = ["mr.", "mrs.", "ms.", "dr.", "st.", "vs.", "e.g.", "i.e.", "no.", "approx.", "rs.", "inr.", "u.s.", "u.k.", "jr.", "sr.", "prof.",
                                             "jan.", "feb.", "mar.", "apr.", "jun.", "jul.", "aug.", "sep.", "sept.", "oct.", "nov.", "dec."]
    static func sentences(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        let all = s.split(separator: " ")
        for (i, w) in all.enumerated() {
            cur += (cur.isEmpty ? "" : " ") + w
            let bare = w.trimmingCharacters(in: CharacterSet(charactersIn: "\"')]"))
            guard let last = bare.last, ".!?".contains(last) else { continue }
            if last == ".", bare.count <= 2 || short.contains(bare.lowercased()) { continue }
            if last == ".", i + 1 < all.count, let next = all[i + 1].first, next.isLowercase { continue }                 // "2:20 a.m. on April 15"
            out.append(cur); cur = ""
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}
