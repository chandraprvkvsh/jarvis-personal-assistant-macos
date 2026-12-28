import Foundation

/// "Stop", "stop talking", "be quiet", "enough", said while Jarvis talks. All it can do is end the talking, so a wrong hit costs a cut line and nothing
/// else. The microphone hears Jarvis as well: a word that its own line holds, or one that sounds like it, counts only with the name in front, which
/// Jarvis never says.
enum SpokenStop {
    private static let phrases: [[String]] = [
        ["stop"], ["stop", "talking"], ["stop", "speaking"], ["stop", "it"], ["be", "quiet"], ["quiet"], ["enough"], ["shut", "up"],
    ]
    /// In front of the word they say something else ("don't stop", "not enough"), unless they are Jarvis' own words.
    private static let turning: Set<String> = ["don't", "dont", "not", "never", "can't", "cant", "cannot", "won't", "didn't", "to", "without", "non"]
    /// Written for each other, though they differ in more than a letter.
    private static let alike: [String: Set<String>] = ["stop": ["stock", "drop", "start"], "quiet": ["quite"], "enough": ["rough"]]

    /// How many times it was said. `lines`: what Jarvis said around that time.
    static func count(_ words: [String], lines: [[String]], isName: (String) -> Bool) -> Int {
        var n = 0, i = 0
        while i < words.count {
            let here = phrases.filter { words[i...].starts(with: $0) }.sorted { $0.count > $1.count }
            let named = i > 0 && isName(words[i - 1])
            let turned = i > 0 && turning.contains(words[i - 1]) && !lines.contains { $0.contains(words[i - 1]) }
            if !turned, let p = here.first(where: { p in named || !lines.contains { holds($0, p) } }) { n += 1; i += p.count } else { i += 1 }
        }
        return n
    }

    private static func holds(_ line: [String], _ phrase: [String]) -> Bool {
        guard line.count >= phrase.count else { return false }
        return (0...(line.count - phrase.count)).contains { at in zip(line[at...], phrase).allSatisfy(sounds) }
    }
    /// The same word, another form of it, or one letter away.
    private static func sounds(_ a: String, like b: String) -> Bool {
        if a == b || alike[b]?.contains(a) == true || b.count > 3 && a.hasPrefix(b) { return true }
        guard b.count > 2 else { return false }
        let x = Array(a), y = Array(b)
        guard abs(x.count - y.count) <= 1 else { return false }
        let front = zip(x, y).prefix { $0 == $1 }.count, back = zip(x.reversed(), y.reversed()).prefix { $0 == $1 }.count
        return front + back >= max(x.count, y.count) - 1
    }
}
