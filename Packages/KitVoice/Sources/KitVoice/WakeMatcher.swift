import Foundation

public struct WakeMatch: Equatable, Sendable {
    /// Start of the prefix if there is one, else of the name.
    public var start: TimeInterval
    /// Probable end of the name.
    public var end: TimeInterval
    public var hasPrefix: Bool
    public var confidence: Double?
    public var command: [HeardToken]
}

/// Exact name or alias, optional prefix, only at the start of speech. No fuzzy matching.
public struct WakeMatcher: Sendable {
    public static let name = "jarvis"
    public static let prefixes: Set<String> = ["hey", "hello", "ok", "okay", "hi", "h", "4k"]
    /// Real words and names the recogniser may write for something else. They can never become aliases.
    public static let denyList: Set<String> = ["travis", "jarvik", "davis", "service", "harvest"]

    public var config: WakeConfig

    public init(config: WakeConfig = WakeConfig()) { self.config = config }

    public func isWakeWord(_ word: String) -> Bool {
        let w = Words.bare(word)
        if w == Self.name { return true }
        return !Self.denyList.contains(w) && config.aliases.contains(w)
    }

    /// The first recogniser wrote a name or word that begins like "Jarvis" but clearly is another one: Java, Jarvik, Jarwick. Real
    /// "Jarvis" is misheard as other things ("job is", "Charles", "jarring"). Only used against a wake that rests on the second ear.
    static func isLookalike(_ word: String) -> Bool {
        var w = Words.bare(word)
        if w.hasSuffix("'s") { w.removeLast(2) }
        if denyList.contains(w) || w.hasPrefix("java") || w.hasPrefix("jarvik") || w.hasPrefix("jarvic") { return true }
        return w.hasPrefix("jar") && ["ic", "ick", "ik", "ich"].contains { w.hasSuffix($0) }
    }

    static func isPrefix(_ word: String) -> Bool { prefixes.contains(Words.bare(word)) }

    /// Match a FINAL result. `previousSpeechEnd` = probable end of the last word before this result, whoever said it.
    public func match(
        _ tokens: [HeardToken], previousSpeechEnd: TimeInterval?, prefixRequired: Bool = false,
        allowed: (HeardToken) -> Bool = { _ in true }
    ) -> WakeMatch? {
        for i in tokens.indices where isWakeWord(tokens[i].text) && allowed(tokens[i]) {
            if let c = tokens[i].confidence, c < config.minWakeConfidence { continue }
            let hasPrefix = i > 0 && Self.isPrefix(tokens[i - 1].text)
            if prefixRequired && !hasPrefix { continue }
            let first = hasPrefix ? i - 1 : i
            let before = first > 0 ? Words.plausibleEnd(tokens[first - 1]) : previousSpeechEnd
            if let before, tokens[first].start - before < config.leadingSilence { continue }
            // "Jarvis, Jarvis, stop": the name said again is not part of the command.
            var last = i
            while let n = [1, 2].first(where: { last + $0 < tokens.count && isWakeWord(tokens[last + $0].text) && ($0 == 1 || Self.isPrefix(tokens[last + 1].text)) }) { last += n }
            return WakeMatch(
                start: tokens[first].start, end: Words.plausibleEnd(tokens[last]), hasPrefix: hasPrefix,
                confidence: tokens[i].confidence, command: Array(tokens[(last + 1)...]))
        }
        return nil
    }

    /// Match the words of a VOLATILE result, which has no word times: the text must begin with the name. Provisional only.
    public func volatileMatch(_ words: [String], prefixRequired: Bool = false) -> (hasPrefix: Bool, command: [String])? {
        guard let first = words.first else { return nil }
        if isWakeWord(first) { return prefixRequired ? nil : (false, Array(words.dropFirst())) }
        if Self.isPrefix(first), words.count > 1, isWakeWord(words[1]) { return (true, Array(words.dropFirst(2))) }
        return nil
    }
}
