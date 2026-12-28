import Foundation
import JarvisBrain
import JarvisCore
import KitAdvice

/// A time that the rules cannot read ("two weeks from today, same time as now", "saat baje, paanch ki jagah"). The model works out the date, and
/// code looks whether the user's words carry it: a day and a clock time that nothing in the sentence stands for are not taken.
/// The reply reads the time out, as always, and "undo" takes the change back.
struct TimeEvidence {
    let words: String, now: Date, old: Date?, calendar: Calendar
    private let numbers: Set<Int>

    /// `sentences`: the user's own, the one that is answered last. `old`: the time the reminder has now.
    init(_ sentences: [String], now: Date, old: Date?, zone: TimeZone) {
        var c = Calendar(identifier: .gregorian); c.timeZone = zone; calendar = c
        self.now = now; self.old = old
        var s = " " + sentences.joined(separator: " ").lowercased().replacingOccurrences(of: "\u{2019}", with: "'") + " "
        // "First of every month", "the twenty-first".
        for (i, w) in Self.ordinals.enumerated().reversed() { s = Rx("\\b" + w.replacingOccurrences(of: " ", with: "[ -]") + #"\b(?! thing)"#).removing(from: s, with: "\(i + 1)th") }
        for (r, w) in Self.hindi { s = r.removing(from: s, with: w) }
        s = OwnerWords.english(s)
        // "Eleven thirty" is no number of its own, and Hindi hours stand without a unit. So each word alone, before the rest is read.
        for (w, n) in Self.alone { s = Rx("\\b(?:" + w + ")\\b").removing(from: s, with: String(n)) }
        s = OwnerWords.english(SpokenForms.digits(s)).lowercased()
        words = s
        numbers = Set(Self.number.all(s).compactMap { Int($0) })
    }

    private static let number = Rx(#"(?<!\d)(\d{1,4})(?!\d)"#)
    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth",
        "twenty first", "twenty second", "twenty third", "twenty fourth", "twenty fifth", "twenty sixth", "twenty seventh", "twenty eighth", "twenty ninth", "thirtieth", "thirty first"]
    private static let alone: [(String, Int)] = [("ek", 1), ("do(?= baje)", 2), ("teen", 3), ("chaa?r", 4), ("paa?nch", 5), ("chh?eh?|chhah", 6), ("saat", 7), ("aath", 8), ("nau", 9), ("das|dus", 10), ("gyaa?rah", 11), ("baa?rah", 12), ("pandrah", 15), ("bees", 20), ("pachc?h?ee?s", 25), ("tees", 30), ("paintees", 35), ("chaa?lee?s", 40), ("pain?taa?lee?s", 45), ("pachaa?s", 50)]
        + [("fifteen", 15), ("twenty[- ]five", 25), ("twenty", 20), ("thirty[- ]five", 35), ("thirty", 30), ("forty[- ]five", 45), ("forty", 40), ("fifty[- ]five", 55), ("fifty", 50)]
        + ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"].enumerated().map { ($1, $0 + 1) }
    /// What `OwnerWords.english` leaves as it is.
    private static let hindi: [(Rx, String)] = [(Rx(#"\b(?:tareekh|tarikh)\b"#), "date"), (Rx(#"\bha?r mahin[ae]\b"#), "every month"), (Rx(#"\bparson?\b"#), "day after tomorrow"), (Rx(#"\b(?:hafte?|haft[ae])\b"#), "week"), (Rx(#"\bmahin[ae]\b"#), "month"), (Rx(#"\bdin\b"#), "day"),
        (Rx(#"\b(?:saa?dhe|saa?de)\b"#), "half"), (Rx(#"\b(?:sav?wa|sava|paune)\b"#), "quarter"), (Rx(#"\bdedh\b"#), "1 half"), (Rx(#"\b(?:dhai|adhai|dhaai)\b"#), "2 half"), (Rx(#"\bghant\w+\b"#), "hours")]
    private static let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private func has(_ p: String) -> Bool { Rx(p).matches(words) }

    /// Something else is meant than a time in the sentence: "a week before that", "after we have spoken".
    var hangs: Bool { has(#"\b(?:before|after|than|until|till) (?:that|then|it|this|him|her|them|we|i|he|she|they)\b"#)
        || old == nil && has(#"\b(?:before|after|ahead of|prior to) (?!(?:the )?(?:lunch|noon|midday|dinner|breakfast|\d|tomorrow|today|tonight|(?:mon|tues|wednes|thurs|fri|satur|sun)day|weekend|end)\b|(?:the )?\d)"#) }
    private var sameTime: Bool { has(#"\b(?:(?:same|this) (?:time|hour)|time (?:same|wahi)|(?:usi|isi|wahi) (?:time|samay|waqt)|as right now)\b"#) }

    /// Some word of it is about time at all: "call Rahul about the 9 offers" names none.
    private static let anyDay = #"\b(?:today|tonight|tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)day|weekend|weeks?|fortnight|months?|days?|\d{1,2}(?:st|nd|rd|th| date))\b"#
    private static let anyClock = #"\b\d{1,2}(?::\d\d)? ?(?:[ap]\.?m|baje|bje|o'?clock)\b|\b(?:at|by|to|from|around|till|until|for|make (?:it|that)) (?:about )?(?:half |quarter )?(?:past |to )?\d|\b\d{1,2}:\d\d\b|\b(?:morning|afternoon|evening|night|noon|midday|midnight|lunch|earlier|later|same time|hours?|minutes?|mins?)\b"#
    var saysTime: Bool { has(Self.anyDay) || has(Self.anyClock) }
    private var saysMonthDay: Bool { has(#"\b\d{1,2} (?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)|\b(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]* \d"#) }

    /// In words that the time rules read back as this very minute.
    static func dated(_ d: Date, _ zone: TimeZone) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "d MMMM 'at' h:mm a"; return f.string(from: d)
    }

    /// "Half an hour before the flight booking": a length on the right side of the reminder that is named, to the minute; or whole days, at its hour
    /// or at the one that was said.
    func carries(_ d: Date, from anchor: Date) -> Bool {
        let before = has(#"\b(?:before|ahead of|prior to|pehle)\b"#), after = has(#"\b(?:after|baad)\b"#)
        guard d > now, d < now.addingTimeInterval(360 * 86400), before != after, before ? d < anchor : d > anchor else { return false }
        if length(d, from: [anchor]) { return true }
        let k = abs(apart(d, anchor)), one = has(#"\b(?:a|an|the|1) (?:(?:full|whole) )?(?:day|week|evening|night|morning)\b"#), n = one ? numbers.union([1]) : numbers
        guard k > 0, has(#"\b(?:days?|evening|night|morning)\b"#) && n.contains(k) || has(#"\bweeks?\b"#) && k % 7 == 0 && n.contains(k / 7) else { return false }
        return clock(d) || calendar.dateComponents([.hour, .minute], from: d) == calendar.dateComponents([.hour, .minute], from: anchor)
    }

    func carries(_ d: Date) -> Bool {
        guard !hangs, d > now, d < now.addingTimeInterval(360 * 86400), old.map({ abs(d.timeIntervalSince($0)) >= 60 }) ?? true else { return false }
        if let old {
            // The way it moves, where the words say one.
            if has(#"\b(?:earlier|sooner|prepone)\b"#), d >= old { return false }
            if has(#"\blater\b(?! (?:today|this))"#), d <= old { return false }
        }
        guard has(Self.anyDay) || has(Self.anyClock) || saysMonthDay else { return false }
        return length(d, from: [now, old].compactMap { $0 }) || day(d) && clock(d)
    }

    /// "Two hours late", "an hour before": so far from now or from the old time, to the minute.
    private func length(_ d: Date, from: [Date]) -> Bool {
        guard has(#"\b(?:hours?|hrs?|minutes?|mins?)\b"#) else { return false }
        let n = has(#"(?<!half )(?<!of )\b(?:an?|1) (?:(?:full|whole|more) )?hour\b"#) ? numbers.union([1]) : numbers
        return from.contains { from in
            let m = Int((abs(d.timeIntervalSince(from)) / 60).rounded())
            guard m > 0 else { return false }
            let parts = has(#"\bhalf\b(?! past)"#) ? [30] : has(#"\bquarter\b(?! (?:past|to))"#) ? [15, 45] : [0]
            return n.contains(m) && has(#"\bmin"#) || has(#"\bh(?:ou)?rs?\b"#) && (parts.contains(m) || n.contains { h in h < 48 && (parts.contains(m - h * 60) || n.contains(m - h * 60) && m - h * 60 < 60) })
        }
    }

    private func apart(_ d: Date, _ from: Date) -> Int { calendar.dateComponents([.day], from: calendar.startOfDay(for: from), to: calendar.startOfDay(for: d)).day ?? 0 }
    private func day(_ d: Date) -> Bool {
        let c = calendar.dateComponents([.day, .month, .weekday], from: d), ahead = apart(d, now)
        var named = false, fits = false
        func say(_ on: Bool, _ ok: @autoclosure () -> Bool) { if on { named = true; if ok() { fits = true } } }
        let week = Self.days.filter { has("\\b" + $0 + "\\b") }, dates = Set(Rx(#"\b(\d{1,2})(?:st|nd|rd|th| date)\b"#).all(words).compactMap { Int($0) })
        let month = Self.months.enumerated().filter { has("\\b" + $0.element + ($0.element == "may" ? #"\b(?= \d)|(?<=\d )may\b|(?<=th )may\b"# : #"(?:uary|ruary|ch|il|e|y|ust|t|tember|ober|ember)?\b"#)) }.map(\.offset)
        // A date with its month, or its weekday, has to be right in both.
        if !month.isEmpty { guard month.contains((c.month ?? 0) - 1) else { return false } }
        if !dates.isEmpty { return dates.contains(c.day ?? 0) && (week.isEmpty || week.contains(Self.days[(c.weekday ?? 1) - 1])) }
        if !month.isEmpty { return numbers.contains(c.day ?? 0) }
        say(has(#"\b(?:today|tonight)\b"#), ahead == 0 || ahead == 1 && calendar.component(.hour, from: d) < 5)
        let after = has(#"\bday after tomorrow\b"#)
        say(after, ahead == 2)
        say(!after && has(#"\btomorrow\b"#), ahead == 1)
        // "This Saturday" is the next one to come. A later one needs a word for it.
        say(!week.isEmpty, week.contains(Self.days[(c.weekday ?? 1) - 1]) && ahead <= (has(#"\b(?:next|weeks?|after|following|agle|days?)\b"#) ? 14 : 7))
        say(has(#"\bweekend\b"#), [1, 7].contains(c.weekday ?? 0) && ahead <= 14)
        say(has(#"\b(?:end of (?:the |this |next )?month|month end|last day)\b"#), calendar.component(.day, from: d.addingTimeInterval(86400)) == 1)
        // So many days or weeks from now, or from the old day, in either direction.
        let one = has(#"\b(?:a|an|one|1|next|full|the) (?:(?:full|whole) )?(?:day|week|month)\b"#) || has(#"\bfortnight\b"#), n = one ? numbers.union([1]) : numbers
        for from in [now, old].compactMap({ $0 }) {
            let k = abs(apart(d, from))
            say(has(#"\bdays?\b(?! after tomorrow)"#) && !n.isEmpty && !has(#"\b(?:same|that|every|each|the) day\b"#), k > 0 && n.contains(k))
            say(has(#"\bweeks?\b"#) && !n.isEmpty, k > 0 && k % 7 == 0 && n.contains(k / 7))
            say(has(#"\bfortnight\b"#), k == 14)
            say(has(#"\bmonths?\b"#) && !has(#"\b(?:every|each|this) month\b"#) && !n.isEmpty, calendar.component(.day, from: from) == c.day && k >= 28 && n.contains(Int((Double(k) / 30.4).rounded())))
        }
        if named { return fits }
        // No day was said: the day it has, or the next time the clock shows that hour.
        if let old { return apart(d, old) == 0 }
        return ahead == 0 || ahead == 1
    }

    private func clock(_ d: Date) -> Bool {
        let h = calendar.component(.hour, from: d), m = calendar.component(.minute, from: d)
        func at(_ x: Date) -> Bool { calendar.component(.hour, from: x) == h && calendar.component(.minute, from: x) == m }
        let pm = has(#"\b(?:pm|p\.m|evening|afternoon|tonight|night)\b|\dpm\b"#), am = has(#"\b(?:am|a\.m|morning)\b|\dam\b"#)
        if pm, !am, h < 12, !(h < 5 && has(#"night"#)) { return false }
        if am, !pm, h >= 12 { return false }
        func said(_ x: Int) -> Bool { let t = x % 12 == 0 ? 12 : x % 12; return numbers.contains(t) || x > 12 && numbers.contains(x) || numbers.contains((x % 24) * 100 + m) || numbers.contains(t * 100 + m) }
        if said(h), m == 0 || numbers.contains(m) || m == 30 && has(#"\bhalf\b"#) || m == 15 && has(#"\bquarter\b"#) { return true }
        // "Quarter to nine", "ten to six".
        if said(h + 1), m > 30, numbers.contains(60 - m) || m == 45 && has(#"\bquarter\b"#) { return true }
        if sameTime, at(old ?? now) || at(now) { return true }
        // A clock time was said, and it is another one.
        if has(#"\b\d{1,2}(?::\d\d| ?[ap]m)\b|\b(?:at|by) \d"#) { return false }
        if has(#"\b(?:noon|midday|lunch\w*)\b"#) { return m == 0 && (12...13).contains(h) }
        if has(#"\bmidnight\b"#) { return h == 0 && m == 0 }
        if m == 0, has(#"\bmorning\b"#) { return (7...11).contains(h) }
        if m == 0, has(#"\bafternoon\b"#) { return (13...16).contains(h) }
        if m == 0, has(#"\bevening\b"#) { return (17...20).contains(h) }
        if m == 0, has(#"\b(?:night|tonight|dinner)\b"#) { return (19...22).contains(h) }
        if m == 0, has(#"\b(?:end of (?:the )?day|eod|by|before|deadline)\b"#), h == 17 { return true }
        if let old, at(old) { return true }
        return m == 0 && h == 9
    }
}

extension BrainTurn {
    /// The model works the time out, once, and `TimeEvidence` has to agree. nil: the user is asked, as before.
    func workedOut(_ old: Date?, of title: String?, part: String? = nil) async -> Date? {
        let own = asked ? Array(sentences.suffix(2).dropLast()) + [shown] : [shown], proof = TimeEvidence(part.map { [$0] } ?? own, now: now, old: old, zone: zone)
        // "Before the flight booking": the reminder that is named there, if it is one and has a time.
        var anchor: TaskItem?
        if proof.hangs {
            guard old == nil, let after = Rx(#"\b(?:before|after|ahead of|prior to) (.+)$"#).groups(part ?? shown)?[1] else { return nil }
            let named = open.filter { t in OwnerWords.evidence(after, title: t.title, others: open.filter { $0.id != t.id }.map(\.title)) == .named && !OwnerWords.said(title ?? "", in: [t.title], share: 0.5) }
            guard named.count == 1, named[0].due != nil, OwnerWords.stems(after).intersection(OwnerWords.stems(named[0].title)).count >= min(2, OwnerWords.stems(named[0].title).count) else { return nil }
            anchor = named[0]
        }
        guard proof.saysTime else { return nil }
        // "Fifteen minutes ahead of the interview": a length and a side, and code counts them.
        if let at = anchor?.due, let g = Rx(#"(?<!\b(?:twenty|thirty|forty|fifty|and|of|half) )(?<!\d\.)\b((?:half an|an?|one|two|three|four|five|six|ten|fifteen|twenty|thirty|forty|forty five|\d+) (?:minutes?|mins?|hours?|hrs?)) (before|ahead of|prior to|after)\b"#).groups(part ?? shown), let long = g[1], let side = g[2],
           let ahead = TimeResolver(timeZone: zone).resolve("in " + long, now: now)?.date.timeIntervalSince(now), ahead > 0 {
            let d = at.addingTimeInterval(side == "after" ? ahead : -ahead)
            return d > now ? d : nil
        }
        let began = brain.time.now(); defer { waited += Double(brain.time.now() - began) / 1e9 }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "yyyy-MM-dd HH:mm"
        let long = DateFormatter(); long.locale = f.locale; long.timeZone = zone; long.dateFormat = "EEE yyyy-MM-dd"
        let calendar = (0..<15).map { long.string(from: now.addingTimeInterval(Double($0) * 86400)) }.joined(separator: ", ")
        let ask = """
        Work out the date and time that the owner of a voice assistant means. Now it is \(long.string(from: now)), \(clock.suffix(5)). The next days: \(calendar).
        \(title.flatMap { runtime.mayRead?($0) == true ? "It is about: \(BrainPrompt.clean($0, limit: 80))." : nil } ?? "")\(old.map { " Its time now is \(long.string(from: $0)), \(f.string(from: $0).suffix(5)). What the owner does not change (the day or the hour) stays as it is." } ?? "")\(anchor.map { " The reminder \"\(BrainPrompt.clean(runtime.mayRead?($0.title) == true ? $0.title : brain.memory.ref(for: $0.id), limit: 80))\" is at \(long.string(from: $0.due!)), \(f.string(from: $0.due!).suffix(5))." } ?? "")\(part.map { " The words for its time are: \(BrainPrompt.clean($0, limit: 80))." } ?? "")
        An hour without am or pm is between 7 in the morning and 9 at night. A day without an hour means 09:00, "before lunch" and "noon" 12:00. After a correction the last version counts. The sentence may be Hindi in Latin letters: saade paanch is 5:30, sava paanch 5:15, paune paanch 4:45, parso the day after tomorrow, der or late is later, pehle is earlier. For something that repeats, give the first time from now on.
        \(own.map { BrainPrompt.said(HindiNumbers.lengths($0)) }.joined(separator: "\n"))
        Answer with yyyy-MM-dd HH:mm and nothing else, or with NONE when the sentence names no time.
        """
        for effort in [ToolEffort.none, .low] {
            var said = ""
            do {
                for try await d in inTime(model.stream(ToolChatRequest(messages: [.user(ask)], maxTokens: effort == .none ? 30 : 900, effort: effort, first: 6, whole: 9, tools: false)), 6, moment: 9) { if case .text(let t) = d { said += t } }
            } catch { return nil }
            guard let r = said.range(of: #"\d{4}-\d\d-\d\d \d\d:\d\d"#, options: .regularExpression), let d = f.date(from: String(said[r])) else { continue }
            if anchor?.due.map({ proof.carries(d, from: $0) }) ?? proof.carries(d) { return d }
        }
        return nil
    }
}
