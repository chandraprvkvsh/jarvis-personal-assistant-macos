import Foundation

public struct ResolvedTime: Equatable, Sendable {
    public var date: Date
    public var explicitTime: Bool      // false when the time of day was a default (09:00 or 17:00)
}

/// Turns phrases such as "at 5", "tomorrow morning", "by friday" or "in 20 minutes" into an instant.
/// Pure: depends only on the text, the supplied `now` and the time zone.
public struct TimeResolver: Sendable {
    public let calendar: Calendar

    public init(timeZone: TimeZone) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        c.firstWeekday = 2
        calendar = c
    }

    // MARK: patterns

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let prep = #"(?:\b(?:at|by|before|around|on|for|until|till)\s+)?"#
    private static let monthNames = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"
    private static let dayNames = "mon(?:day)?|tue(?:s(?:day)?)?|wed(?:nesday)?|thu(?:r(?:s(?:day)?)?)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?"
    private static let amount = #"\d+(?:\.\d+)?|a couple of|a few|half an?|an?|one|two|three|four|five|six|seven|eight|nine|ten|fifteen|twenty|thirty|forty|forty five"#

    static let relative = rx(prep + #"\bin\s+("# + amount + #")\s*(sec(?:ond)?s?|min(?:ute)?s?|hours?|hrs?|days?|weeks?|months?)\b"#)
    /// "30 minutes before", "the day after": written by `TimeWords`.
    static let offset = rx(#"\b(minus|plus) (\d+) (seconds|days)\b"#)
    static let unreadable = rx(prep + "\\b" + TimeWords.unreadable + "\\b")
    static let firstThing = rx(#"\bfirst thing(?: in)?\b"#)
    static let dayAfterTomorrow = rx(prep + #"\b(?:the )?day after tomorrow\b"#)
    static let tomorrow = rx(prep + #"\b(?:tomorrow|tmrw|tmr)\b"#)
    static let tonight = rx(prep + #"\btonight\b"#)
    static let today = rx(prep + #"\btoday\b"#)
    static let weekend = rx(prep + #"\b(?:(?:this|the) )?weekend\b"#)
    static let endOfNext = rx(prep + #"\b(?:the )?end of next (week|month)\b"#)
    static let endOfMonth = rx(prep + #"\b(?:the )?(?:end of (?:the |this )?month|month end|eom)\b"#)
    static let endOfDay = rx(prep + #"\b(?:(?:the )?end of (?:the )?day|eod|close of business|cob)\b"#)
    static let endOfWeek = rx(prep + #"\b(?:(?:the )?end of (?:the )?week|eow)\b"#)
    static let nextWeek = rx(prep + #"\bnext week\b"#)
    static let nextMonth = rx(prep + #"\bnext month\b"#)
    /// "Monday's report" is named after the day, not due on it. "Friday's fine" still means Friday.
    private static let notPossessive = #"(?!'s\b(?!\W+(?:fine|good|ok|okay|works|better)\b))"#
    /// "Last Friday" is over: it is not the coming one.
    static let weekday = rx(prep + #"\b(?:(next|this|coming)\s+)?(?<!\blast )(?<!\bprevious )("# + dayNames + #")\b"# + notPossessive)
    static let weekdayWord = "\\b(?:mon|tues|wednes|thurs|fri|satur|sun)day\\b" + notPossessive
    static let monthDay = rx(prep + #"\b("# + monthNames + #")\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b(?!:)(?:,?\s+(20\d\d)\b)?"#)
    static let dayMonth = rx(prep + #"\b(?:the\s+)?(\d{1,2})(?:st|nd|rd|th)?\s+(?:of\s+)?("# + monthNames + #")\b(?:,?\s+(20\d\d)\b)?"#)
    static let dayOfMonth = rx(#"(?:\b(?:at|by|before|around|on|for|until|till)\s+(?:the\s+)?|\bthe\s+)(\d{1,2})(?:st|nd|rd|th)\b(?!\s+(?:of\s+)?(?:"# + monthNames + #"))(?!\s+(?:floor|draft|block|phase|round|gate|street|cross|main|quarter|item|page|chapter)\b)"#)
    static let period = rx(#"\b(?<!\bgood )(?:(?:in|by) the |at |by |this |tomorrow )?(morning|afternoon|evening|night)\b"#)
    /// "the 5 pm meeting", "buy night cream": words of the task, not its time, when the sentence has another time or none of its own.
    static let namedTime = rx(#"\b(?:the|my|our|a|an|his|her|their) (\d{1,2}(?::\d\d)?(?: ?[ap]m)?|noon) (?=(?!(?:to|on|at|in|and|or|tomorrow|today|tonight|every|for|by|sharp)\b)[a-z])"#)
    static let namedPeriod = rx(#"\b(?:(?<!in )(?<!by )the|a|an|my|our|buy|book|order|pack|get|wear) (morning|afternoon|evening|night|weekend) (?=(?!(?:to|on|at|in|and|or|tomorrow|today|every|for|by|before|after|around)\b)[a-z])"#)
    static let ticketTime = rx(#"\b(?:a|an) (\d{1,2}(?::\d\d)?(?: ?[ap]m)?) (?=(?!(?:to|on|at|in|and|or|tomorrow|today|tonight|every|for|by|sharp)\b)[a-z])"#)
    static let namedDate = rx(#"(?<!\bon )(?<!\bby )(?<!\bbefore )(?<!\buntil )(?<!\btill )\b(?:the|a|my|our) (\d{1,2}(?:st|nd|rd|th)) (?=(?!(?:to|on|at|in|and|or|of|every|for|by|before|morning|afternoon|evening|night|next|"# + monthNames + #")\b)[a-z])"#)
    static let anyClock = rx(#"\b\d{1,2}:\d\d\b|\b\d{1,2} ?[ap]m\b|\b(?:at|by|before|around|until|till) (?:\d{1,2}|"# + hourWordsAlt + #")\b|\b(?:noon|midnight)\b|\bin \d+ \w+"#)
    static let noon = rx(prep + #"\b(noon|midday)\b"#)
    static let midnight = rx(prep + #"\bmidnight\b"#)
    static let clock = rx(prep + #"(?<!\d)(\d{1,2}):(\d{2})\s*(am|pm)?\b"#)
    static let hourWordsAlt = "one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve"
    static let ampm = rx(prep + #"\b(\d{1,2}|"# + hourWordsAlt + #")\s*(am|pm)\b"#)
    static let bareHour = rx(#"\b(at|by|before|around|until|till|@)\s*(\d{1,2}|"# + hourWordsAlt + #")\b(?!\s*(?:min|hour|hr|day|week|month|sec|people|percent|%|:|\.\d))"#)
    static let leftover = rx(#"\b(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*\b"# + notPossessive + #"|\b(?:jan|feb|mar|apr|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b|\bmay\s+\d|\b\d{1,2}(?:st|nd|rd|th)\b|\b(?:week|month|weekend|year)\b|\bnext\b|\bcoming\b"#)
    static let spokenClock = rx(prep + #"\b(?:half|quarter) (?:past|to) (?:\d{1,2}|"# + hourWordsAlt + #")\b"#)

    // MARK: extraction

    public struct Extraction: Equatable, Sendable {
        public var rest: String
        public var whenText: String?
        public var kind: DeadlineKind
    }

    public func extract(from utterance: String) -> Extraction {
        let words = TimeWords(utterance)
        var working = words.text
        // What belongs to the task is covered up while the time is looked for.
        var covered: [String] = []
        func cover(_ p: NSRegularExpression, if ok: (String) -> Bool) {
            guard let m = p.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)), let r = Range(m.range(at: 1), in: working) else { return }
            guard ok(working.replacingCharacters(in: r, with: " ")) else { return }
            covered.append(String(working[r])); working.replaceSubrange(r, with: "\u{E000}\(Self.mark(covered.count - 1))\u{E001}")
        }
        cover(Self.namedPeriod) { _ in true }
        cover(Self.ticketTime) { _ in true }
        cover(Self.namedDate) { _ in true }
        cover(Self.namedTime) { Self.anyClock.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil && !$0.contains("minus ") && !$0.contains("plus ") }
        func open(_ s: String) -> String { covered.indices.reduce(words.raw(s)) { $0.replacingOccurrences(of: "\u{E000}\(Self.mark($1))\u{E001}", with: words.raw(covered[$1])) } }

        var pieces: [(Int, String)] = []
        var kind = DeadlineKind.at
        let patterns: [NSRegularExpression] = [Self.unreadable, Self.offset, Self.relative, Self.dayAfterTomorrow, Self.tomorrow, Self.tonight, Self.today,
            Self.endOfNext, Self.endOfDay, Self.endOfWeek, Self.endOfMonth, Self.nextWeek, Self.nextMonth, Self.weekend, Self.monthDay, Self.dayMonth, Self.dayOfMonth,
            Self.weekday, Self.noon, Self.midnight, Self.spokenClock, Self.clock, Self.ampm, Self.period, Self.bareHour]
        for p in patterns {
            while let m = p.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)),
                  let r = Range(m.range, in: working) {
                // A weekday word alone must be a real phrase: "sat" or "sun" without a preposition is usually a verb or noun.
                let piece = String(working[r])
                if p === Self.weekday, !Self.looksLikeDay(piece) { break }
                let lower = piece.lowercased()
                if lower.hasPrefix("by ") || lower.hasPrefix("before ") || lower.contains("end of") || lower.contains("eod") || lower.contains("cob") { kind = .by }
                pieces.append((m.range.location, piece.trimmingCharacters(in: .whitespaces)))
                // As long as before, so that the places of all pieces can be compared.
                working.replaceSubrange(r, with: String(repeating: " ", count: m.range.length))
            }
        }
        guard !pieces.isEmpty else { return Extraction(rest: utterance, whenText: nil, kind: .at) }
        if let m = Self.firstThing.firstMatch(in: working, range: NSRange(working.startIndex..., in: working)), let r = Range(m.range, in: working) { working.replaceSubrange(r, with: " ") }
        let rest = Self.tidy(open(working))
        let when = pieces.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: " ")
        return Extraction(rest: rest, whenText: open(when), kind: kind)
    }
    /// Letters, because digits would be read as a time.
    private static func mark(_ i: Int) -> String { String(repeating: "x", count: i + 1) }

    static func looksLikeDay(_ s: String) -> Bool {
        let l = s.lowercased()
        if l.range(of: #"monday|tuesday|wednesday|thursday|friday|saturday|sunday"#, options: .regularExpression) != nil { return true }
        return l.range(of: #"^(on|by|before|next|this|coming|until|till)\b"#, options: .regularExpression) != nil
    }

    static func tidy(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-"))
        // dangling prepositions left behind by the cut
        while let r = t.range(of: #"\s+(at|by|on|in|before|around|for|until|till|and|then|to)$"#, options: [.regularExpression, .caseInsensitive]) {
            t.removeSubrange(r)
        }
        if let r = t.range(of: #"^(at|by|on|in|before|around|for|until|till)\s+"#, options: [.regularExpression, .caseInsensitive]) { t.removeSubrange(r) }
        return t.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:-"))
    }

    // MARK: resolution

    /// The half of the day that the rest of the sentence speaks of. "At 6 tomorrow" is six in the evening; "wake me up at 6 tomorrow" is not.
    enum Half { case morning, evening }
    private static let wakes = rx(#"\b(?:wake|woken|get (?:me|us) up|breakfast|sunrise|utha(?:na|o)?|uth(?:na)?|jaga(?:na|o)?|(?:my|the|a) morning (?!at|to|on)[a-z]+)\b"#), dines = rx(#"\b(?:dinner|supper|sunset|(?:my|the|an) evening (?!at|to|on)[a-z]+)\b"#)
    private static let greeted = rx(#"^\W*(?:(?:hey|hi|hello|ok|okay|so|well|um+|uh+|jarvis|sir)\b[ ,.!]*)*good (?:morning|afternoon|evening|night)\b"#)
    private static let bareAlarm = rx(#"^(?:(?:hey|ok|okay|jarvis|please|can|could|you|set|put|make|create|add|an?|the|my|me|new|alarm|clock|for|on|up|laga|lagao|do|ka|kar|karo|ko)[ ,.!?]*)*$"#)
    private static func hit(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    func half(of sentence: String) -> Half? {
        if Self.hit(Self.wakes, sentence) { return .morning }
        if Self.hit(Self.dines, sentence) { return .evening }
        // "Wish mum good morning at 7" is done in the morning. A greeting to Jarvis in front says nothing about the hour.
        let told = Self.greeted.stringByReplacingMatches(in: sentence, range: NSRange(sentence.startIndex..., in: sentence), withTemplate: "").lowercased()
        if told.range(of: #"\bgood morning\b"#, options: .regularExpression) != nil { return .morning }
        if told.range(of: #"\bgood (?:evening|night)\b"#, options: .regularExpression) != nil { return .evening }
        // An alarm for nothing in particular wakes somebody; "an alarm for 5 to pick up the kids" does not.
        if sentence.range(of: #"\balarm\b"#, options: [.regularExpression, .caseInsensitive]) != nil, Self.hit(Self.bareAlarm, extract(from: sentence).rest) { return .morning }
        return nil
    }
    private static let bareRest = rx(#"^\W*(?:(?:for|at|by|on|around|about|the|in|this|morning|afternoon|evening|night)\s+)*(\d{1,2}|"# + hourWordsAlt + #")(?:\s+(?:in\s+the\s+|at\s+)?(?:morning|afternoon|evening|night))?\W*$"#)
    private static let isTimer = rx(#"\btimer\b"#)

    /// `sentence`: what the words were taken from, when there is more of it.
    public func resolve(_ raw: String, now: Date, kind: DeadlineKind = .at, in sentence: String? = nil) -> ResolvedTime? {
        // "10 minutes" is a time only for a timer.
        if let sentence, Self.hit(Self.isTimer, sentence), let l = TimeWords.length(raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"^(?:(?:on|for|of) )+| ka$"#, with: "", options: [.regularExpression, .caseInsensitive])), let p = l.plain {
            return resolve("in " + p, now: now, kind: kind)
        }
        let plain = TimeWords(raw).text.lowercased().replacingOccurrences(of: #"\.(?!\d)|(?<!\d)\."#, with: "", options: .regularExpression)
        var s = " " + Self.spokenToDigits(plain) + " "
        if Self.hit(Self.unreadable, s) { return nil }

        var shift: (seconds: Double, days: Int)?
        if let m = Self.offset.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range, in: s) {
            let ns = s as NSString, n = (ns.substring(with: m.range(at: 1)) == "minus" ? -1 : 1) * (Int(ns.substring(with: m.range(at: 2))) ?? 0)
            shift = ns.substring(with: m.range(at: 3)) == "days" ? (0, n) : (Double(n), 0)
            s.replaceSubrange(r, with: " ")
        }
        if let shift {
            // "The day before Friday" is counted from Friday, also when that leaves today.
            guard let base = resolve(s, now: now, kind: kind, in: sentence), let d = calendar.date(byAdding: .day, value: shift.days, to: base.date) else { return nil }
            return ResolvedTime(date: d.addingTimeInterval(shift.seconds), explicitTime: base.explicitTime)
        }

        let today = calendar.startOfDay(for: now)
        var day: Date? = nil
        /// "In 3 days" without an hour: the same time of day as now.
        var sameHour: Date?
        if let m = Self.relative.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range, in: s) {
            let amountS = (s as NSString).substring(with: m.range(at: 1)).lowercased()
            let unitS = (s as NSString).substring(with: m.range(at: 2)).lowercased()
            guard let n = Self.amountValue(amountS) else { return nil }
            if unitS.hasPrefix("d") || unitS.hasPrefix("w") || unitS.hasPrefix("mo"), n == n.rounded(), n >= 1 {
                // Calendar days keep the wall-clock time across a daylight-saving change.
                guard let d = unitS.hasPrefix("mo") ? calendar.date(byAdding: .month, value: Int(n), to: now) : calendar.date(byAdding: .day, value: Int(n) * (unitS.hasPrefix("w") ? 7 : 1), to: now) else { return nil }
                sameHour = d; day = calendar.startOfDay(for: d); s.replaceSubrange(r, with: " ")
            } else {
                let secs: Double = unitS.hasPrefix("s") ? 1 : unitS.hasPrefix("mi") ? 60 : unitS.hasPrefix("h") ? 3600 : unitS.hasPrefix("d") ? 86400 : unitS.hasPrefix("w") ? 7 * 86400 : 0
                return secs == 0 ? nil : ResolvedTime(date: now.addingTimeInterval(n * secs), explicitTime: true)
            }
        }

        var defaultMinutes: Int? = nil
        var weekdayTarget: (Int, String?)? = nil
        var night = false, saidToday = false, weekend = false

        func consume(_ p: NSRegularExpression) -> NSTextCheckingResult? {
            guard let m = p.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range, in: s) else { return nil }
            let ns = s as NSString
            let groups = (0..<m.numberOfRanges).map { i -> String in
                let rg = m.range(at: i); return rg.location == NSNotFound ? "" : ns.substring(with: rg)
            }
            captured = groups
            s.replaceSubrange(r, with: " ")
            return m
        }
        var captured: [String] = []
        func lastDay(of month: Date) -> Date? { calendar.dateInterval(of: .month, for: month).flatMap { calendar.date(byAdding: .day, value: -1, to: $0.end) } }
        func firstOfNextMonth() -> Date? { calendar.dateInterval(of: .month, for: today)?.end }

        if consume(Self.firstThing) != nil {}
        if day != nil {}
        else if consume(Self.dayAfterTomorrow) != nil { day = calendar.date(byAdding: .day, value: 2, to: today) }
        else if consume(Self.tomorrow) != nil { day = calendar.date(byAdding: .day, value: 1, to: today) }
        else if consume(Self.tonight) != nil { day = today; defaultMinutes = 20 * 60; night = true; saidToday = true; _ = consume(Self.today) }
        else if consume(Self.today) != nil { day = today; saidToday = true }
        else if consume(Self.endOfNext) != nil {
            defaultMinutes = 17 * 60
            day = captured[1].hasPrefix("w") ? nextWeekday(1, from: today, allowToday: false).flatMap { calendar.date(byAdding: .day, value: 4, to: $0) } : firstOfNextMonth().flatMap(lastDay)
        }
        else if consume(Self.endOfDay) != nil { day = today; defaultMinutes = 17 * 60 }
        else if consume(Self.endOfWeek) != nil { day = nextWeekday(5, from: today, allowToday: true); defaultMinutes = 17 * 60 }
        else if consume(Self.endOfMonth) != nil { day = lastDay(of: today); defaultMinutes = 17 * 60 }
        else if consume(Self.nextWeek) != nil {
            if consume(Self.weekday) != nil {
                day = nextWeekday(1, from: today, allowToday: false).flatMap { nextWeekday(Self.weekdayNumber(captured[2]), from: $0, allowToday: true) }
            } else { day = nextWeekday(1, from: today, allowToday: false); defaultMinutes = 9 * 60 }
        }
        else if consume(Self.nextMonth) != nil {
            day = firstOfNextMonth()
            if consume(Self.dayOfMonth) != nil {
                s = s.replacingOccurrences(of: " of ", with: " ")
                guard let first = day, let n = Int(captured[1]), n > 0, let d = calendar.date(byAdding: .day, value: n - 1, to: first), calendar.isDate(d, equalTo: first, toGranularity: .month) else { return nil }
                day = d
            } else { defaultMinutes = 9 * 60 }
        }
        else if consume(Self.weekend) != nil { day = nextWeekday(6, from: today, allowToday: true); defaultMinutes = 10 * 60; weekend = true }
        else if consume(Self.monthDay) != nil { day = dateFrom(month: captured[1], day: captured[2], year: captured[3], today: today) ; if day == nil { return nil } }
        else if consume(Self.dayMonth) != nil { day = dateFrom(month: captured[2], day: captured[1], year: captured[3], today: today); if day == nil { return nil } }
        else if consume(Self.dayOfMonth) != nil { day = dateFrom(dayOfMonth: captured[1], today: today); if day == nil { return nil } }
        else if consume(Self.weekday) != nil {
            let mod = captured[1].lowercased()
            weekdayTarget = (Self.weekdayNumber(captured[2]), mod.isEmpty ? nil : mod)
        }
        if let d = day, weekdayTarget == nil, !saidToday, sameHour == nil, s.range(of: Self.weekdayWord, options: [.regularExpression, .caseInsensitive]) != nil, consume(Self.weekday) != nil {
            guard isoWeekday(d, calendar) == Self.weekdayNumber(captured[2]) else { return nil }
        }

        // "evening", "night", "afternoon" make an ambiguous hour pm; "morning" makes it am. They never get dropped silently.
        var period: String?
        if let m = Self.period.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) {
            period = (s as NSString).substring(with: m.range(at: 1)).lowercased()
            if period == "night" { night = true }
            // "This morning" is today's, also when it is over.
            if (s as NSString).substring(with: m.range).lowercased().hasPrefix("this "), day == nil, weekdayTarget == nil { day = today; saidToday = true }
        }

        // time of day
        var minutes: Int? = nil
        var ambiguousHour: Int? = nil
        var explicit = false
        if consume(Self.noon) != nil { minutes = 12 * 60; explicit = true }
        else if consume(Self.midnight) != nil {
            minutes = 0; explicit = true
            if day == nil && weekdayTarget == nil || saidToday { day = calendar.date(byAdding: .day, value: 1, to: today); saidToday = false; night = false }
        }
        else if consume(Self.clock) != nil {
            let h = Int(captured[1]) ?? -1, mi = Int(captured[2]) ?? -1
            guard (0...23).contains(h), (0...59).contains(mi) else { return nil }
            let ap = captured[3].lowercased()
            // "06:00" is written by a clock that counts to 24.
            if ap.isEmpty { if h >= 1 && h <= 11 && !captured[1].hasPrefix("0") { ambiguousHour = h; minutes = mi } else { minutes = h * 60 + mi; explicit = true } }
            else { guard (1...12).contains(h) else { return nil }; minutes = (h % 12 + (ap == "pm" ? 12 : 0)) * 60 + mi; explicit = true }
        }
        else if consume(Self.ampm) != nil {
            let h = Int(captured[1]) ?? -1
            guard (1...12).contains(h) else { return nil }
            minutes = (h % 12 + (captured[2].lowercased() == "pm" ? 12 : 0)) * 60; explicit = true
        }
        else if consume(Self.bareHour) != nil || consume(Self.bareRest) != nil {
            let said = captured[captured.count - 1], h = Self.hourWords[said] ?? Int(said) ?? -1
            guard (0...23).contains(h) else { return nil }
            if h >= 1 && h <= 11 { ambiguousHour = h; minutes = 0 } else { minutes = h * 60; explicit = true }
        }
        else if let p = period {
            minutes = p == "morning" ? 9 * 60 : p == "afternoon" ? 15 * 60 : p == "evening" ? 18 * 60 : 21 * 60
            explicit = true; night = false
        }

        if day == nil && weekdayTarget == nil && minutes == nil && ambiguousHour == nil { return nil }
        // Date words that no pattern used ("friday this month") mean the phrase is more complicated than this resolver understands:
        // no guess, the caller says so.
        if Self.leftover.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil { return nil }

        // After midnight: "tonight at 1" and "Friday night at 12" are on the next day of the calendar.
        var nextDay = false
        if night {
            if let a = ambiguousHour, a <= 4 { minutes = a * 60 + (minutes ?? 0) % 60; ambiguousHour = nil; explicit = true; nextDay = true }
            else if ambiguousHour == nil, let m = minutes, explicit {
                if m / 60 == 12 { minutes = m - 12 * 60; nextDay = true } else if m < 5 * 60 { nextDay = true }
            }
        } else if period == "morning", let m = minutes, ambiguousHour == nil, m / 60 == 12 { minutes = m - 12 * 60 }
        // Said at half past midnight, "tonight at 1" is still ahead.
        if nextDay, saidToday, let m = minutes, let t = calendar.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: today), t > now { nextDay = false }
        if nextDay, let d = day { day = calendar.date(byAdding: .day, value: 1, to: d); saidToday = false }

        let half = sentence.flatMap { self.half(of: $0) }
        /// Candidate hours (24h) for an ambiguous 1...11 hour, in order of preference.
        func hourChoices(_ a: Int) -> [Int] {
            if period == "morning" { return [a] }
            if period != nil || night { return [a + 12] }
            if half == .morning { return [a] }
            if half == .evening { return a >= 4 ? [a + 12] : [a + 12, a] }
            return [a, a + 12].filter { $0 >= 7 && $0 < 22 }
        }

        // weekday resolution needs the time to decide "today or next week"
        func timeOfDay(for dayStart: Date) -> Int {
            if let a = ambiguousHour {
                let base = minutes ?? 0
                let mm = base % 60
                if let h = hourChoices(a).first { return h * 60 + mm }
                return a * 60 + mm
            }
            return minutes ?? defaultMinutes ?? (kind == .by ? 17 * 60 : 9 * 60)
        }
        func instant(_ dayStart: Date, _ mins: Int) -> Date? {
            calendar.date(bySettingHour: mins / 60, minute: mins % 60, second: 0, of: dayStart)
        }

        if let (wd, mod) = weekdayTarget {
            let cands = [nextWeekday(wd, from: today, allowToday: true), nextWeekday(wd, from: today, allowToday: false)].compactMap { $0 }
            guard var d = cands.first else { return nil }
            if mod == "next" {
                d = nextWeekday(wd, from: today, allowToday: false) ?? d
                if let startOfWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.end, d < startOfWeek { d = calendar.date(byAdding: .day, value: 7, to: d) ?? d }
            } else if d == today, !nextDay, let t = instant(d, timeOfDay(for: d)), t <= now {
                d = nextWeekday(wd, from: today, allowToday: false) ?? d
            }
            day = nextDay ? calendar.date(byAdding: .day, value: 1, to: d) : d
        }

        // Said on Saturday when that hour is gone: Sunday is what is left of the weekend.
        if weekend, !nextDay, day == today, isoWeekday(today, calendar) == 6 {
            let times = ambiguousHour.map { a in (period == nil && !night ? [a, a + 12] : hourChoices(a)).map { $0 * 60 + (minutes ?? 0) } } ?? [timeOfDay(for: today)]
            if !times.contains(where: { instant(today, $0).map { $0 > now } ?? false }) { day = calendar.date(byAdding: .day, value: 1, to: today) }
        }

        if let same = sameHour, minutes == nil, ambiguousHour == nil { return ResolvedTime(date: same, explicitTime: true) }
        let hasExplicit = explicit || ambiguousHour != nil || defaultMinutes != nil
        if let d = day {
            if d == today, let a = ambiguousHour {
                // "today at 8" said in the afternoon means this evening
                let mm = minutes ?? 0
                let first = hourChoices(a), all = period == nil && !night ? first + [a, a + 12].filter { !first.contains($0) } : first
                let times = all.compactMap { instant(d, $0 * 60 + mm) }
                if let t = times.first(where: { $0 > now }) { return ResolvedTime(date: t, explicitTime: true) }
                // All of it is over. It was said to be today, so it is not moved: the caller sees a time in the past.
                return times.max().map { ResolvedTime(date: $0, explicitTime: true) }
            }
            guard let t = instant(d, timeOfDay(for: d)) else { return nil }
            // "Tonight" said at half past nine: eight o'clock was only this resolver's idea of it. The next full hour, as long as there is one.
            if t <= now, d == today, minutes == nil, defaultMinutes == 20 * 60, let later = [21 * 60, 22 * 60, 23 * 60, 23 * 60 + 30].compactMap({ instant(d, $0) }).first(where: { $0.timeIntervalSince(now) >= 900 }) { return ResolvedTime(date: later, explicitTime: true) }
            return ResolvedTime(date: t, explicitTime: hasExplicit)
        }

        // time only: the next future occurrence
        if let a = ambiguousHour {
            let mm = minutes ?? 0
            // Somebody who says "at 10:30" at nine in the evening means tonight. One to four at night takes somebody who is up then.
            if period == nil {
                let soon = [a, a + 12].compactMap { h in instant(today, h * 60 + mm).map { (h, $0) } }.first { h, t in
                    t > now && t.timeIntervalSince(now) <= 3 * 3600 && (h >= 5 || calendar.component(.hour, from: now) < 5) && !(half == .evening && h < 12)
                        && (half != .morning || h < 12 || calendar.component(.hour, from: now) < 18) }      // a nap
                if let soon { return ResolvedTime(date: soon.1, explicitTime: true) }
            }
            for dayOffset in 0...1 {
                guard let d = calendar.date(byAdding: .day, value: dayOffset, to: today) else { continue }
                for h in hourChoices(a) {
                    if let t = instant(d, h * 60 + mm), t > now { return ResolvedTime(date: t, explicitTime: true) }
                }
            }
            return nil
        }
        if let mins = minutes {
            for dayOffset in 0...1 {
                guard let d = calendar.date(byAdding: .day, value: dayOffset, to: today), let t = instant(d, mins) else { continue }
                if t > now { return ResolvedTime(date: t, explicitTime: true) }
            }
        }
        return nil
    }

    /// The days that a question is about: "tomorrow" is that day, "by Friday" is everything until then. nil: no days were named.
    public func span(of raw: String, now: Date) -> DateInterval? {
        // "Good morning, what is due today" asks about the whole day.
        let raw = raw.replacingOccurrences(of: #"\bgood (?:morning|afternoon|evening|night)\b"#, with: "", options: [.regularExpression, .caseInsensitive])
        let s = TimeWords(raw).text.lowercased(), today = calendar.startOfDay(for: now)
        func has(_ p: String) -> Bool { s.range(of: "\\b(?:" + p + ")\\b", options: .regularExpression) != nil }
        func add(_ n: Int, _ d: Date) -> Date { calendar.date(byAdding: .day, value: n, to: d) ?? d }
        let monday = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        if has("next week") && !has(Self.dayNames) { return DateInterval(start: add(7, monday), end: add(14, monday)) }
        if has("this week|rest of the week") { return DateInterval(start: .distantPast, end: add(7, monday)) }
        if has("this month"), let m = calendar.dateInterval(of: .month, for: today) { return DateInterval(start: .distantPast, end: m.end) }
        if has("next month"), !has(#"\d{1,2}(?:st|nd|rd|th)"#), let m = calendar.dateInterval(of: .month, for: today), let n = calendar.dateInterval(of: .month, for: m.end) { return n }
        // A question about "Friday's list" is about Friday: here the possessive does name the day.
        let ex = extract(from: raw.replacingOccurrences(of: "\\b(" + Self.dayNames + ")['\u{2019}]s\\b", with: "$1", options: [.regularExpression, .caseInsensitive]))
        guard let w = ex.whenText, let r = resolve(w, now: now, kind: .by) else { return nil }
        let start = calendar.startOfDay(for: r.date)
        // Saturday and Sunday, also when what is left of it is Sunday.
        if has("weekend") { let first = isoWeekday(start, calendar) == 7 ? add(-1, start) : start; return DateInterval(start: first, end: add(2, first)) }
        // Until then: what is late counts too. So it does for today.
        if ex.kind == .by || has("in|until|till") && !has("in the") { return DateInterval(start: .distantPast, end: add(1, start)) }
        let parts: [(String, Int, Int)] = [("morning", 0, 12), ("afternoon", 12, 18), ("evening|night|tonight", 17, 24)]
        if let p = parts.first(where: { has($0.0) }), let a = calendar.date(byAdding: .hour, value: p.1, to: start), let b = p.2 == 24 ? add(1, start) : calendar.date(byAdding: .hour, value: p.2, to: start) { return DateInterval(start: a, end: b) }
        return DateInterval(start: start == today ? .distantPast : start, end: add(1, start))
    }

    // MARK: helpers

    static let hourWords: [String: Int] = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
                                           "nine": 9, "ten": 10, "eleven": 11, "twelve": 12]

    /// Speech recognisers sometimes write "at five" or "half past six". Turn the clock words into digits.
    static func spokenToDigits(_ text: String) -> String {
        var t = text
        let hours = hourWords.keys.joined(separator: "|")
        func sub(_ pattern: String, _ template: (NSTextCheckingResult, NSString) -> String) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            while let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let r = Range(m.range, in: t) {
                t.replaceSubrange(r, with: template(m, t as NSString))
            }
        }
        sub(#"\bhalf past (\d{1,2}|"# + hours + #")\b"#) { m, ns in "\(num(ns.substring(with: m.range(at: 1)))):30" }
        sub(#"\bquarter past (\d{1,2}|"# + hours + #")\b"#) { m, ns in "\(num(ns.substring(with: m.range(at: 1)))):15" }
        sub(#"\bquarter to (\d{1,2}|"# + hours + #")\b"#) { m, ns in
            let h = num(ns.substring(with: m.range(at: 1))); return "\(h == 1 ? 12 : h - 1):45" }
        sub(#"\b(at|by|before|around|until|till|@)\s+("# + hours + #")\b"#) { m, ns in "\(ns.substring(with: m.range(at: 1))) \(num(ns.substring(with: m.range(at: 2))))" }
        sub(#"\b("# + hours + #")\s*(am|pm)\b"#) { m, ns in "\(num(ns.substring(with: m.range(at: 1)))) \(ns.substring(with: m.range(at: 2)))" }
        return t
    }

    static func num(_ s: String) -> Int { Int(s) ?? hourWords[s.lowercased()] ?? 0 }

    func nextWeekday(_ iso: Int, from today: Date, allowToday: Bool) -> Date? {
        let start = allowToday ? 0 : 1
        for offset in start...(start + 7) {
            guard let d = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            if isoWeekday(d, calendar) == iso { return d }
        }
        return nil
    }

    /// "the 23rd": this month if it is still ahead, otherwise next month.
    func dateFrom(dayOfMonth: String, today: Date) -> Date? {
        guard let d = Int(dayOfMonth), (1...31).contains(d) else { return nil }
        for offset in 0...2 {
            guard let m = calendar.date(byAdding: .month, value: offset, to: today) else { continue }
            var c = calendar.dateComponents([.year, .month], from: m); c.day = d
            if let date = calendar.date(from: c), calendar.component(.day, from: date) == d, date >= today { return date }
        }
        return nil
    }

    func dateFrom(month: String, day: String, year said: String = "", today: Date) -> Date? {
        guard let d = Int(day), (1...31).contains(d) else { return nil }
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        guard let mi = months.firstIndex(of: String(month.lowercased().prefix(3))) else { return nil }
        let year = calendar.component(.year, from: today)
        for y in Int(said).map({ $0...$0 }) ?? year...(year + 4) {
            var c = DateComponents(); c.year = y; c.month = mi + 1; c.day = d
            if let date = calendar.date(from: c), calendar.component(.day, from: date) == d, date >= today { return date }
        }
        return nil
    }

    static func weekdayNumber(_ s: String) -> Int {
        switch String(s.lowercased().prefix(3)) {
        case "mon": return 1; case "tue": return 2; case "wed": return 3; case "thu": return 4
        case "fri": return 5; case "sat": return 6; default: return 7
        }
    }

    public static func amountValue(_ s: String) -> Double? {
        if let v = Double(s) { return v }
        let words: [String: Double] = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
            "eight": 8, "nine": 9, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40, "forty five": 45,
            "half a": 0.5, "half an": 0.5, "a couple of": 2, "a few": 3]
        return words[s]
    }
}
