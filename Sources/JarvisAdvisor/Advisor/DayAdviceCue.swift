import Foundation
import KitAdvice

public enum DayAdviceCue {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let lead = rx(#"^(?:(?:hey|hi|ok|okay|so|and|well|please|jarvis|assistant|can you|could you|would you|tell me)[, ]+)+"#)
    private static let tail = rx(#"(?:[, ]+(?:please|jarvis|thanks|thank you))+$"#)
    private static let when = #"(?: (?:today|now|right now|next|first|this (?:morning|afternoon|evening)|for (?:today|the day)|with my day|today first|first today|next today))*"#
    private static let patterns = [
        rx(#"^what (?:should|do|must|can) i (?:do|work on|focus on|tackle|start with|prioriti[sz]e|be doing)"# + when + "$"),
        rx(#"^what i should (?:do|work on|focus on|tackle|start with)"# + when + "$"),
        rx(#"^(?:help me )?(?:to )?(?:plan|prioriti[sz]e|organi[sz]e) (?:my|the|today|our)(?: (?:day|morning|afternoon|evening|tasks|work))?"# + when + "$"),
        rx(#"^(?:advise me|give me (?:some |any )?advice|any advice|what (?:do|would) you (?:suggest|recommend|advise)|what(?:'s| is) your advice)"# + when + "$"),
        rx(#"^where (?:should|do) i (?:start|begin)"# + when + "$"),
        rx(#"^what(?:'s| is) (?:the )?most (?:important|urgent)(?: thing)?(?: to do)?"# + when + "$"),
        rx(#"^what (?:matters|needs me)(?: most)?"# + when + "$"),
        rx(#"^(?:aaj |abhi |ab )?(?:(?:mai|main|mujhe) )?(?:aaj |abhi |ab )?kya (?:karu|karun|karoon|kru|karna chahiye|karna hai)(?: aaj| abhi| ab)?$"#),
    ]

    static func plain(_ raw: String) -> String {
        var t = raw.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let edge = CharacterSet(charactersIn: " .!?,;:\t\n")
        t = t.trimmingCharacters(in: edge)
        for r in [lead, tail] { t = r.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "") }
        return t.trimmingCharacters(in: edge)
    }

    public static func matches(_ raw: String) -> Bool {
        let t = plain(raw)
        return t.count <= 120 && patterns.contains { $0.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil }
    }
}
