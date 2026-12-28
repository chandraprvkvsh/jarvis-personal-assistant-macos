import Foundation

/// Jarvis never says its own name, so its own voice can never wake it.
public enum SpokenTextPolicy {
    // Runs on folded text (case, width, accents and invisible characters gone): the name inside any word ("jarvisctl" is heard as
    // the name too), split in two ("Jar-vis"), or spelled out ("J.A.R.V.I.S."). "The jar visibly broke" is not the name.
    private static let gap = "[^a-z0-9]{1,3}"
    private static let spelled = "(?:jarvis|jar[^a-z0-9]{1,3}vis(?![a-z0-9])|" + "jarvis".map(String.init).joined(separator: gap) + ")"
    private static let hindi = "\u{091C}\u{093E}\u{0930}\u{094D}\u{0935}\u{093F}\u{0938}"

    public static func containsWakeName(_ text: String) -> Bool {
        let f = Words.fold(text)
        return f.range(of: spelled, options: .regularExpression) != nil || f.contains(Words.fold(hindi)) || text.contains(hindi)
    }

    /// The text to speak. Unchanged when the name is not in it.
    public static func scrub(_ text: String) -> String {
        guard containsWakeName(text) else { return text }
        var t = text
        if t.contains(hindi) { t = t.replacingOccurrences(of: hindi, with: "assistant") }
        // Work on a form where the pattern can be replaced directly; accents elsewhere survive unless they hide the name.
        t = String(String.UnicodeScalarView(t.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .precomposedStringWithCompatibilityMapping
        t = replace(t)
        if containsWakeName(t) { t = replace(Words.fold(t)) }
        // Removing one copy can join the pieces of another; nothing may survive.
        var rounds = 0
        while containsWakeName(t), rounds < 8 { t = replace(Words.fold(t)); rounds += 1 }
        return containsWakeName(t) ? "" : t
    }

    private static func replace(_ s: String) -> String {
        var t = s
        for (pattern, with) in [
            ("(?:hey|ok|okay|hi)[\\s,]+" + spelled + "\\b\\.?", "the wake word"),
            (spelled + "\\.?['\u{2019}]s\\b", "my"),
            ("(?<![a-z0-9])" + spelled + "\\.?(?![a-z0-9])", "your assistant"),
            (spelled, "assistant "),
        ] {
            t = t.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
        return t
    }
}

/// Every line KitVoice itself asks the host to announce.
public enum FixedLine: String, CaseIterable, Sendable {
    case handsFreeOff = "Okay, I stopped listening. Use the hotkey or the menu to turn hands-free on again."
    case noisyRoom = "It is noisy here, so I will stop listening for five minutes. The hotkey still works."
    case prefixRequired = "I keep hearing my name with nothing after it. For ten minutes, please say hey first."
    case recogniserFailed = "Speech recognition keeps stopping, so hands-free is off for now. The hotkey still works."
}
