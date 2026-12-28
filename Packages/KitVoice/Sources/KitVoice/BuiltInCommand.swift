import Foundation

/// Commands handled by rules before anything else. The WHOLE command must match: "cancel my meeting" is not "cancel".
public enum BuiltInCommand: Equatable, Sendable {
    case stop
    case handsFreeOff
    /// "Stop listening for an hour" or "until five".
    case handsFreeOffFor(ListeningPause)
    case neverMind
    case listen(rest: String)

    // The recogniser changes tense ("Jarvis, stop." came back as "Jarvis stopped.").
    private static let stops: Set<String> = [
        "stop", "stopped", "stops", "stop it", "stop talking", "stopped talking", "cancel", "cancelled", "canceled", "cancel that",
        "quiet", "be quiet", "enough", "that's enough", "thats enough",
    ]
    private static let sleeps: Set<String> = [
        "stop listening", "stopped listening", "stops listening", "go to sleep", "goes to sleep", "went to sleep",
    ]
    private static let drops: Set<String> = ["never mind", "nevermind", "never mind that", "never minded"]
    private static let listens: Set<String> = ["listen", "listened", "listening", "listen up", "listen to me"]

    /// "Cancel that": it stops a line that is being spoken. When nothing is, it means the thing that was just added or changed.
    public static func takesBack(_ command: String) -> Bool { polished(command) == ["cancel", "that"] }

    private static let around: Set<String> = ["jarvis", "hey", "hi", "oh", "ok", "okay", "no", "wait", "sorry", "please", "now", "thanks"]
    /// "Stop", "no, cancel that", "Jarvis, never mind": words about a line that is being spoken. Said with the key that ended the line they silence
    /// it and must not take back the last change.
    public static func onlySilences(_ command: String) -> Bool {
        var words = Words.split(command)
        while let l = words.last, around.contains(l) { words.removeLast() }
        while let f = words.first, around.contains(f) { words.removeFirst() }
        if Set(words) == ["stop"] || ["cancel it", "cancel this", "stop that", "stop this"].contains(words.joined(separator: " ")) { return true }
        switch match(words.joined(separator: " ")) { case .stop?, .neverMind?: return true; default: return false }
    }

    /// Of these the ones that also turn down a question: "cancel", "no, cancel that", "never mind". "Stop" is about the talk alone.
    public static func cancels(_ command: String) -> Bool {
        onlySilences(command) && !Set(Words.split(command)).isDisjoint(with: ["cancel", "cancelled", "canceled", "never", "nevermind"])
    }

    private static func polished(_ command: String) -> [String] {
        var words = Words.split(command)
        while let l = words.last, words.count > 1, l == "please" || l == "now" { words.removeLast() }
        if words.count > 1, words.first == "please" { words.removeFirst() }
        return words
    }

    public static func match(_ command: String) -> BuiltInCommand? {
        let words = polished(command)
        let s = words.joined(separator: " ")
        if sleeps.contains(s) { return .handsFreeOff }
        // A span nobody understands ("for a while") still means: stop now. The microphone must not stay open.
        if let i = words.firstIndex(where: { ["for", "until", "till", "til"].contains($0) }), sleeps.contains(words[..<i].joined(separator: " ")) {
            return ListeningPause.parse(Array(words[i...])).map(BuiltInCommand.handsFreeOffFor) ?? .handsFreeOff
        }
        if stops.contains(s) { return .stop }
        if drops.contains(s) { return .neverMind }
        if listens.contains(s) { return .listen(rest: "") }
        // "Listen, I need to ..." (with the pause the recogniser wrote as punctuation) starts dictation with the rest kept.
        let raw = command.split(whereSeparator: \.isWhitespace).map(String.init)
        if raw.count > 1, Words.bare(raw[0]) == "listen", let last = raw[0].last, ",.;:!".contains(last) {
            return .listen(rest: raw.dropFirst().joined(separator: " "))
        }
        return nil
    }

    /// "that's all" or "over" at the end of dictation. Returns how many trailing words to drop, or nil.
    /// "over" counts only as a sentence of its own, so "think it over" goes on.
    static func dictationEnd(_ tokens: [HeardToken]) -> Int? {
        let w = tokens.map { Words.bare($0.text) }
        func has(_ tail: [String]) -> Bool { w.count >= tail.count && Array(w.suffix(tail.count)) == tail }
        if has(["that's", "all"]) || has(["thats", "all"]) { return 2 }
        if has(["that", "is", "all"]) { return 3 }
        if w.last == "over" {
            guard tokens.count > 1 else { return 1 }
            if let c = tokens[tokens.count - 2].text.last, ".?!".contains(c) { return 1 }
        }
        return nil
    }
}
