import Foundation

/// Sentences a model adds out of politeness. Read aloud they only take time, and "Anything else?" would open the microphone for nothing.
public enum Filler {
    private static let whole = try! NSRegularExpression(pattern: "^(?:" + [
        #"(?:is there |do you need |can i (?:help|get|do) (?:you )?(?:with )?)?anything else\b.{0,40}\?"#, #"(?:is there )?something else\b.{0,40}\?"#, #"(?:how|what) else can i (?:help|do)\b.{0,30}\?"#,
        #"(?:do you )?want me to help(?: you)?\b.{0,60}\?"#, #"is there (?:something|anything) (?:specific|in particular)\b.{0,60}\?"#,
        // An offer to do what nobody asked for. A question that is needed comes as a tool call.
        #"(?:(?:do|would) you (?:want|like) me to|want me to|shall i|should i)\b(?!.*\bor\b).{0,120}\?"#, #"is there (?:something|anything) you(?:'d| would) like\b.{0,90}\?"#,
        #"(?:please )?(?:just )?let me know if\b.{0,90}"#, #"feel free to\b.{0,90}"#, #"i(?:'m| am) (?:always )?here (?:to help|if you need)\b.{0,40}"#, #"i(?:'d| would) be (?:happy|glad) to(?: help)?(?: (?:you )?with (?:that|this))?"#,
        #"(?:that(?:'s| is) an? |what an? )?(?:great|good|excellent|interesting|fantastic) (?:question|idea|choice)"#, #"(?:i )?hope (?:that|this) helps"#, #"(?:of course|certainly|absolutely|sure thing|great)"#,
    ].joined(separator: "|") + #")[.! ]*$"#, options: [.caseInsensitive])
    private static let lead = try! NSRegularExpression(pattern: #"^(?:(?:of course|certainly|absolutely|sure thing|great question|good question)[,.!]+ +|as an ai(?: (?:assistant|model|language model))?, +)"#, options: [.caseInsensitive])

    /// The sentence without it. nil: there was nothing else in it.
    public static func trim(_ raw: String) -> String? {
        let s = raw.replacingOccurrences(of: "\u{2019}", with: "'"), all = NSRange(s.startIndex..., in: s)
        if whole.firstMatch(in: s.trimmingCharacters(in: .whitespaces), range: NSRange(location: 0, length: s.trimmingCharacters(in: .whitespaces).utf16.count)) != nil { return nil }
        guard let m = lead.firstMatch(in: s, range: all), let r = Range(m.range, in: s) else { return raw }
        let rest = s[r.upperBound...]
        return rest.isEmpty ? raw : rest.prefix(1).uppercased() + rest.dropFirst()
    }
}
