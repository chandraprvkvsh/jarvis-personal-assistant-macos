import Foundation

/// Knows when Jarvis was speaking and what it said, on the capture clock. Decides by AUDIO time, because recogniser results arrive
/// up to about two seconds after the sound.
public struct EchoGuard: Sendable {
    struct Interval: Equatable, Sendable { var start: TimeInterval; var end: TimeInterval?; var words: Set<String>; var waits = false; var invites = false; var asksYes = false; var question = false; var line: [String] = []; var open = false }
    /// Word times may be this far off (the audio layer restarts the recogniser only after a larger gap).
    static let slack: TimeInterval = 0.3
    private(set) var intervals: [Interval] = []
    private static let keep: TimeInterval = 120

    public init() {}

    var count: Int { intervals.count }
    /// Also true for a line that was handed to the voice and may sound at any moment.
    public var isSpeaking: Bool { intervals.contains { $0.end == nil } }
    /// End of the most recent finished interval.
    public var lastEnd: TimeInterval? { intervals.compactMap(\.end).max() }

    /// From here on the line may sound. The report of its beginning can come after its first word was heard.
    public mutating func planned(at t: TimeInterval, text: String) { add(t, text, waits: true) }

    public mutating func began(at t: TimeInterval, text: String) {
        // The planned line keeps its earlier start.
        if let i = intervals.lastIndex(where: { $0.end == nil && $0.waits }) {
            intervals[i].waits = false; intervals[i].words.formUnion(Words.split(text))
            if intervals[i].line.isEmpty { intervals[i].line = Words.split(text) }
            intervals[i].open = intervals[i].open && Self.asksOpenly(text)
        } else { add(t, text, waits: false) }
    }

    private mutating func add(_ t: TimeInterval, _ text: String, waits: Bool) {
        let line = Words.split(text), words = Set(line)
        intervals.append(Interval(start: t, end: nil, words: words, waits: waits, invites: text.contains("?") || !words.isDisjoint(with: ["or", "say"]), asksYes: line.suffix(3) == ["yes", "or", "no"], question: text.contains("?"), line: line, open: Self.asksOpenly(text)))
        intervals.removeAll { $0.end.map { $0 < t - Self.keep } ?? false }
    }

    /// Ends every open interval: there is one speaker object, so there is one thing being said.
    public mutating func ended(at t: TimeInterval) {
        for i in intervals.indices where intervals[i].end == nil { intervals[i].end = max(t, intervals[i].start) }
    }

    /// True when a word starting at `t` lies in a speaking interval or in the tail after it.
    public func isEcho(_ t: TimeInterval, tail: TimeInterval) -> Bool {
        intervals.contains { t >= $0.start && ($0.end.map { e in t < e + tail } ?? true) }
    }

    /// True when a word seems to start before Jarvis spoke and reaches into it. The recogniser stretches the first word after a silence back
    /// over that silence, so its start proves nothing: this may be Jarvis' own first word, or the user's last one.
    func runsInto(_ token: HeardToken, slack: TimeInterval) -> Bool {
        intervals.contains { token.start < $0.start && token.end > $0.start - slack }
    }

    /// Words that approve or finish something all by themselves. "Already sent it? Say done." asks for the second kind.
    static let approving: Set<String> = ["yes", "yeah", "yep", "yup", "yea", "haan", "haanji", "hanji", "haan-ji", "han-ji"], finishing: Set<String> = ["done", "finished"]

    /// True when Jarvis said all these words in one line of the last seconds.
    func said(_ text: String, since t: TimeInterval) -> Bool {
        let words = Words.split(text)
        return !words.isEmpty && intervals.contains { i in (i.end ?? .infinity) >= t && words.allSatisfy(i.words.contains) }
    }

    func isLateEcho(_ text: String, from start: TimeInterval, within: TimeInterval) -> Bool {
        let words = Words.split(text)
        return !words.isEmpty && intervals.contains { i in
            guard let e = i.end, start >= i.start, start <= e + within, words.allSatisfy(i.words.contains) else { return false }
            return !i.invites || !i.asksYes && !(i.question ? Self.approving : Self.approving.union(Self.finishing)).isDisjoint(with: words)
        }
    }

    /// Every other word that somebody who waits for an answer may take for a yes, or for "it is done".
    private static let agreeing = approving.union(finishing).union(["haa", "han", "ji", "bilkul", "sure", "ok", "okay", "alright", "confirm", "confirmed", "approve", "approved", "completed", "correct", "exactly", "absolutely", "definitely", "certainly", "perfect", "kardo"])
    private static let agreeingPhrases = ["do it", "did it", "do that", "go ahead", "go for it", "please do", "all right", "of course", "sounds good", "that one", "that's right", "thats right", "that is right", "that's it", "that is it", "that's the one", "that is the one", "bang on", "spot on", "go on", "tell me", "handled it", "sorted it", "can go", "should go", "may go", "must go", "has to go", "kar do", "kar dijiye", "aage badho", "sahi hai", "theek hai", "thik hai"]

    /// "Delete it" answers "Shall I delete ...?" as well as a yes does. With a name behind it, it is an order of its own, and with a "no" it is none.
    private static let removing: Set<String> = ["delete", "remove", "erase", "drop", "bin", "scrap", "trash", "wipe", "discard", "dump", "clear", "rid", "take", "throw", "strike", "cross", "knock", "forget", "kill"]
    private static let pointing: Set<String> = ["it", "that", "this", "one", "please"], refusing: Set<String> = ["no", "not", "don't", "dont", "can't", "cant", "cannot", "won't", "never", "nahi", "nahin", "mat"]
    /// Without this word the rest of the sentence says the opposite. ("No, call Asha" without its "no" still says what is wanted.)
    static func negates(_ t: HeardToken) -> Bool { let w = Words.bare(t.text); return w != "no" && refusing.contains(w) }
    /// "No, that's okay", "no thanks, it's fine": the offer is turned down, and holding that back would leave the question open. A "no" in front, and
    /// behind it whole polite phrases and nothing else: "no, okay" may be a change of mind, "no, that's right" is a yes.
    private static func declines(_ said: [String]) -> Bool {
        var rest = said[...]
        while let f = rest.first, f == "no" || f == "nope" { rest.removeFirst() }
        guard rest.count < said.count, !rest.isEmpty else { return false }
        while !rest.isEmpty {
            guard let p = politePhrases.first(where: { rest.starts(with: $0) }) else { return false }
            rest.removeFirst(p.count)
        }
        return true
    }
    private static let politePhrases: [[String]] = [["thanks"], ["thank", "you"]] + [["that's"], ["thats"], ["that", "is"], ["it's"], ["it", "is"], ["i'm"], ["i", "am"]].flatMap { who in
        [["okay"], ["ok"], ["fine"], ["alright"], ["all", "right"]].map { who + $0 }
    }
    private static func agrees(_ said: [String]) -> Bool {
        if declines(said) { return false }
        // "Delete that, don't" is a no; "delete that no 5" holds a number.
        let refuses = said.first.map(refusing.contains) ?? false || !refusing.subtracting(["no"]).isDisjoint(with: said)
        // "I can't take it anymore", "I am not okay": with a "not" and without a yes it approves nothing, and it may matter.
        if !refusing.subtracting(["no"]).isDisjoint(with: said), approving.isDisjoint(with: said) { return false }
        let set = Set(said), line = " \(said.joined(separator: " ")) "
        return !agreeing.isDisjoint(with: set) || agreeingPhrases.contains { line.contains(" \($0) ") }
            || !removing.isDisjoint(with: set) && !refuses && (!pointing.isDisjoint(with: set) || said.first == "right" || said.last == "right" || ["task", "reminder", "entry", "thing"].contains { line.contains(" the \($0) ") })
    }

    /// Several words with a yes in them, soon after a line: "I delete 'Edit" came back as "yes delete it". Two misheard words are enough, so no
    /// count of common words can tell. A plain yes is left to the user, unless it follows close on words `before` it: then it ends a longer echo.
    func isLateYes(_ words: [HeardToken], before: [HeardToken], within: TimeInterval) -> Bool {
        guard let start = words.first?.start, intervals.contains(where: { i in i.end.map { start >= i.start && start <= $0 + within } ?? false }) else { return false }
        let said = Words.split(Words.join(words).replacingOccurrences(of: ",", with: " "))     // "yes,delete" may come as one word
        guard Self.agrees(said) else { return false }
        let follows = before.contains { $0.start < start && start - Words.plausibleEnd($0) < Self.slack }
        if !follows, reports(said, at: start, within: within) { return false }
        return said.count > 1 || follows
    }

    /// The questions of the evening review, and what may follow them, word for word. No yes and no "done" answers them. After any other question a report
    /// may finish a task, so it is not enough that a line begins with "what". A new wording here only means that such answers are dropped again.
    private static let openQuestions: Set<[String]> = Set(["What went well today", "What is still open, and where does it go tomorrow", "What is one thing you can let go of tonight"].map(Words.split))
    private static let howToAnswer = Words.split("Answer in your own words; say skip to move on, or stop to finish.")
    private static func asksOpenly(_ text: String) -> Bool {
        let parts = text.components(separatedBy: "?"), tail = Words.split(parts.last ?? "")
        guard parts.count == 2, tail.isEmpty || tail == howToAnswer, !text.contains("\"") else { return false }
        let sentences = parts[0].components(separatedBy: CharacterSet(charactersIn: ".!;"))
        var asked = Words.split(sentences.last ?? "")
        if asked.first == "next" { asked.removeFirst() }
        // What stands before it only tells something.
        let lead = Words.split(sentences.dropLast().joined(separator: " "))
        return openQuestions.contains(asked) && Set(lead).isDisjoint(with: ["say", "will", "i'll", "unless"]) && !agrees(lead.filter { !finishing.contains($0) })
    }
    /// Words that say nothing about what is done, pieces of a yes with them. "It is all done now" may be taken for a yes.
    private static let unnamed = finishing.union(pointing).union(removing).union(agreeingPhrases.flatMap(Words.split)).union(["the", "a", "an", "is", "are", "was", "were", "be", "been", "has", "have", "had", "got", "get", "i", "i'm", "i've", "we", "we're", "we've", "you", "he", "she", "they", "my", "our", "your", "its", "it's", "that's",
        "these", "those", "them", "all", "both", "every", "everything", "already", "now", "just", "finally", "also", "too", "so", "and", "or", "but", "then", "well", "right", "fine", "good", "great", "with", "for", "of", "to", "in", "on", "at", "as", "by", "up", "no",
        "thanks", "thank", "sir", "jarvis", "task", "tasks", "reminder", "reminders", "entry", "thing", "things", "ones", "mark", "today", "almost", "nearly", "completely", "entirely",
        "agree", "agreed", "affirmative", "proceed", "accept", "accepted", "continue",
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "hundred",
        "ho", "hoga", "hogaya", "hogayi", "gaya", "gayi", "gaye", "gya", "gyi", "hua", "hui", "hue", "hai", "hain", "he", "tha", "thi", "chuka", "chuki", "chuke", "sab", "sabhi", "sara", "saara", "poora", "pura", "puri", "kar", "karo", "kardo", "kardiya", "karliya", "kiya", "kia", "diya", "diye", "di", "do", "de", "dena",
        "liya", "liye", "li", "lo", "le", "maine", "mene", "hum", "humne", "ne", "ko", "ka", "ki", "ke", "ye", "yeh", "wo", "woh", "vo", "ab", "abhi", "bas", "toh", "bhi", "kaam", "khatam", "theek", "thik", "tik", "accha", "acha", "achha", "sahi", "bilkul", "ek", "teen", "char", "paanch"])
    private static let telling: Set<String> = ["the", "my", "our", "i", "i've", "we", "we've"]

    /// "The pricing page is finished", soon after an open question: an answer to it and not a yes. Every line whose echo may still come must be such a
    /// question; without its "finished" the sentence must agree to nothing; and it names two things or more, none of them in a word of those lines.
    /// No list of fillers is complete, so it must also be an English sentence about something ("the", "my", "I"), and hold no word of a removal.
    private func reports(_ said: [String], at start: TimeInterval, within: TimeInterval) -> Bool {
        let near = intervals.filter { ($0.end ?? .infinity) + within >= start }
        guard near.allSatisfy(\.open), !Self.agrees(said.filter { !Self.finishing.contains($0) }) else { return false }
        guard !Self.telling.isDisjoint(with: said), Self.removing.isDisjoint(with: said), said.allSatisfy({ $0.allSatisfy(\.isASCII) }) else { return false }
        let named = Set(said).subtracting(Self.unnamed).filter { $0.first?.isLetter == true }
        return named.count >= 2 && near.allSatisfy { named.isDisjoint(with: $0.words) }
    }

    /// A yes that somebody else in the room may have said: it names nothing it could be about.
    static func isBareYes(_ text: String) -> Bool {
        let said = Words.split(text.replacingOccurrences(of: ",", with: " "))
        return !approving.isDisjoint(with: said) || said.count <= 3 && agrees(said)
    }

    var speakingSince: TimeInterval? { intervals.filter { $0.end == nil }.map(\.start).min() }
    func lines(from a: TimeInterval, to b: TimeInterval) -> [[String]] {
        intervals.indices.filter { i in
            let over = min(intervals[i].end ?? .infinity, i + 1 < intervals.count ? intervals[i + 1].start : .infinity)
            return intervals[i].start < b + Self.slack && over > a - WakeSession.maxResultLag
        }.map { intervals[$0].line }
    }

    // MARK: emergencies

    private static func near(_ i: Interval, _ t: HeardToken) -> Bool { t.end > i.start - slack && (i.end.map { t.start < $0 + WakeSession.maxResultLag } ?? true) }
    /// This word was heard while a line sounded, or so close to one that it may belong to it.
    func mayHold(_ token: HeardToken) -> Bool { intervals.contains { Self.near($0, token) } }
    /// It is a word of such a line.
    func holds(_ token: HeardToken) -> Bool { let w = Words.split(token.text); return intervals.contains { i in Self.near(i, token) && w.allSatisfy(i.words.contains) } }

    /// Whether an emergency may be a line of Jarvis, with misheard words in it: "Call Amber Lance about lunch" heard as "call ambulance about lunch".
    /// An echo has the words of the line in the order of the line, and no more words than the line. `called`: said in one breath with the name, so
    /// more of it must be the line's.
    func mayHaveSaid(_ words: [HeardToken], called: Bool) -> Bool {
        intervals.contains { i in
            let heard = words.filter { Self.near(i, $0) }.flatMap { Words.split($0.text) }
            guard !heard.isEmpty else { return false }
            let same = Self.inOrder(heard, i.line), share = Double(same) / Double(heard.count)
            if !called { return same == heard.count || share >= 0.5 && heard.count <= i.line.count + 1 }
            // Words before the line are the user's, and what follows them is the line only if it begins as the line does.
            let early = words.contains { $0.end <= i.start - Self.slack } || words.dropFirst().contains { $0.start < i.start - Self.slack }
            if early, heard.first != i.line.first { return false }
            return same == heard.count || heard.count >= 4 && share >= 0.75 && heard.count <= i.line.count + 1
        }
    }
    private static func inOrder(_ a: [String], _ b: [String]) -> Int {
        var row = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var corner = 0
            for (j, y) in b.enumerated() { let up = row[j + 1]; row[j + 1] = x == y ? corner + 1 : max(up, row[j]); corner = up }
        }
        return row[b.count]
    }

    // MARK: a line that came back in other words

    /// Little words prove nothing: "it is" is in every other sentence.
    private static let little: Set<String> = ["a", "an", "the", "it", "it's", "is", "are", "was", "to", "of", "on", "in", "at", "for", "and", "or", "that", "this", "your", "you"]
    /// Beginnings of a question or an order. Somebody who says one of them wants something, also in words of the line: "Move to 10:35 pm".
    private static let asking: Set<String> = ["what", "what's", "when", "when's", "where", "where's", "who", "who's", "why", "how", "how's", "which", "is", "are", "was", "do", "does", "did", "can", "could", "will", "would", "should", "shall", "have", "has",
        "and", "also", "but", "then", "so", "please", "actually", "sorry", "instead", "i", "i'm", "i've", "i'll", "my", "we", "let's", "hey", "help",
        "remind", "add", "set", "move", "push", "postpone", "snooze", "delay", "reschedule", "change", "rename", "make", "put", "call", "text", "send", "tell", "show", "read", "list", "give", "explain", "find", "search", "look", "check", "note", "log", "write", "save", "remember",
        "schedule", "plan", "start", "finish", "complete", "mark", "tick", "repeat", "say", "go", "continue", "skip", "open", "close", "book", "track", "play", "turn", "wake", "buy", "pay", "get", "bring", "keep", "leave", "use", "try", "restore", "undo", "yaad", "kya", "kab", "kitne"]
    /// Anywhere in it, these make it the user's: a yes, a no, or an end to something.
    private static let deciding: Set<String> = approving.union(finishing).union(refusing).union(removing).union(["nope", "stop", "cancel", "quiet", "enough", "wait", "undo"])
    /// They make a sentence of it: "Gas bill is paid" after a list that names the bill. Unless the line has them too.
    private static let sentence: Set<String> = ["is", "are", "was", "were", "has", "have", "had", "isn't", "wasn't", "it", "it's", "i", "i'm", "i've", "me", "my", "we", "us", "he", "she", "they"]
    /// "10:35 p.m." and "10 35 PM" are the same words.
    private static func pieces(_ words: [String]) -> [String] {
        words.flatMap { w in w.contains(where: \.isNumber) ? w.split { ":.".contains($0) }.map(String.init) : [w.replacingOccurrences(of: ".", with: "")] }.filter { !$0.isEmpty }
    }

    func isRewordedEcho(_ text: String, from start: TimeInterval, within: TimeInterval, config: WakeConfig) -> Bool {
        let near = intervals.filter { i in i.end.map { start >= i.start && start <= $0 + within } ?? false }
        let said = Words.split(text)
        guard let first = said.first, !near.isEmpty, near.allSatisfy({ !$0.invites }), !Self.asking.contains(first), Self.deciding.isDisjoint(with: said) else { return false }
        guard Self.sentence.intersection(said).isSubset(of: near.flatMap(\.line)) else { return false }
        let heard = Self.pieces(said).filter { !Self.little.contains($0) }, line = Self.pieces(near.flatMap(\.line))
        let same = heard.filter(line.contains).count
        return same >= 2 && heard.count <= line.count + 1 && Double(same) >= config.selfTextOverlap * Double(heard.count)
    }

    /// True when most of the command is something Jarvis said in the last few seconds.
    public func isSelfText(_ command: String, now: TimeInterval, config: WakeConfig) -> Bool {
        let words = Words.split(command)
        guard words.count >= config.selfTextMinWords else { return false }
        return intervals.contains { i in
            if let e = i.end, now - e > config.selfTextWindow { return false }
            return Double(words.filter(i.words.contains).count) >= config.selfTextOverlap * Double(words.count)
        }
    }
}
