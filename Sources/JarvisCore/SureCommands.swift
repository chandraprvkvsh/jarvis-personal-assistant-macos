import Foundation

/// What a recogniser that expects English makes of Hindi clock times ("call gyara budge" is "kal gyarah baje"). Only words next to a Hindi
/// number and its "baje" are touched, so an English sentence is never changed.
public enum HeardHindi {
    private static let number = "(?:ek|do|teen|cha+r|pa+n?ch|chh?eh?|chhah|saat|satt|sath|aath|aat|nau|nou|das|dus|gy?a+r[ae]?h?a?|ba+r[ae]h?|\\d{1,2}(?::\\d\\d)?)"
    private static let baje = "(?:baje|bajey|bajay|bajeh|budge|budget|badge|bhaje|bajji|buddy)"
    private static let time = "(?:(?:sawa|sava|saadhe|sadhe|saade|sade|paune|pone) )?" + number + " " + baje + "|(?:dedh|ded|dhai|dhaai|adhai) " + baje
    private static func sub(_ s: String, _ p: String, _ to: String) -> String { s.replacingOccurrences(of: p, with: to, options: [.regularExpression, .caseInsensitive]) }

    /// nil: there is nothing to repair.
    public static func repair(_ raw: String) -> String? {
        guard raw.range(of: "\\b(?:" + time + ")\\b", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        // "Do budget planning" and "10 budget items" are English: "budget" is "baje" only next to a Hindi day, or in a sentence with other Hindi.
        let hindi = raw.range(of: "\\b(?:kal|aaj|parso|subah|shaam|dopahar|raat|saath|sath|ke|ko|hai|hain|gyara|gyaara|gyarah|dedh|dhai|sawa|saadhe|paune|baje|bajey|bajay|bajeh)\\b|^(?:call|cal|cull|kall) (?:" + time + ")\\b", options: [.regularExpression, .caseInsensitive]) != nil
        guard hindi else { return nil }
        var t = sub(raw, "\\b(" + number + "|dedh|ded|dhai|dhaai|adhai) " + baje + "\\b", "$1 baje")
        t = sub(t, "\\bsath baje\\b", "saat baje")
        t = sub(t, "(?<!\\b(?:wala|wali|wale|waala|phone|video|the|a|my|this|that|ko|se) )\\b(?:call|cal|cull|kall) (?=(?:subah |shaam |raat |dopahar )?(?:" + time + ")\\b)", "kal ")
        t = sub(t, #"\b(?:k|kay|ke|key) (?:sath|saath|saat)\b"#, "ke saath")
        return t == raw ? nil : t
    }
}

/// A change of one reminder the rules can carry out for certain: every word of its name is in exactly one open title, and the time is
/// readable. One doubtful part and nothing is returned, so the sentence goes on whole. Deletions are never here: they need their own question.
public struct SureCommands {
    public enum Step: Equatable, Sendable { case done(TaskItem), move(TaskItem, String) }
    let parser: FallbackParser, open: [TaskItem], now: Date
    public init(open: [TaskItem], now: Date, timeZone: TimeZone) { parser = FallbackParser(resolver: TimeResolver(timeZone: timeZone)); self.open = open; self.now = now }

    private static let retracts = FallbackParser.rx(#"\b(?:no|not|don'?t|wait|actually|never ?mind|scratch|forget|sorry|instead|except|if|unless|when|because|but|maybe|should|and|then|nahi|nahin|mat|aur)\b|[,;.] "#)
    private static let doneWith = FallbackParser.rx(#"^(?:i(?:'m| am) )?(?:all )?(?:done|finished) with (.+)$"#), marked = FallbackParser.rx(#"^(?:mark|check off|tick off|cross off) (.+?)(?: (?:as )?(?:done|complete|completed|finished))?$|^(?:mark )?(.+?) (?:is|are) (?:done|finished|complete|completed)$"#)

    public func read(_ raw: String) -> Step? {
        let t = parser.normalise(raw)
        guard raw.count <= 160, !raw.trimmingCharacters(in: .whitespaces).hasSuffix("?"), !FallbackParser.hit(Self.retracts, t) else { return nil }
        func g(_ r: NSRegularExpression) -> String? {
            guard let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
            return (1..<m.numberOfRanges).first { m.range(at: $0).location != NSNotFound }.map { (t as NSString).substring(with: m.range(at: $0)).trimmed }
        }
        if let m = FallbackParser.reschedule.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) {
            let when = (t as NSString).substring(with: m.range(at: 2)), name = (t as NSString).substring(with: m.range(at: 1)), ex = parser.resolver.extract(from: when)
            guard let task = named(name), task.recurrence == nil, ex.whenText != nil, ex.rest.isEmpty || ex.rest == when, parser.resolver.resolve(when, now: now) != nil else { return nil }
            return .move(task, when)
        }
        if let what = g(Self.doneWith) ?? g(Self.marked), let task = named(what), task.recurrence == nil { return .done(task) }
        return nil
    }

    private static let hindiIt = FallbackParser.rx(#"^move the (?:that|this) one to (.+)$|^move (?:that|this) one to (.+)$"#)
    /// "Aur usko das baje kar do": the time to which what was just talked about moves. English is read by `Correction`.
    public func movesPointed(_ raw: String) -> String? {
        let t = parser.normalise(raw)
        guard raw.count <= 80, !raw.trimmingCharacters(in: .whitespaces).hasSuffix("?"), let m = Self.hindiIt.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        return (1...2).first { m.range(at: $0).location != NSNotFound }.map { (t as NSString).substring(with: m.range(at: $0)).trimmed }
    }

    public struct NewReminder: Equatable, Sendable { public var title: String, due: Date, dueText: String, by: Bool }
    private static let asksReminder = FallbackParser.rx(#"^(?:remind me (?:to|about)|(?:set|add|create|make) (?:me )?a reminder (?:to|for|about)) (.+)$"#)
    /// Words that point back, hedge, repeat or tie the time to something else. With one of them the sentence needs the conversation.
    private static let doubtful = FallbackParser.rx(#"\b(?:it|its|that|this|these|those|them|they|him|her|he|she|there|again|same|one|ones|thing|stuff|usual|before|after|until|till|while|whenever|whatever|something|someone|every|each|daily|weekly|monthly|or|also|to you|follow(?:ing)?[- ]?up|check(?:ing)?[- ]in|chase|nudge|circle back|get back|catch up|timer|alarm|wake)\b|[,;:.?!\x{2026}\x{2013}\x{2014}\d]"#)
    private static let timeLeft = FallbackParser.rx(#"\b(?:half|quarter|past|o'?clock|am|pm|morning|afternoon|evening|night|noon|midnight|today|tomorrow|day|days|week|weeks|month|months|hour|hours|minutes?|early|late|later|soon|sometime|baje|subah|shaam|raat|kal|parso|aaj)\b"#)
    /// "Remind me to email Asha at five": one thing in plain words, one time that is read for certain, and nothing like it on the list.
    public func reminder(_ raw: String) -> NewReminder? {
        let t = parser.normalise(raw)
        guard raw.count <= 120, !raw.trimmingCharacters(in: .whitespaces).hasSuffix("?"), !FallbackParser.hit(Self.retracts, t), TakenBack.times(in: raw) == raw, let m = Self.asksReminder.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { return nil }
        let intents = parser.parse(raw, now: now)
        guard intents.count == 1, let i = intents.first, i.op == .add, i.recurrence == nil, (i.priority ?? 1) == 1, let title = i.title, let when = i.when?.text, let r = parser.resolver.resolve(when, now: now, kind: i.when?.kind ?? .at, in: t), r.date > now else { return nil }
        let body = (t as NSString).substring(with: m.range(at: 1)).lowercased(), l = title.lowercased(), n = title.split(separator: " ").count
        // The time stands at the end or the beginning, so the title is what was said, in one piece.
        guard (2...10).contains(n), body.contains(l), !FallbackParser.hit(Self.doubtful, l), !FallbackParser.hit(Self.timeLeft, l), parser.resolver.extract(from: title).whenText == nil,
              !FallbackParser.hit(FallbackParser.rx(#"\b(?:whenever|or|every|each|sometime|around|about|before|after)\b"#), when) else { return nil }
        let words = Set(TaskMatcher.tokens(title))
        guard !words.isEmpty, !open.contains(where: { o in let have = Set(TaskMatcher.tokens(o.title)); return words.isSubset(of: have) || TaskMatcher.score(query: title, title: o.title) >= 0.5 }) else { return nil }
        return NewReminder(title: title, due: r.date, dueText: when, by: i.when?.kind == .by)
    }

    /// The one open task whose title has all these words.
    public func named(_ words: String) -> TaskItem? {
        let want = Set(TaskMatcher.tokens(words))
        guard !want.isEmpty else { return nil }
        let hits = open.filter { want.isSubset(of: TaskMatcher.tokens($0.title)) }
        return hits.count == 1 ? hits[0] : nil
    }
}

extension TimeResolver {
    /// "an hour and a half", "dedh ghante", "do din", in seconds.
    public static func seconds(ofLength s: String) -> Double? {
        let l = s.lowercased().trimmed
        if let x = TimeWords.length(l) { return x.months > 0 ? nil : x.seconds + Double(x.days) * 86400 }
        let t = TimeWords(l + " baad").text
        guard let r = t.range(of: #"^in \d+ (?:seconds|days)$"#, options: .regularExpression), let n = Double(t[r].split(separator: " ")[1]) else { return nil }
        return t.hasSuffix("days") ? n * 86400 : n
    }
}

extension Pipeline {
    /// The one task that was talked about last, and when: what "it" means. nil after a list of several.
    public func pointed() -> (id: UUID, at: Date)? {
        guard let f = focus, f.ids.count == 1, clock.now().timeIntervalSince(f.at) <= Self.focusWindow else { return nil }
        return (f.ids[0], f.at)
    }
    public func point(at id: UUID) { focus = Focus(ids: [id], at: clock.now(), turn: -2) }
    /// "The bank and the staging ones", "the first two": which of these an answer names. nil when it is not clear.
    public func choose(_ words: String, from tasks: [TaskItem]) -> [TaskItem]? { chosen(words, from: tasks, now: clock.now()) }

    /// A name that fits no title but sounds almost like a word of one ("bang" for "bank"). Only ever offered as a question.
    static func soundsLike(_ words: String, _ open: [TaskItem]) -> [TaskItem] {
        let want = TaskMatcher.tokens(words).filter { $0.count >= 4 }
        guard !want.isEmpty else { return [] }
        return open.filter { t in let have = TaskMatcher.tokens(t.title); return want.allSatisfy { w in have.contains { $0 == w || $0.count >= 4 && distance(w, $0) <= (w.count >= 7 ? 2 : 1) } } }
    }
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b); var row = Array(0...b.count)
        for i in a.indices { var last = row[0]; row[0] = i + 1; for j in b.indices { let up = row[j + 1]; row[j + 1] = min(up + 1, row[j] + 1, last + (a[i] == b[j] ? 0 : 1)); last = up } }
        return row[b.count]
    }
}
