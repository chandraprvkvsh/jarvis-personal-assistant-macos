import Foundation

public enum OwnerWords {
    private static let small: Set<String> = ["the", "a", "an", "to", "my", "i", "me", "of", "for", "on", "in", "at", "and", "or", "it", "that", "this", "is", "are", "was", "be", "with", "about", "up", "out", "off", "as", "from", "by",
        "please", "jarvis", "task", "tasks", "reminder", "reminders", "list", "one", "ones", "thing", "things", "can", "you", "could", "just", "do", "did", "have", "has", "had", "need", "want", "delete", "remove", "move", "push", "mark", "done",
        "some", "any", "so", "now", "we", "our", "will", "ll", "ve", "s", "m", "d", "t", "re", "don", "get", "rid", "add", "all", "not"]
    /// The words that carry a text, without their endings: "parked" and "parking" are the same.
    public static func stems(_ s: String) -> Set<String> {
        let words = s.lowercased().folding(options: .diacriticInsensitive, locale: nil).split { !($0.isLetter || $0.isNumber) }.map(String.init)
        return Set(words.filter { !small.contains($0) }.map(stem))
    }
    private static func stem(_ w: String) -> String {
        if let r = TaskMatcher.irregular[w] { return r }
        var s = w
        for suf in ["ing", "ed", "es", "s", "e"] where s.count > suf.count + 2 && s.hasSuffix(suf) { s = String(s.dropLast(suf.count)); break }
        return s
    }

    /// Most of the words that carry `phrase` were said. At least one must be.
    public static func said(_ phrase: String, in sentences: [String], share: Double = 0.7) -> Bool {
        let want = stems(phrase), have = sentences.reduce(into: Set<String>()) { $0.formUnion(stems($1)) }
        guard !want.isEmpty else { return false }
        return Double(want.intersection(have).count) / Double(want.count) >= share
    }
    /// The words of `phrase` that were said; nil when none was.
    public static func common(_ phrase: String, in sentences: [String]) -> String? {
        let have = sentences.reduce(into: Set<String>()) { $0.formUnion(stems($1)) }
        let w = phrase.split { !($0.isLetter || $0.isNumber) }.map(String.init).filter { !stems($0).isDisjoint(with: have) }
        return w.isEmpty ? nil : w.joined(separator: " ")
    }
    /// Hindi time words in English, for the resolver, which reads only that: "kal subah 9 baje" is "tomorrow morning at 9".
    public static func english(_ time: String) -> String {
        [(#"\b(?:som|somm)[vw]a+r\b"#, "monday"), (#"\bmangal(?:[vw]a+r)?\b"#, "tuesday"), (#"\bbudh(?:[vw]a+r)?\b"#, "wednesday"), (#"\b(?:guru|brihaspati|veer|bir)[vw]a+r\b"#, "thursday"), (#"\bshukra?(?:[vw]a+r)?\b"#, "friday"),
         (#"\bshani(?:[vw]a+r|char)?\b"#, "saturday"), (#"\b(?:ravi|it)[vw]a+r\b"#, "sunday"), (#"\bagle (?=\w+day)"#, "next "),
         (#"\b(\d{1,2}(?::\d\d)?) baje\b"#, "at $1"), (#"\b(\d+) ghant[ae](?: (?:mein|me|baad))?\b"#, "in $1 hours"), (#"\b(\d+) minute? (?:mein|me|baad)\b"#, "in $1 minutes"),
         (#"\bkal\b"#, "tomorrow"), (#"\bparson?\b"#, "in 2 days"), (#"\baaj\b"#, "today"), (#"\bsubah\b"#, "morning"), (#"\bdopahar\b"#, "afternoon"), (#"\bsha{1,2}m\b"#, "evening"), (#"\bhalf (?=(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b(?! (?:hours?|minutes?|days?|weeks?|months?|percent)))"#, "half past "), (#"\braat\b"#, "night"),
         (#"^(.+) tak$"#, "by $1"), (#" ko\b"#, "")].reduce(HindiNumbers.lengths(time)) { $0.replacingOccurrences(of: $1.0, with: $1.1, options: [.regularExpression, .caseInsensitive]) }
    }
    /// Every word of a time was said, by one of the sentences.
    public static func timeSaid(_ time: String, in sentences: [String]) -> Bool {
        // Word for word in the sentence. The rewriting below may read "ten to six" with its neighbours and without them differently.
        let plain = { (s: String) in " " + s.lowercased().split { !($0.isLetter || $0.isNumber || $0 == ":") }.joined(separator: " ") + " " }
        if plain(time).count > 4, plain(time).contains(where: \.isNumber) || Pipeline.normTokens(time).count > 1, sentences.contains(where: { plain($0).contains(plain(time)) }) { return true }
        let fillers: Set<String> = ["at", "by", "on", "the", "in", "a", "an", "of", "for", "to", "until", "till", "from", "before"]
        let want = Pipeline.normTokens(time).subtracting(fillers)
        if !want.isEmpty && sentences.contains(where: { want.isSubset(of: Pipeline.normTokens($0)) }) { return true }
        // "Tomorrow at 10", of "for tomorrow: the samples at 10 in the morning": the words as they stand, read by nobody.
        let own = { (s: String) in Set(plain(s).split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ":")) }) }, bare = own(time).subtracting(fillers)
        return !bare.isEmpty && sentences.contains { bare.isSubset(of: own($0)) }
    }
    /// The half of the day that stands behind the last word of these time words in the sentence: "tomorrow at 4" of "... at 4 in the afternoon".
    public static func half(after time: String, in sentence: String) -> String? {
        guard let last = time.split(separator: " ").last, let n = try? NSRegularExpression(pattern: #"\b"# + NSRegularExpression.escapedPattern(for: String(last)) + #"(?: o'?clock)? ?((?:in the |this |early )?(?:morning|afternoon|evening)|at night|[ap]\.?m\b)"#, options: [.caseInsensitive]) else { return nil }
        let all = n.matches(in: sentence, range: NSRange(sentence.startIndex..., in: sentence))
        guard all.count == 1, let r = Range(all[0].range(at: 1), in: sentence) else { return nil }
        return String(sentence[r])
    }
    private static let days: Set<String> = ["today", "tonight", "tomorrow", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]
    private static let clock = try! NSRegularExpression(pattern: #"\bat \w"#), number = try! NSRegularExpression(pattern: #"\b(?:\d+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b"#)
    /// The fuller time words of the sentence when the model kept only a part ("tomorrow" for "tomorrow at 3").
    public static func fuller(_ time: String, in sentence: String, resolver: TimeResolver) -> String {
        guard let all = resolver.extract(from: sentence).whenText else { return time }
        let a = Pipeline.normTokens(all), b = Pipeline.normTokens(time)
        // "Not tomorrow, he is coming Friday": two days are two different times, and the model picked one.
        guard a.filter({ days.contains($0) }).count < 2 else { return time }
        // "Send Devika one tonight at 8": what stands before a full clock time and is a number is no part of it.
        let l = all.lowercased(), own = time.lowercased()
        if clock.firstMatch(in: own, range: NSRange(own.startIndex..., in: own)) != nil, l.hasSuffix(own), number.firstMatch(in: l, range: NSRange(l.startIndex..<l.index(l.endIndex, offsetBy: -own.count), in: l)) != nil { return time }
        return b.isStrictSubset(of: a) ? all : time
    }

    /// The sentence names one of these titles.
    public static func pointsAtTask(_ sentence: String, _ titles: [String]) -> Bool { let said = stems(sentence); return titles.contains { !stems($0).isDisjoint(with: said) } }

    public enum Evidence: Equatable, Sendable {
        /// The user's words name this title, and no other title as well.
        case named
        /// They name these other titles at least as well.
        case tie([Int])
        /// They point ("it", "the second one", "all of them").
        case points
        case none
    }
    private static let pointing = try! NSRegularExpression(pattern: #"\b(?:it|that|this|them|those|these|both|first|second|third|fourth|fifth|last|one|ones|other|others|all|every|everything|overdue|late|rest|two|three|today|tomorrow)\b"#, options: [.caseInsensitive])
    /// How well `sentence` names `title`, next to the `others`.
    public static func evidence(_ sentence: String, title: String, others: [String]) -> Evidence {
        let said = stems(sentence), hits = stems(title).intersection(said)
        if hits.isEmpty { return pointing.firstMatch(in: sentence, range: NSRange(sentence.startIndex..., in: sentence)) != nil ? .points : .none }
        let same = others.indices.filter { stems(others[$0]).intersection(said).isSuperset(of: hits) }
        return same.isEmpty ? .named : .tie(same)
    }
}
