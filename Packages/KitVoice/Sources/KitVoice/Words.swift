import Foundation

/// Text normalising shared by the matcher, the built-in commands and the self-text guard.
enum Words {
    /// Lower case, compatibility and accent folded, invisible characters removed.
    static func fold(_ s: String) -> String {
        let visible = String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        return visible.precomposedStringWithCompatibilityMapping
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "\u{2019}", with: "'")
    }

    /// One word without the punctuation around it; inner apostrophes and hyphens stay.
    static func bare(_ s: String) -> String {
        fold(s).trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
    }

    static func split(_ s: String) -> [String] {
        s.split(whereSeparator: \.isWhitespace).map { bare(String($0)) }.filter { !$0.isEmpty }
    }

    static func join(_ tokens: [HeardToken]) -> String {
        tokens.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    static func plausibleEnd(_ t: HeardToken) -> TimeInterval {
        let letters = Double(bare(t.text).count)
        return min(t.end, t.start + max(0.35, 0.15 + 0.075 * letters))
    }
}
