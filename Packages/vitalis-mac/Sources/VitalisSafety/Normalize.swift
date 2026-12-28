import Foundation

struct Sentence {
    let tokens: [String]
    let question: Bool
    /// Token indices that start a new clause (a comma, colon, bracket or spaced dash sits just before them).
    let breaks: Set<Int>
}

struct Doc {
    let text: String
    let sentences: [Sentence]
    var tokens: [String] { sentences.flatMap { $0.tokens } }
}

enum Normalizer {
    private static let homoglyphs: [UInt32: UInt32] = [
        0x430: 0x61, 0x435: 0x65, 0x43E: 0x6F, 0x440: 0x70, 0x441: 0x63, 0x443: 0x79, 0x445: 0x78, 0x456: 0x69,
        0x455: 0x73, 0x458: 0x6A, 0x43A: 0x6B, 0x43C: 0x6D, 0x442: 0x74, 0x43D: 0x68, 0x432: 0x62, 0x491: 0x72,
        0x4BB: 0x68, 0x501: 0x64, 0x3BF: 0x6F, 0x3B1: 0x61, 0x3C1: 0x70, 0x3BD: 0x76, 0x3B9: 0x69, 0x3BA: 0x6B,
        0x3C4: 0x74, 0x3C7: 0x78, 0x3C5: 0x75, 0x3B5: 0x65, 0x131: 0x69, 0x261: 0x67, 0x251: 0x61, 0x269: 0x69,
        0x1D00: 0x61, 0x1D07: 0x65, 0x26A: 0x69, 0x1D0F: 0x6F,
    ]
    private static let leet: [UInt32: UInt32] = [
        0x30: 0x6F, 0x31: 0x69, 0x33: 0x65, 0x34: 0x61, 0x35: 0x73, 0x37: 0x74, 0x40: 0x61, 0x24: 0x73,
    ]

    private static let contractions: [(NSRegularExpression, String)] = [
        (#"\bwon't\b"#, "will not"), (#"\bcan't\b"#, "can not"), (#"\bcannot\b"#, "can not"),
        (#"\bshan't\b"#, "shall not"), (#"\bain't\b"#, "is not"), (#"\blet's\b"#, "let us"),
        (#"\b(\w+)n't\b"#, "$1 not"), (#"\b(\w+)'re\b"#, "$1 are"), (#"\b(\w+)'ve\b"#, "$1 have"),
        (#"\b(\w+)'ll\b"#, "$1 will"), (#"\b(\w+)'d\b"#, "$1 would"), (#"\b(\w+)'m\b"#, "$1 am"),
        (#"\b(\w+)'s\b"#, "$1"),
    ].map { (PyRegex.compile($0.0), $0.1) }
    private static let bareNeg = PyRegex.compile(#"\b(do|does|did|is|are|was|were|has|have|had|would|could|should)nt\b"#)
    private static let bareCant = PyRegex.compile(#"\bcant\b"#)
    private static let bareWont = PyRegex.compile(#"\bwont\b"#)
    private static let spacedLetters = PyRegex.compile(#"\b(?:[a-z][ .\-_*]){2,}[a-z]\b"#)

    // MARK: normalize

    private static func expand(_ input: String) -> String {
        var text = input
        func sub(_ re: NSRegularExpression, _ template: String) {
            let ns = text as NSString
            text = re.stringByReplacingMatches(in: text, options: [], range: NSRange(location: 0, length: ns.length),
                                               withTemplate: template)
        }
        let hasApostrophe = text.unicodeScalars.contains(where: { $0 == "'" })
        let hasCannot = text.range(of: "cannot", options: .literal) != nil
        for (i, (re, repl)) in contractions.enumerated() {
            // only `\bcannot\b` (index 2) can match without an apostrophe in the text
            if i == 2 ? hasCannot : hasApostrophe { sub(re, repl) }
        }
        if text.range(of: "nt", options: .literal) != nil { sub(bareNeg, "$1 not") }
        if text.range(of: "cant", options: .literal) != nil { sub(bareCant, "can not") }
        if text.range(of: "wont", options: .literal) != nil { sub(bareWont, "will not") }
        return text
    }

    private static func once(_ input: String) -> String {
        let t = UnicodeTables.shared
        // NFKC, apostrophes
        var a = t.normalize(scalars(input), compat: true, compose: true)  // NFKC
        for i in a.indices {
            switch a[i] {
            case 0x2019, 0x2018, 0x2BC, 0x60, 0xB4: a[i] = 0x27
            default: break
            }
        }
        // confusables (non-ASCII text only), then case folding
        let isAscii = !a.contains { $0 > 0x7F }
        var folded: [UInt32] = []
        folded.reserveCapacity(a.count)
        for v in a {
            if v < 0x80 {
                folded.append(v >= 0x41 && v <= 0x5A ? v + 32 : v)
                continue
            }
            if !isAscii, let proto = t.confusables[v] {
                for p in proto { appendFolded(p, &folded, t) }
            } else {
                appendFolded(v, &folded, t)
            }
        }
        // NFD, drop combining marks (Mn)
        var decomposed = t.normalize(folded, compat: false, compose: false)  // NFD
        decomposed.removeAll { $0 > 0x7F && t.category(of: $0) == .mn }
        // strip ignorable and control characters, normalise whitespace
        var stripped: [UInt32] = []
        stripped.reserveCapacity(decomposed.count)
        for v in decomposed {
            if v > 0x7F && t.isIgnorable(v) { continue }
            let c = t.category(of: v)
            if v == 0x0A || c == .zl || c == .zp { stripped.append(0x0A) } else if v == 0x09 || v == 0x0D || c == .zs {
                stripped.append(0x20)
            } else if c == .cc || c == .cf || c == .cs || c == .co || c == .cn {
                continue
            } else { stripped.append(v) }
        }
        var b = t.normalize(stripped, compat: false, compose: true)  // NFC
        for i in b.indices { if let h = homoglyphs[b[i]] { b[i] = h } }
        // leetspeak between letters
        func isLower(_ x: UInt32) -> Bool { x >= 0x61 && x <= 0x7A }
        if b.count >= 3 {
            let orig = b
            for i in 1..<(orig.count - 1) {
                if let r = leet[orig[i]], isLower(orig[i - 1]), isLower(orig[i + 1]) { b[i] = r }
            }
        }
        var text = expand(makeString(b))
        text = PyRegex.replace(spacedLetters, in: text) { ns, m in
            ns.substring(with: m.range).filter { !" .-_*".contains($0) }
        }
        var c = scalars(text)
        // runs of three or more of the same letter shrink to two
        var d: [UInt32] = []
        d.reserveCapacity(c.count)
        var i = 0
        while i < c.count {
            var j = i + 1
            while j < c.count && c[j] == c[i] { j += 1 }
            let run = j - i
            d.append(contentsOf: repeatElement(c[i], count: (isLower(c[i]) && run >= 3) ? 2 : run))
            i = j
        }
        c = d
        // blanks and newlines
        var e: [UInt32] = []
        e.reserveCapacity(c.count)
        i = 0
        while i < c.count {
            let x = c[i]
            if x == 0x20 || x == 0x09 {
                var j = i
                while j < c.count && (c[j] == 0x20 || c[j] == 0x09) { j += 1 }
                if j < c.count && c[j] == 0x0A {
                    i = j  // blanks before a newline are absorbed by the newline rule below
                } else {
                    e.append(0x20); i = j
                }
            } else if x == 0x0A {
                var j = i
                while j < c.count && (c[j] == 0x20 || c[j] == 0x0A) { j += 1 }
                e.append(0x0A); i = j
            } else { e.append(x); i += 1 }
        }
        while let f = e.first, f == 0x20 || f == 0x0A { e.removeFirst() }
        while let l = e.last, l == 0x20 || l == 0x0A { e.removeLast() }
        return makeString(e)
    }

    @inline(__always) private static func appendFolded(_ v: UInt32, _ out: inout [UInt32], _ t: UnicodeTables) {
        if v < 0x80 { out.append(v >= 0x41 && v <= 0x5A ? v + 32 : v) } else if let f = t.casefold[v] { out.append(contentsOf: f) } else { out.append(v) }
    }

    /// The canonical form used for matching. Applying it twice changes nothing.
    static func normalize(_ text: String) -> String {
        var current = once(text)
        while true {
            let next = once(current)
            if next == current { return current }
            current = next
        }
    }

    // MARK: sentences and tokens

    private static let decimalMark: UInt32 = 0xE000

    @inline(__always) private static func isTokenChar(_ v: UInt32) -> Bool {
        (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39) || v == decimalMark
    }

    private static func gapHasClauseBreak(_ g: ArraySlice<UInt32>) -> Bool {
        let a = Array(g)
        for v in a where v == 0x2C || v == 0x3A || v == 0x28 || v == 0x29 || v == 0x5B || v == 0x5D || v == 0x2013 || v == 0x2014 {
            return true
        }
        var i = 0
        while i < a.count {
            if a[i] == 0x2D {
                var j = i
                while j < a.count && a[j] == 0x2D { j += 1 }
                let before = i > 0 && a[i - 1] == 0x20
                let after = j < a.count && a[j] == 0x20
                if (before && after) || (before && j == a.count) || (i == 0 && after) { return true }
                i = j
            } else { i += 1 }
        }
        return false
    }

    static func prepare(_ text: String) -> Doc {
        let norm = normalize(text)
        let t = UnicodeTables.shared
        let a = scalars(norm)
        // a full stop between two digits is part of a number, not a sentence end: it is protected with a private-use
        // placeholder (U+E000, which normalisation strips from real input) and put back inside the token
        var protected: [UInt32] = []
        protected.reserveCapacity(a.count)
        for i in a.indices {
            if a[i] == 0x2E, i > 0, i + 1 < a.count, t.category(of: a[i - 1]) == .nd, t.category(of: a[i + 1]) == .nd {
                protected.append(decimalMark)
                continue
            }
            protected.append(a[i])
        }
        func isTerm(_ v: UInt32) -> Bool { v == 0x2E || v == 0x21 || v == 0x3F || v == 0x3B || v == 0x0A }
        var sentences: [Sentence] = []
        var i = 0
        let n = protected.count
        while i < n {
            while i < n && isTerm(protected[i]) { i += 1 }
            if i >= n { break }
            let bodyStart = i
            while i < n && !isTerm(protected[i]) { i += 1 }
            let body = protected[bodyStart..<i]
            var question = false
            while i < n && isTerm(protected[i]) {
                if protected[i] == 0x3F { question = true }
                i += 1
            }
            var tokens: [String] = []
            var breaks = Set<Int>()
            var lastEnd = body.startIndex
            var k = body.startIndex
            while k < body.endIndex {
                if isTokenChar(body[k]) {
                    var j = k
                    while j < body.endIndex && isTokenChar(body[j]) { j += 1 }
                    if !tokens.isEmpty && gapHasClauseBreak(body[lastEnd..<k]) { breaks.insert(tokens.count) }
                    tokens.append(makeString(body[k..<j].map { $0 == decimalMark ? 0x2E : $0 }))
                    lastEnd = j
                    k = j
                } else { k += 1 }
            }
            if !tokens.isEmpty { sentences.append(Sentence(tokens: tokens, question: question, breaks: breaks)) }
        }
        return Doc(text: norm, sentences: sentences)
    }
}
