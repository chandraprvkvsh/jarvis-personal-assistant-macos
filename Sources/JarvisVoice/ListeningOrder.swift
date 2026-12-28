import Foundation

/// "Jarvis, pause", "pause Jarvis": stop listening until the talk key or the menu. No question comes back. Whole sentences only: "pause my reminders",
/// "pause the music" and "pause for an hour" are for others.
public enum ListeningOrder {
    /// The recogniser changes the tense ("paused").
    private static let words: Set<String> = ["pause", "paused", "pause yourself", "pause listening", "paused listening", "pause the listening", "pause hands free", "pause handsfree", "stop listening", "stopped listening"]
    private static let around: Set<String> = ["please", "now", "hey", "ok", "okay", "just"]

    private static let quiet: Set<String> = ["stop", "stopped", "stops", "stop it", "stop talking", "stopped talking", "stop speaking", "be quiet", "quiet", "enough", "that's enough", "shut up"]

    private static func split(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init) }

    /// Said or typed to Jarvis: with the name, the talk key or the keyboard.
    public static func isPause(_ text: String) -> Bool {
        var w = split(text)
        while let l = w.last, w.count > 1, around.contains(l) || l == "jarvis" { w.removeLast() }
        while let f = w.first, w.count > 1, around.contains(f) || f == "jarvis" { w.removeFirst() }
        return words.contains(w.joined(separator: " "))
    }
    /// A whole utterance that only asks for quiet. "Cancel" is none: it could be meant for what was asked.
    public static func isHush(_ text: String) -> Bool {
        var w = split(text)
        while let l = w.last, around.contains(l) || l == "jarvis" { w.removeLast() }
        while let f = w.first, around.contains(f) || f == "jarvis" { w.removeFirst() }
        return quiet.contains(w.joined(separator: " "))
    }
    /// The same with the name in it: no wake word came before.
    public static func isNamedPause(_ text: String) -> Bool { split(text).contains("jarvis") && isPause(text) }
}
