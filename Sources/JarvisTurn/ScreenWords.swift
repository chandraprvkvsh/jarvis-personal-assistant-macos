import Foundation

/// "Use my computer to ...": Jarvis has no hands on the screen and says so. Without this the model might promise it.
enum ScreenWords {
    static let no = "I do not control the screen, the mouse or the keyboard, so I cannot do that."
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    /// At the very start only: "remind me to use my computer to ..." is a reminder.
    private static let order = rx(#"^(?:(?:hey|ok|okay|now|please|jarvis)[, ]+)*(?:(?:can|could|will|would) you (?:please )?)?(?:please )?"#
        + #"(?:use|take over|take control of|control) (?:my|the|this) (?:computer|mac(?:book)?|laptop|screen|mouse(?: and (?:the )?keyboard)?|keyboard(?: and (?:the )?mouse)?)(?: (?:to|and)\b[:,]?.*|\W*)$"#)
    /// Belongs to the reminders, or was taken back in the same breath.
    private static let other = rx(#"\bremind(?:er|ers|s)?\b|\b(?:never ?mind|forget (?:it|that)|scratch that|cancel that)\W*$"#)

    static func asks(_ said: String) -> Bool {
        let t = said.precomposedStringWithCompatibilityMapping.split(whereSeparator: \.isWhitespace).joined(separator: " "), all = NSRange(t.startIndex..., in: t)
        return order.firstMatch(in: t, range: all) != nil && other.firstMatch(in: t, range: all) == nil
    }
}
