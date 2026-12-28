import Foundation

public enum Wording {
    public static let banned: [String] = ProactiveData.Wording.BANNED
    static let rx = RxCache.get(banned.joined(separator: "|"), ci: true)

    /// True when `text` contains none of the banned (shaming, pressuring) words.
    public static func isCalm(_ text: String) -> Bool { rx.search(text) == nil }
}
