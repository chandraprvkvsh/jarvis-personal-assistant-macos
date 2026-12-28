import Foundation
import KitRituals

/// A day and month as a person says them, with an optional year. Nothing is guessed: "3/6" and "soon" are refused.
public struct SpokenDate: Equatable, Sendable {
    public var month: Int, day: Int, year: Int?
    public init(month: Int, day: Int, year: Int?) { self.month = month; self.day = day; self.year = year }

    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth",
                                   "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth"]

    static func parse(_ raw: String, today: CivilDate) -> SpokenDate? {
        var t = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        t = t.replacingOccurrences(of: #"^(?:on|the)\s+"#, with: "", options: .regularExpression)
        if t == "today" { return SpokenDate(month: today.month, day: today.day, year: nil) }
        if t == "tomorrow" { return today.adding(days: 1).map { SpokenDate(month: $0.month, day: $0.day, year: nil) } }
        if let d = CivilDate.fromISO(t), (1900...2100).contains(d.year) { return SpokenDate(month: d.month, day: d.day, year: d.year) }
        t = t.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: ",", with: " ")
        var month: Int?, day: Int?, year: Int?, tens = 0
        for w in t.split(separator: " ").map(String.init) where !["the", "of", "on"].contains(w) {
            if w == "twenty" || w == "thirty", tens == 0, day == nil { tens = w == "twenty" ? 20 : 30; continue }
            if let i = ordinals.firstIndex(of: w), day == nil, tens == 0 || i < 9 { day = tens + i + 1; tens = 0; continue }
            if w == "thirtieth", day == nil, tens == 0 { day = 30; continue }
            guard tens == 0 else { return nil }
            if let i = months.firstIndex(where: { $0 == w || (w.count >= 3 && w.count <= 4 && $0.hasPrefix(w)) }), month == nil { month = i + 1; continue }
            let digits = w.replacingOccurrences(of: #"^(\d{1,2})(?:st|nd|rd|th)$"#, with: "$1", options: .regularExpression)
            guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(digits) else { return nil }
            if digits.count <= 2, day == nil { day = n } else if digits.count == 4, year == nil, (1900...2100).contains(n) { year = n } else { return nil }
        }
        guard tens == 0, let month, let day, CivilDate(2000, month, day) != nil else { return nil }
        return SpokenDate(month: month, day: day, year: year)
    }

    public static func words(month: Int, day: Int) -> String { "\(day) \(months[month - 1].capitalized)" }
}

/// A time of day as a person says it, as "HH:MM". Without "am" or "pm" a small number means the morning or, when `evening`, the evening.
enum SpokenTime {
    private static let numbers = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
    private static let rx = try! NSRegularExpression(pattern: #"^(\d{1,2})(?:[:. ](\d{2}))?\s*(am|pm)?$"#)

    static func parse(_ raw: String, evening: Bool) -> String? {
        var t = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        t = t.replacingOccurrences(of: #"\b([ap])\.\s?m\b\.?"#, with: "$1m", options: .regularExpression).replacingOccurrences(of: #"\s*o'?clock"#, with: "", options: .regularExpression)
        for (i, w) in numbers.enumerated() { t = t.replacingOccurrences(of: "\\b\(w)\\b", with: String(i + 1), options: .regularExpression) }
        t = t.replacingOccurrences(of: #"^half past (\d{1,2})"#, with: "$1:30", options: .regularExpression).replacingOccurrences(of: #"^quarter past (\d{1,2})"#, with: "$1:15", options: .regularExpression)
        let ns = t as NSString
        guard let m = rx.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)), var h = Int(ns.substring(with: m.range(at: 1))) else { return nil }
        func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
        let min = g(2).flatMap { Int($0) } ?? 0
        if let half = g(3) {
            guard (1...12).contains(h) else { return nil }
            h = h % 12 + (half == "pm" ? 12 : 0)
        } else if evening, (1...11).contains(h) { h += 12 }
        guard h < 24, min < 60 else { return nil }
        return String(format: "%02d:%02d", h, min)
    }
}

/// What the user can say to the digest, the evening review and the personal dates. Whole sentences only, by rules: no model.
enum RitualCommand: Equatable {
    case digest, skipDigest, evening, eveningHistory, readLastEvening
    case digestSetting(on: Bool, time: String?), eveningSetting(on: Bool, time: String?), appreciationSetting(on: Bool), names(on: Bool)
    case badTime
    case saveDate(name: String, kind: String, label: String, date: SpokenDate), dateUnclear
    case listDates, whenIs(name: String, kind: String)
    case forgetLast, forgetDate(name: String, kind: String), forgetPerson(String), forgetAllDates
    case purgeEvenings(days: Int)      // 0 = all of them
    case appreciate(String), export

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func g(_ r: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)).trimmingCharacters(in: .whitespaces) }
    }

    private static let digestAsk = rx(#"^(?:(?:a )?(?:very )?good morning|morning|(?:(?:give|read|tell)(?: me)? )?(?:my|the|today's) (?:daily |morning )?digest|daily digest)$"#)
    private static let digestOnOff = rx(#"^(?:(?:turn|switch) (on|off) (?:the |my )?(?:daily |morning )?digest|(?:turn|switch) (?:the |my )?(?:daily |morning )?digest (on|off)|(start|stop|enable|disable) (?:the |my )?(?:daily |morning )?digest)(?: (?:at|for) (.+))?$"#)
    private static let digestAt = rx(#"^(?:(?:give|read|tell)(?: me)? (?:the|my|a) (?:daily |morning )?digest every (?:day|morning) at|(?:set|move) (?:the |my )?(?:daily |morning )?digest (?:to|for|at)) (.+)$"#)
    private static let eveningOnOff = rx(#"^(?:(?:turn|switch) (on|off) (?:the |my )?evening (?:review|prompt)|(?:turn|switch) (?:the |my )?evening (?:review|prompt) (on|off)|(enable|disable) (?:the |my )?evening (?:review|prompt))(?: (?:at|for) (.+))?$"#)
    private static let eveningAt = rx(#"^(?:(?:set|move) (?:the |my )?evening (?:review|prompt) (?:to|for|at)|(?:ask me for|start) (?:the |my )?evening review every (?:day|evening|night) at) (.+)$"#)
    private static let appreciationOnOff = rx(#"^(?:turn|switch) (?:(on|off) (?:the |my )?weekly appreciation|(?:the |my )?weekly appreciation (on|off))$"#)
    private static let namesOff = rx(#"^(?:(?:don't|do not|stop) (?:say|saying|speak|speaking) (?:people's |the )?names(?: out loud| aloud)?)$"#)
    private static let namesOn = rx(#"^(?:you (?:can|may) )?(?:say|speak) (?:people's |the )?names(?: out loud| aloud)?$"#)
    private static let readLast = rx(#"^(?:read(?: me)?|what was in|show me) (?:my |the )?last evening(?:'s)?(?: review| answers)?$|^what did i say (?:last|yesterday) evening$"#)

    static let noun = #"((?:(?:wedding|dating|work|engagement) )?anniversary|birthday|bday)"#
    static let who = #"(our|my|[\p{L}][\p{L} .'\-]{0,58}?'s)"#
    private static let lead = #"(?:(?:remember|note|save|keep in mind|don't forget|make a note)(?: that)? )"#
    private static let dateLed = rx("^" + lead + who + " " + noun + #" (?:is|was|falls)(?: on)? (.+)$"#)
    private static let dateBare = rx("^" + who + " " + noun + #" (?:is|falls)(?: on)? (.+)$"#)
    private static let dateFor = rx(#"^(?:add|save|remember) (?:a |an |the )?"# + noun + #" (?:for|of) ([\p{L}][\p{L} .'\-]{0,58}?) (?:is )?(?:on )(.+)$"#)
    private static let whenIsRx = rx(#"^(?:when(?:'s| is)|what (?:date|day) is) "# + who + " " + noun + "$")
    // The same said in other words. Each of these saves only when all of the rest is a day and a month.
    private static let politeLead = rx(#"^(?:(?:also|and|so|oh|hey|btw|by the way|jarvis|please)[, ]+)*(?:(?:remember|note(?: down)?|write down|jot down|save|keep in mind|don't forget|make a note(?: of)?)(?: this)?(?: that)?[:, ]+)"#)
    private static let politeTail = rx(#"[,.;: ]+(?:(?:please|so|and|can you|could you)[, ]+)*(?:remember|note|save|keep|don't forget|write)(?: (?:it|that|this))?(?: down| in mind)?$"#)
    private static let oneName = #"(?:(?:my|our) )?(?!(?:i|we|he|she|they|it|who|that|this|you|everyone|to|for|about|the|a|an|my|our|plan|celebrate|book|cake)\b)[\p{L}][\p{L}.\-]*(?: (?!(?:to|for|about|the|a|an|at|in|has|is|was|celebrates)\b)[\p{L}][\p{L}.\-]*)?"#
    private static let oneOwner = "(our|my|" + oneName + "'s)"
    private static let dateSaid = rx("^" + oneOwner + " " + noun + #"(?:,? (?:is|falls|comes)(?: on)?|,? (?:it's|it is|that's|that is)(?: on)?) (.+)$"#)
    private static let dateListed = rx("^" + oneOwner + " " + noun + #"(?:,| on|, on|:) (.+)$"#)
    private static let dateHas = rx("^(" + oneName + #") (?:has|celebrates|is having) (?:(?:her|his|their|a) )?"# + noun + #" on (.+)$"#)
    private static let bornOn = rx("^(" + oneName + #") was born on (.+)$"#)
    private static let dateOf = rx("^(?:the )?" + noun + " of (" + oneName + #") (?:is|falls)(?: on)? (.+)$"#)
    private static let whenIsToo = rx(#"^(?:(?:do you (?:know|remember)|tell me|remind me)[, ]+)?(?:when(?:'s| is)?|(?:on )?(?:what|which) (?:date|day)(?:'s| is)?) "# + oneOwner + " " + noun + #"(?: is)?(?: again| on)?$"#)
    private static let whenHas = rx(#"^when does ("# + oneName + #") (?:have|celebrate) (?:(?:her|his|their) )?"# + noun + "$")

    private static func dateInOtherWords(_ t: String, today: CivilDate) -> RitualCommand? {
        if let m = g(whenIsToo, t) { return .whenIs(name: person(m[1]!), kind: kind(m[2]!).kind) }
        if let m = g(whenHas, t) { return .whenIs(name: person(m[1]! + "'s"), kind: kind(m[2]!).kind) }
        func cut(_ r: NSRegularExpression, _ s: String) -> String { r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "") }
        let core = cut(politeTail, cut(politeLead, t)), asked = core != t
        func save(_ owner: String, _ noun: String, _ said: String) -> RitualCommand? {
            guard let d = SpokenDate.parse(said, today: today), g(badOwner, owner) == nil else { return nil }
            let k = kind(noun); return .saveDate(name: person(owner), kind: k.kind, label: k.label, date: d)
        }
        if let m = g(dateSaid, core) { return save(m[1]!, m[2]!, m[3]!) }
        if asked, let m = g(dateListed, core) { return save(m[1]!, m[2]!, m[3]!) }
        if let m = g(dateHas, core) { return save(m[1]! + "'s", m[2]!, m[3]!) }
        if asked, let m = g(bornOn, core) { return save(m[1]! + "'s", "birthday", m[2]!) }
        if let m = g(dateOf, core) { return save(m[2]! + "'s", m[1]!, m[3]!) }
        return nil
    }

    private static let list = rx(#"^(?:(?:what|which|any)(?: personal| special)? (?:dates|birthdays|anniversaries)(?: (?:or|and) (?:birthdays|anniversaries))?(?: (?:do you (?:have|know|remember)|are coming up|coming up|are saved|do i have(?: coming up)?))|(?:list |show )?(?:my |our |the )?(?:upcoming|saved|personal) (?:dates|birthdays|anniversaries))$"#)
    private static let last = rx(#"^(?:(?:actually|no|oh|ok|okay|sorry|wait|hmm)[, ]+)*(?:(?:forget|scratch|delete|remove|drop) (?:that|it|that one|the last one)|(?:don't|do not) save (?:that|it)|undo(?: that)?)$"#)
    private static let forgetDateRx = rx(#"^(?:forget|delete|remove)(?: about)? "# + who + " " + noun + "$")
    private static let person = rx(#"^(?:forget|delete|erase|remove) (?:everything|all|anything)(?: (?:that )?you (?:know|have|saved|remember))? (?:about|on) ([\p{L}][\p{L} .'\-]{0,58})$"#)
    private static let allDates = rx(#"^(?:forget|delete|erase|remove) all (?:of )?(?:my |our |the )?(?:saved |personal )?(?:dates|birthdays|anniversaries|birthdays and anniversaries)$"#)
    private static let evenings = #"evening (?:reviews?|answers?|review answers)"#
    private static let allEvenings = rx(#"^(?:forget|delete|erase|remove|clear) all (?:of )?(?:my |the )?"# + evenings + "$")
    private static let oldEvenings = rx(#"^(?:forget|delete|erase|remove|purge) (?:my |the |all )?"# + evenings + #" older than (\d{1,4}|a|one|two|three|four|five|six|twelve) (day|week|month|year)s?$"#)
    private static let thanks = rx(#"^(?:i(?:'m| am) (?:grateful|thankful) (?:for|that)|i (?:really )?appreciated?(?: that)?|appreciation:) (.+)$"#)
    private static let exportRx = rx(#"^export (?:my |the )?(?:rituals|ritual data|dates|personal dates|evening (?:reviews|answers)|dates and evening reviews)$"#)
    /// "forget everything about the project" is not about a person.
    private static let notPeople: Set<String> = ["me", "my", "us", "it", "this", "that", "the", "today", "a", "an", "our", "work", "everything", "all"]

    static func clean(_ raw: String) -> String {
        var t = raw.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let edge = CharacterSet(charactersIn: " .!?,;\t\n")
        t = t.trimmingCharacters(in: edge)
        for p in [#"^(?:(?:hey |hi |ok |okay )?jarvis\b[, ]*)+"#, #"^(?:please |can you |could you |would you )+"#, #"(?:[, ]+(?:please|jarvis|sir|thanks|thank you))+$"#] {
            t = t.replacingOccurrences(of: p, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return t.trimmingCharacters(in: edge)
    }

    /// "our" and "my" are kept as "Your", which reads as "Your anniversary"; "my wife's" as "Your wife".
    static func person(_ said: String) -> String {
        var n = said
        if n.lowercased() == "our" || n.lowercased() == "my" { return RitualStore.own }
        if n.hasSuffix("'s") { n.removeLast(2) }
        return n.replacingOccurrences(of: #"^(?:my|our) "#, with: "Your ", options: [.regularExpression, .caseInsensitive])
    }
    /// "Skip today's digest", "no digest today". Without a day it is today's: the setting has its own words ("turn off the digest").
    private static let digestSkip = rx(#"^(?:please )?(?:skip|leave out|drop|cancel|hold|don't (?:give|read|send) me) (?:(?:today's|this morning's) (?:daily |morning )?(?:digest|brief(?:ing)?)|(?:the |my )?(?:daily |morning )?(?:digest|brief(?:ing)?) (?:for )?(?:today|this morning))$|^no (?:daily |morning )?(?:digest|brief(?:ing)?) (?:for )?(?:today|this morning)$"#)
    private static func kind(_ noun: String) -> (kind: String, label: String) {
        let n = noun.lowercased()
        return n.hasSuffix("anniversary") ? ("anniversary", n == "anniversary" ? "" : n) : ("birthday", "")
    }
    private static let badOwner = rx(#"^(?:it|that|this|what|when|who|he|she|there|here|let|today|tomorrow)'s$"#)

    static func parse(_ raw: String, today: CivilDate) -> RitualCommand? {
        guard raw.utf8.count <= 4000 else { return nil }       // no spoken command is that long
        let t = clean(raw)
        guard !t.isEmpty, t.count <= 600 else { return nil }
        if let m = g(thanks, t), let what = m[1], what.range(of: #"^(?:it|that|this|you|your|everything|to)\b"#, options: [.regularExpression, .caseInsensitive]) == nil { return .appreciate(what) }
        guard t.count <= 200 else { return nil }
        if g(digestAsk, t) != nil { return .digest }
        if g(digestSkip, t) != nil { return .skipDigest }
        if t.range(of: #"^(?:(?:do|start|open|run) )?(?:(?:my|the) )?(?:shut ?down|day[- ]end|nightly) review$"#, options: [.regularExpression, .caseInsensitive]) != nil { return .evening }
        if let r = EveningRoute.route(raw) ?? EveningRoute.route(t) { return r == "evening" ? .evening : .eveningHistory }
        if g(readLast, t) != nil { return .readLastEvening }

        func setting(_ m: [String?], evening: Bool) -> RitualCommand {
            let word = (m[1] ?? m[2] ?? m[3] ?? "").lowercased(), on = ["on", "start", "enable"].contains(word)
            var time: String?
            if let said = m[4] { time = SpokenTime.parse(said, evening: evening); if time == nil { return .badTime } }
            return evening ? .eveningSetting(on: on, time: time) : .digestSetting(on: on, time: time)
        }
        if let m = g(digestOnOff, t) { return setting(m, evening: false) }
        if let m = g(eveningOnOff, t) { return setting(m, evening: true) }
        if let m = g(digestAt, t) { return SpokenTime.parse(m[1] ?? "", evening: false).map { .digestSetting(on: true, time: $0) } ?? .badTime }
        if let m = g(eveningAt, t) { return SpokenTime.parse(m[1] ?? "", evening: true).map { .eveningSetting(on: true, time: $0) } ?? .badTime }
        if let m = g(appreciationOnOff, t) { return .appreciationSetting(on: (m[1] ?? m[2])?.lowercased() == "on") }
        if g(namesOff, t) != nil { return .names(on: false) }
        if g(namesOn, t) != nil { return .names(on: true) }

        if g(last, t) != nil { return .forgetLast }
        if let m = g(forgetDateRx, t) { return .forgetDate(name: person(m[1]!), kind: kind(m[2]!).kind) }
        if let m = g(person, t), let n = m[1], !notPeople.contains(n.lowercased().split(separator: " ").first.map(String.init) ?? "") { return .forgetPerson(n) }
        if g(allDates, t) != nil { return .forgetAllDates }
        if g(allEvenings, t) != nil { return .purgeEvenings(days: 0) }
        if let m = g(oldEvenings, t) {
            let n = Int(m[1]!) ?? ["a": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "twelve": 12][m[1]!.lowercased()] ?? 0
            let days = n * (["day": 1, "week": 7, "month": 30, "year": 365][m[2]!.lowercased()] ?? 1)
            return days > 0 ? .purgeEvenings(days: days) : nil
        }
        if g(exportRx, t) != nil { return .export }

        if let m = g(whenIsRx, t) { return .whenIs(name: person(m[1]!), kind: kind(m[2]!).kind) }
        if g(list, t) != nil { return .listDates }
        if let m = g(dateFor, t) {
            let k = kind(m[1]!)
            return SpokenDate.parse(m[3]!, today: today).map { .saveDate(name: person(m[2]!), kind: k.kind, label: k.label, date: $0) } ?? .dateUnclear
        }
        if let c = dateInOtherWords(t, today: today) { return c }
        for (r, led) in [(dateLed, true), (dateBare, false)] {
            guard let m = g(r, t), g(badOwner, m[1]!) == nil else { continue }
            let k = kind(m[2]!)
            if let d = SpokenDate.parse(m[3]!, today: today) { return .saveDate(name: person(m[1]!), kind: k.kind, label: k.label, date: d) }
            if led { return .dateUnclear }
        }
        return nil
    }

    /// Sentences that are plainly for another part of Jarvis, also in the middle of an evening review.
    private static let otherOrder = rx(#"^(?:remind me|set (?:a|an|the) |add (?:a |an )?(?:task|reminder|contact|lead)|(?:delete|cancel|snooze|reschedule) |what(?:'s| is| do| should| are| date| day) |when(?:'s| is| does| do) |how (?:is|many) |how much (?:is|are|do|does|did|time|longer)\b|(?:list|read)(?: out)?(?: me)?(?: all)?(?: of)? (?:my|the) (?:\w+ ){0,2}(?:list|tasks?|reminders?|notes?|reviews?|day|digest|brief(?:ing)?|decisions|contacts?|dates)\b|(?:list|read) (?:me|all|out) |brief me|mark (?:it|that|the|my) |export (?:my|the) |show |stop listening|be nice|turn |switch )"#)
    static func isOtherOrder(_ raw: String) -> Bool { g(otherOrder, clean(raw)) != nil }
}
