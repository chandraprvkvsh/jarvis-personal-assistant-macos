import Foundation
import JarvisCore
import JarvisCrm
import JarvisJournal

/// Case-insensitive patterns with groups. Compiled once.
struct Rx: @unchecked Sendable {
    private let r: NSRegularExpression
    var rx: NSRegularExpression { r }
    init(_ p: String) { r = try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    func groups(_ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let g = m.range(at: i)
            guard g.location != NSNotFound else { return nil }
            let t = ns.substring(with: g).trimmingCharacters(in: SpokenForms.edges)
            return t.isEmpty ? nil : t
        }
    }
    /// The first group of every hit.
    func all(_ s: String) -> [String] { r.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range(at: 1), in: s).map { String(s[$0]) } } }
    func matches(_ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    func range(in s: String) -> Range<String.Index>? { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).flatMap { Range($0.range, in: s) } }
    func removing(from s: String, with x: String = "") -> String { r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: x) }
}

enum StoredKind: String, Equatable { case note, expense, decision, interaction, contact, deal, application }

/// What a sentence asks for, by rules on the whole sentence. Names are the spoken words; nothing has been looked up or stored.
enum Spoken: Equatable {
    case note(String)
    case expense(amount: Double, currency: String, what: String)
    case decision(String, confidence: Int?)
    /// `sure`: an order ("log a call with ..."). Otherwise a statement, which may be about a reminder instead.
    case interaction(kind: String, who: String, about: String, sure: Bool)
    /// "Priya called": counts only when the name is known.
    case theyCalled(kind: String, who: String, about: String)
    case addContact(name: String, org: String?, role: String)
    case addDeal(title: String, org: String?, lead: Bool)
    case stage(String, DealStage, sure: Bool)
    case followUp(who: String, about: String, when: String?)
    case moveFollowUp(who: String, when: String)
    case applied(String)
    case appStatus(String, AppStatus)
    case track(String, due: String?)
    case deadline(String, String)
    case person(String, PersonField, String, sure: Bool)
    case remove(StoredKind, about: String?)
    case amend(StoredKind, about: String?, to: String)
    /// Answered from the stores by the deals and journal modules.
    case ask
    /// "The decision to ... was a right call", handled by the journal module.
    case resolve
}
enum PersonField: Equatable { case name, org, role }

/// Reads deals and journal sentences the way they are spoken. Pure.
struct SpokenForms {
    static let edges = CharacterSet(charactersIn: " .,;:!?\t\n")
    let now: Date
    let resolver: TimeResolver

    // MARK: cleaning

    private static let lead = Rx(#"^(?:(?:hey|hi|ok|okay|so|and|well|um+|uh+|please|pls|jarvis|also|right|alright|oh|now|then)[, ]+|(?:can|could|would|will) you (?:please )?)+"#)
    private static let tail = Rx(#"(?:[, ]+(?:please|thanks|thank you|jarvis))+$"#)
    private static let polite = Rx(#"^(?:(?:hey|ok|okay|please|jarvis)[, ]+)*(?:can|could|would|will) you\b"#)

    /// The sentence without greeting, name, politeness and end punctuation, and whether it is a question rather than a request.
    static func plain(_ raw: String) -> (text: String, question: Bool) {
        var t = raw.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let question = t.hasSuffix("?") && !polite.matches(t)
        t = tail.removing(from: lead.removing(from: t.trimmingCharacters(in: edges))).trimmingCharacters(in: edges)
        return (t.replacingOccurrences(of: #"(\d)\s*per ?cent\b"#, with: "$1%", options: [.regularExpression, .caseInsensitive]), question)
    }

    // MARK: the day it happened

    private static let weekday = "(?:mon|tues|wednes|thurs|fri|satur|sun)day"
    private static let partOfDay = "(?: morning| afternoon| evening| night)?"
    private static let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth",
                                   "twentieth", "twenty first", "twenty second", "twenty third", "twenty fourth", "twenty fifth", "twenty sixth", "twenty seventh", "twenty eighth", "twenty ninth", "thirtieth", "thirty first"]
    private static let monthNames = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let month = "(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
    private static let nth = #"(?:\d{1,2}(?:st|nd|rd|th)|"# + ordinals.reversed().map { $0.replacingOccurrences(of: " ", with: "[ -]") }.joined(separator: "|") + ")"
    private static let ago = #"(?:a|one|a couple of|two|three|four|five|six|seven|eight|nine|ten|\d{1,2}) (?:days?|weeks?) (?:ago|back)"#
    private static let dateWords = "(?:on )?(?:the )?(?:" + nth + #"|\d{1,2}) (?:of )?"# + month + #"\b(?:,? 20\d\d\b)?|(?:on )?"# + month + " (?:the )?(?:" + nth + #"|\d{1,2})\b(?:,? 20\d\d\b)?|on \d{1,2}/\d{1,2}(?:/(?:20)?\d\d)?|on (?:the )?"# + nth + #"(?=$|[,.;]| (?:i|we|and|for|at|to|from|about|with|my|had|met|called|spoke|talked|spent|paid|bought)\b)"#
    /// A past time that is no one day.
    private static let vagueWords = #"(?:earlier |sometime |some time )?(?:last|this past) (?:week(?:end)?|month|year)|earlier this (?:week|month|year)|(?:over|on|at|during) the weekend|the other (?:day|week)|(?:a few|few|some|several|many) (?:days|weeks|months) (?:ago|back)|(?:a while|some time|ages) (?:ago|back)|(?:an?|one|two|three|four|five|six|\d{1,2}) (?:months?|years?) (?:ago|back)|in "# + month
    private static let dayWords = #"(?:the )?day before yesterday|yesterday"# + partOfDay + #"|today|aaj|tonight|just now|earlier(?: today)?|this (?:morning|afternoon|evening)|last night|"# + ago + "|(?:on last|on|last|this past) " + weekday + partOfDay
    private static let wideWords = dayWords + "|" + dateWords + "|" + vagueWords
    private static func atEnd(_ w: String) -> Rx { Rx(#"^(.+?)(?<!\babout|\bof|\bfor|\bfrom|\bsince|\btill|\buntil)[, ]+("# + w + ")$") }
    private static func atStart(_ w: String) -> Rx { Rx("^(" + w + "),? +(.+)$") }
    private static func inside(_ w: String) -> Rx { Rx(#"^(.+?)(?<!\babout|\bof|\bfor|\bfrom|\bsince|\btill|\buntil)[, ]+("# + w + #"),? +((?:about|regarding|on|for|with|to|at) .+)$"#) }
    private static let dayAtEnd = atEnd(dayWords), dayAtStart = atStart(wideWords + "|" + weekday + partOfDay + "(?=,? (?:i|we) )"), dayInside = inside(dayWords), wideAtEnd = atEnd(wideWords), wideInside = inside(wideWords)

    /// The day words of a statement and what is left without them. `wide`: also dates and "last week" behind the statement, which in a decision
    /// ("to launch on the 20th") are no past day.
    private func dayPart(_ t: String, wide: Bool) -> (text: String, said: String, first: Bool)? {
        if let g = (wide ? Self.wideAtEnd : Self.dayAtEnd).groups(t), let a = g[1], let d = g[2] { return (a, d, false) }
        if let g = Self.dayAtStart.groups(t), let d = g[1], let a = g[2] { return (a, d, true) }
        if let g = (wide ? Self.wideInside : Self.dayInside).groups(t), let a = g[1], let d = g[2], let b = g[3] { return (a + " " + b, d, false) }
        return nil
    }
    /// Takes a past day out of a statement: "called Priya yesterday about pricing". nil day = none was said, or no one day (`vagueDay`).
    func splitDay(_ t: String, wide: Bool = false) -> (text: String, day: Date?) {
        guard let p = dayPart(t, wide: wide) else { return (t, nil) }
        if let d = past(p.said, first: p.first) { return (p.text, d) }
        // "About the launch on the 28th": a day to come belongs to the thing.
        return p.first || Self.vague.matches(p.said) ? (p.text, nil) : (t, nil)
    }
    /// The statement says when it happened, but not on which day: "last week", or a date that is still to come.
    func vagueDay(_ t: String, wide: Bool = true) -> Bool {
        guard let p = dayPart(t, wide: wide), past(p.said, first: p.first) == nil else { return false }
        return p.first || Self.vague.matches(p.said)
    }
    /// The whole text is a past day: "no, it was on the 20th", of which "the 20th" is left.
    func dayAlone(_ t: String) -> Date? { [t, "on " + t].first { Self.oneDay.matches($0) }.flatMap { past($0) } }
    private static let oneDay = Rx("^(?:" + dayWords + "|" + dateWords + ")$")
    /// The whole text is a time that is no one day: "no, last week".
    func saysNoDay(_ t: String) -> Bool { Self.vague.matches(t) }
    private static let vague = Rx("^(?:" + vagueWords + ")$")

    private static let spentWords = #"(?<!from |of |for |since |till |until |by |before |after |next |every |about )\b((?:the )?day before yesterday|yesterday"# + partOfDay + "|last night|" + ago + "|(?:on last|on|last|this past) " + weekday + partOfDay + "|" + dateWords + "|" + vagueWords
        + "|(?<!.)" + weekday + partOfDay + "(?=,? (?:i|we) )|(?<!this )" + weekday + #"(?=[.!]?$)|kal|parso)(?!['’])\b"#
    private static let spentDays = Rx(spentWords), sameDay = Rx(#"\b(?:today|aaj|tonight|just now|this (?:morning|afternoon|evening))\b"#), clauses = Rx(#"\s*(?:(?:(?<!\d)[,;.]|[,;.](?!\d))|\b(?:and|then|aur|phir|because|kyu?nki|while)\b)\s*"#)
    /// The earlier day in a sentence about money, of which the model gives only the amount and the thing. Unclear: "last week", a day to come, two days.
    func spentOn(_ t: String, amount: Double) -> SpentDay { spent(money(t, [amount]), [amount]) }
    private func spent(_ l: String, _ amounts: [Double]) -> SpentDay {
        let days = Self.spentDays.all(l)
        // "Kal" is yesterday and tomorrow, and only the verb tells. Without a clear one it is asked, never taken for today.
        if Self.eitherDay.matches(l), days.count != 1 || Self.sameDay.matches(l) || !isOver(l, amounts) { return .unclear }
        guard let said = days.first, let r = Self.spentDays.range(in: l) else { return .none }
        let day = days.count == 1 ? past(said, first: Self.plain(String(l[..<r.lowerBound])).text.isEmpty) : nil
        // "Today ... for the trip in March": the day is said.
        if Self.sameDay.matches(l) { return days.contains { past($0) != nil } ? .unclear : .none }
        return day.map { .on($0) } ?? .unclear
    }

    private static let eitherDay = Rx(#"\b(?:kal|parso)\b(?!['’])"#), asNote = Rx(#"\b(?:note|remember|jot|remind|yaad)\b"#), towards = Rx(#"\b(?:to|for|with|by|from) (?:kal|parso)\b|\b(?:kal|parso) (?:(?:k[aei] (?:\p{L}+ ){1,3})?ke liye|tak|se)\b"#)
    /// Somebody called Kal: "I paid Kal 500", "Kal gave me 500", "Kal and I spent".
    private static let somebody = Rx(#"\b(?:paid|gave|owe|owed|sent|lent|told|asked|met) kal\b(?! k[aei]\b)|\b(?:paid|gave|sent|lent)\b[^,;.]* to kal\b(?! k[aei]\b)|\bkal (?:and (?:i|me)|gave|paid|sent|lent|has|had|is|owes|owed|says|said|asked|wants)\b"#)
    /// "Dale the", "bharwaya", "lag gaye", "kharch hue", "I spent".
    private static let over = Rx(#"\b(?:(?:daa?l|bhar|kharid|bhej|chuka|laga|mang(?:a|wa)|bana|banwa|kara|karwa|bharwa|dilwa|uda|kha|bach|nikaa?l|utaa?r|bitaa?|laa?|aa?)(?:y?a|y?e|y?i)|(?<!ke )li(?:ya|ye)|lag[aei]|di(?:ya|ye)|kiy[ae]|ga?y[aei]|ga[ie]|hu[aei]|pi(?:ya|ye)|th[ai]|spent|paid|bought|cost|gave|ordered|booked|got|was|were)\b|\b(?:daa?l|bhar|kha|pi|le|de|kar|lag|ho|uda) (?:di|li)\b|\b(?:the|thee|thin|li|di) *(?:$|[,.;!?])"#)
    /// Still to come, only meant to be, or not done: "dalne hain", "dalne the", "lagenge", "daal dena", "nahi dale", "hota".
    private static let notYet = Rx(#"\b\w+(?:unga|ungi|oonga|oongi|enge|engi|ega|egi|oge|ogi)\b|\b\w{2,}n[aei] (?:hai|hain|h|ho|tha|thi|thee?n?|hog[aei]|honge|pad\w*|chahiye|wal[aei])\b|\b(?:kar|de|le|daa?l|bhar|laga|bhej|rakh|dila) ?(?:do|dena|lena|dijiye|dijiyega|lo)\b|\b(?:hog[aei]|honge|hot[aei]|nahi+n?|mat|agar|shayad|will|going to|have to|need to|must|should)\b"#)
    private func parts(_ l: String) -> [Range<String.Index>] {
        let cuts = Self.clauses.rx.matches(in: l, range: NSRange(l.startIndex..., in: l)).compactMap { Range($0.range, in: l) }
        return zip([l.startIndex] + cuts.map(\.upperBound), cuts.map(\.lowerBound) + [l.endIndex]).filter { $0 < $1 }.map { $0..<$1 }
    }
    private static func holds(_ part: some StringProtocol, _ amounts: [Double]) -> Bool {
        let t = digits(String(part))
        return anyAmount.rx.matches(in: t, range: NSRange(t.startIndex..., in: t)).contains { m in Range(m.range, in: t).flatMap { amount(in: t[$0].trimmingCharacters(in: .whitespaces)) }.map { amounts.contains($0.0) } ?? false }
    }
    /// "Kal" has a verb of its own that says it is over, and the money is in the same breath, or comes behind it as part of the same story.
    private func isOver(_ l: String, _ amounts: [Double]) -> Bool {
        let all = parts(l).map { String(l[$0]) }
        guard let i = all.firstIndex(where: Self.eitherDay.matches) else { return false }
        func past(_ s: String) -> Bool { Self.over.matches(s) && !Self.notYet.matches(s) && !Self.towards.matches(s) }
        // "Kal, petrol mein 1500 dale the": the word stands alone.
        if all[i].split(separator: " ").count <= 2 { return past(l) }
        // "Kal petrol pe 500 aur toll pe 80 diye": one verb for both.
        if Self.holds(all[i], amounts), !Self.over.matches(all[i]), !Self.notYet.matches(all[i]), !Self.towards.matches(all[i]), i + 1 < all.count { return Self.holds(all[i + 1], amounts) && past(all[i + 1]) }
        return past(all[i]) && (Self.holds(all[i], amounts) || all[i...].contains { Self.holds($0, amounts) && past($0) })
    }
    /// The sentence in small letters, without the days that a request beside the money has for itself: "... and remind me to call Meera on Friday".
    /// A day that can only be past stays, and is asked about.
    private func money(_ t: String, _ amounts: [Double]) -> String {
        var l = Self.plain(t).text.lowercased()
        // A person, or the day of something beside the money ("..., kal meeting hai", "... and remind me kal to call Meera").
        while let r = Self.somebody.range(in: l) { l.replaceSubrange(r, with: Self.eitherDay.removing(from: String(l[r]), with: "x")) }
        for r in parts(l).reversed() {
            let part = String(l[r])
            if Self.eitherDay.matches(part), part.split(separator: " ").count > 2 && !Self.holds(part, amounts) && (!Self.over.matches(part) || Self.asNote.matches(part)) { l.replaceSubrange(r, with: Self.eitherDay.removing(from: part, with: "x")) }
        }
        let cuts = Self.clauses.rx.matches(in: l, range: NSRange(l.startIndex..., in: l)).compactMap { Range($0.range, in: l) }
        guard Self.request.matches(l), !cuts.isEmpty else { return l }
        let parts = zip([l.startIndex] + cuts.map(\.upperBound), cuts.map(\.lowerBound) + [l.endIndex]).filter { $0 < $1 }.map { $0..<$1 }
        for r in parts.reversed() {
            let part = String(l[r]), n = Self.anyAmount.groups(Self.spentDays.removing(from: Self.digits(part))).flatMap { Self.amount($0[1...4]) }?.0
            if Self.request.matches(part), !amounts.contains(where: { $0 == n }) { l.replaceSubrange(r, with: Self.eitherWay.removing(from: part)) }
        }
        return l
    }
    private static let request = Rx(#"\b(?:remind\w*|tasks?|schedule|move|push|postpone|reschedule|follow[- ]?up|add|set|note|jot|remember|yaad|(?:need|have|want) to|must|should|will)\b"#)
    private static let eitherWay = Rx("\\b(?:(?:on )?" + weekday + partOfDay + "|" + dateWords + ")\\b")

    private static let another = Rx("^.+? and (?:then |also )?(?:" + dayWords + "),? (?:i )?(?:spent |paid )?(?:about )?" + amountPattern + " (?:on|for) ")
    /// "curtains and today 150 for hooks": a second amount with a day of its own, which is no part of the thing that was bought.
    static func holdsAnother(_ what: String) -> Bool { another.matches(what.lowercased()) }

    enum SpentDay: Equatable { case none, on(Date), unclear }
    static let whichOneDay = "Which day was that? Say it again with the day, like \"on 12 December\" or \"today\". Nothing was changed."
    static let whichDay = "Which day was each of them? Say them one at a time, with the day. Nothing was changed."
    /// The same for a sentence with several requests. `amounts`: the money in it; `others`: something else is asked for too.
    /// One day before all the amounts, or after all of them, counts for all. Where it could belong to only a part, it is unclear.
    func spentOn(_ t: String, amounts: [Double], others: Bool) -> SpentDay {
        let l = money(t, amounts)
        guard case .on(let day) = spent(l, amounts), let r = Self.spentDays.range(in: l) else { return spent(l, amounts) }
        func numbers(_ s: some StringProtocol) -> Bool { Self.digits(String(s)).contains(where: \.isNumber) }
        let head = l[..<r.lowerBound], tail = l[r.upperBound...]
        if Self.plain(String(head)).text.isEmpty { return .on(day) }
        if !others { return numbers(head) && numbers(tail) ? .unclear : .on(day) }
        // Beside a reminder, only a day in the same breath as the one amount is its day.
        guard amounts.count == 1, let a = amounts.first else { return .unclear }
        let mark = " | ", own = Self.clauses.removing(from: Self.digits(l).replacingOccurrences(of: #"(\d),(?=\d)"#, with: "$1", options: .regularExpression), with: mark).components(separatedBy: mark).filter { Self.spentDays.matches($0) }
        return own.count == 1 && Self.anyAmount.groups(Self.spentDays.removing(from: own[0])).flatMap { Self.amount($0[1...4]) }?.0 == a ? .on(day) : .unclear
    }

    /// nil: no one day, or one that is still to come. `first`: the sentence starts with it, so "on the 28th" is the last 28th there was.
    func past(_ raw: String, first: Bool = false) -> Date? {
        let d = raw.lowercased(), cal = resolver.calendar, today = cal.startOfDay(for: now)
        func day(_ back: Int, _ hour: Int?) -> Date? {
            guard let date = cal.date(byAdding: .day, value: -back, to: hour == nil ? now : today) else { return nil }
            return min(now, hour.flatMap { cal.date(bySettingHour: $0, minute: 0, second: 0, of: date) } ?? date)
        }
        let hour = d.hasSuffix("morning") ? 9 : d.hasSuffix("afternoon") ? 15 : d.hasSuffix("evening") ? 18 : d.hasSuffix("night") ? 21 : nil
        if d.hasSuffix("day before yesterday") { return day(2, nil) }
        if d.hasPrefix("yesterday") || d == "last night" { return day(1, hour) }
        if ["today", "aaj", "tonight", "just now", "earlier", "earlier today"].contains(d) || d.hasPrefix("this morning") || d.hasPrefix("this afternoon") || d.hasPrefix("this evening") { return day(0, hour) }
        if d == "kal" { return day(1, nil) }
        if d == "parso" { return day(2, nil) }
        if Self.vague.matches(d) { return nil }
        if Self.wholeAgo.matches(d) {
            let w = d.split(separator: " ").map(String.init)
            let n = w[1] == "couple" ? 2 : ["a": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10][w[0]] ?? Int(w[0])
            return n.flatMap { day($0 * (d.contains("week") ? 7 : 1), nil) }
        }
        if Self.wholeDate.matches(d) { return dated(d, first: first).flatMap { x in day(cal.dateComponents([.day], from: x, to: today).day ?? 0, nil) } }
        if let w = Self.partAtEnd.removing(from: d).split(separator: " ").last.map(String.init), Self.wholeWeekday.matches(w), let n = ["mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6, "sun": 7][String(w.prefix(3))] {
            let back = (isoWeekday(now, cal) - n + 7) % 7
            return day(back == 0 ? 7 : back, hour)
        }
        return nil
    }
    private static let wholeAgo = Rx("^" + ago + "$"), wholeWeekday = Rx("^" + weekday + "$"), wholeDate = Rx("^(?:" + dateWords + ")$"), partAtEnd = Rx(partOfDay + "$")
    /// The start of the latest such day that is not to come. Without a month the last 28th may be in the month before, if the sentence starts with it;
    /// a date of the year before counts only shortly after the new year.
    private func dated(_ d: String, first: Bool) -> Date? {
        let cal = resolver.calendar, today = cal.startOfDay(for: now)
        var numbers = Rx(#"(\d+)"#).all(d).compactMap { Int($0) }, m = Self.monthNames.firstIndex { Rx(#"\b"# + $0).matches(d) }.map { $0 + 1 }
        if numbers.isEmpty || (m != nil && numbers[0] > 31), let i = Self.ordinals.lastIndex(where: { Rx(#"\b"# + $0.replacingOccurrences(of: " ", with: "[ -]") + #"\b"#).matches(d) }) { numbers.insert(i + 1, at: 0) }
        guard let n = numbers.first else { return nil }
        if d.contains("/") { m = numbers[1]; numbers.remove(at: 1) }
        let year = numbers.count > 1 ? (numbers[1] < 100 ? 2000 : 0) + numbers[1] : nil, this = cal.dateComponents([.year, .month], from: now)
        func date(_ y: Int, _ m: Int) -> Date? {
            let c = DateComponents(year: y, month: m, day: n)
            guard let x = cal.date(from: c), cal.component(.day, from: x) == n, cal.component(.month, from: x) == m, x <= today else { return nil }
            return x
        }
        guard let y = this.year, let now = this.month else { return nil }
        if let year { return m.flatMap { date(year, $0) } }
        if let m { return date(y, m) ?? date(y - 1, m).flatMap { (cal.dateComponents([.day], from: $0, to: today).day ?? 999) <= 62 ? $0 : nil } }
        return date(y, now) ?? (first ? (now == 1 ? date(y - 1, 12) : date(y, now - 1)) : nil)
    }

    static let future = Rx(#"\b(?:tomorrow|tmrw|tonight|next (?:week|month|year|"# + weekday + #")|day after tomorrow|in (?:\d+|an?|two|three|five|ten) (?:minutes?|hours?|days?|weeks?)|will|going to|gonna)\b"#)

    // MARK: money

    static let amountPattern = #"(?:(₹|\$|€|£|rs\.?|inr|usd|eur|gbp)\s*)?(\d(?:[\d,]*\d)?(?:\.\d{1,2})?)(?![\d]|[.,]\d)(?!\s*(?:(?:k|thousand|lakhs?|lacs?|million)\s+)?(?:\d+\s*)?(?:crores?|cr|hazaa?r|hajaa?r|sau|paise|billion|grand)\b)(?!\s*(?:lakhs?|lacs?|million)\s+\d)\s*(k|thousand|lakhs?|lacs?|million)?\b\s*((?:us )?dollars?|bucks|euros?|pounds?|rupees?|rupaye|rupay|rs|inr|usd|eur|gbp|₹|€)?"#
    /// Money with a unit the rules cannot read. It is still money, so it is no sentence "without an amount".
    private static let unread = Rx(#"(?<![\d.])\d[\d,]*(?:\.\d+)?\s*(?:(?:(?:k|thousand|lakhs?|lacs?|million)\s+(?:\d+(?:\.\d+)?\s*)?)?(?:crores?|cr|hazaa?r|hajaa?r|sau|paise|billion|grand)\b|(?:lakhs?|lacs?|million)\s+\d)"#)
    static func holdsUnread(_ t: String) -> Bool { unread.matches(digits(t)) }
    private static let anyAmount = Rx(#"(?<![\d.])"# + amountPattern)
    private static let wholeAmount = Rx("^(?:about |around |roughly )?" + amountPattern + "$")

    static func amount(_ g: ArraySlice<String?>) -> (Double, String)? {
        let g = Array(g)
        guard g.count == 4, let digits = g[1] else { return nil }
        let isDecimalComma = digits.range(of: #"^\d+,\d{1,2}$"#, options: .regularExpression) != nil
        guard var n = Double(digits.replacingOccurrences(of: ",", with: isDecimalComma ? "." : "")) else { return nil }
        switch g[2]?.lowercased().prefix(3) { case "k", "tho": n *= 1000; case "lak", "lac": n *= 100_000; case "mil": n *= 1_000_000; default: break }
        let s = (g[0] ?? g[3] ?? "").lowercased()
        let cur = s.hasPrefix("₹") || s.hasPrefix("rs") || s.hasPrefix("inr") || s.hasPrefix("rup") ? "INR" : s.hasPrefix("$") || s.hasPrefix("usd") || s.hasPrefix("dol") || s.hasPrefix("us d") || s == "bucks" ? "USD"
            : s.hasPrefix("€") || s.hasPrefix("eur") ? "EUR" : s.hasPrefix("£") || s.hasPrefix("gbp") || s.hasPrefix("pou") ? "GBP" : ""
        return (n, cur)
    }
    /// The whole text is an amount: "600", "₹1,200", "2k rupees".
    static func amount(in t: String) -> (Double, String)? { wholeAmount.groups(t).flatMap { amount($0[1...]) } }

    private static let spent = Rx(#"^(?:spent|paid|shelled out|blew) (?:about |around |roughly |another )?"# + amountPattern + #" (?:on|for|at|to|towards) (.+)$"#)
    private static let logged = Rx(#"^(?:log|record|add|note|track|put down)(?: an?| my| the| another)?( expenses?| spend(?:ing)?| payment)?(?: of| for)? "# + amountPattern + #" (?:on|for|at) (.+)$"#)
    private static let bought = Rx(#"^(?:bought|got|ordered|booked) (.+?) for "# + amountPattern + "$")
    private static let cost = Rx(#"^(?!it |that |this |the last |what |how )((?:\S+ ){0,6}?\S+) (?:cost(?: me| us)?|came to|was) (?:about |around )?"# + amountPattern + "$")
    private static let hinglishSpent = [Rx("^" + amountPattern + #" (.+?) (?:pe|par|ke liye|me|mein) (?:kharch\w*|lage|diye|udd? gaye|gaye)(?: \w+){0,2}$"#), Rx(#"^(.+?) (?:pe|par|ke liye|me|mein) "# + amountPattern + #" (?:kharch\w*|lage|diye|udd? gaye|gaye)(?: \w+){0,2}$"#)]

    private static let numberWords = "(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand)"
    private static let numberRun = try! NSRegularExpression(pattern: "\\b" + numberWords + "(?:(?: and |[ -])" + numberWords + ")*\\b", options: [.caseInsensitive])
    /// "five hundred" -> "500". For sentences where a number is expected; elsewhere "one" is usually no number.
    static func digits(_ t: String) -> String {
        let f = NumberFormatter(); f.locale = Locale(identifier: "en_US"); f.numberStyle = .spellOut
        // "Hundred and sixty" is one hundred and sixty.
        let t = HindiNumbers.digits(t).replacingOccurrences(of: #"(?i)(^|[,;:] *|\b(?:for|paid|spent|cost|costs|was|about|around|nearly) )(?=(?:hundred|thousand)\b)"#, with: "$1one ", options: .regularExpression)
        var out = t
        for m in numberRun.matches(in: t, range: NSRange(t.startIndex..., in: t)).reversed() {
            guard let r = Range(m.range, in: t) else { continue }
            let words = t[r].lowercased().replacingOccurrences(of: " and ", with: " ").replacingOccurrences(of: #"\b(twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety) (?=(?:one|two|three|four|five|six|seven|eight|nine)\b)"#, with: "$1-", options: .regularExpression)
            if let n = f.number(from: words) { out.replaceSubrange(r, with: n.stringValue) }
        }
        return out
    }

    private func expense(_ said: String) -> Spoken? {
        let t = Self.digits(said)
        func make(_ m: (Double, String)?, _ what: String?) -> Spoken? {
            guard let m, let what else { return nil }
            return .expense(amount: m.0, currency: m.1, what: what)
        }
        if let g = Self.spent.groups(t) { return make(Self.amount(g[1...4]), g[5]) }
        if let g = Self.logged.groups(t), let m = Self.amount(g[2...5]), g[1] != nil || !m.1.isEmpty || t.lowercased().hasPrefix("log ") { return make(m, g[6]) }
        if let g = Self.bought.groups(t), let m = Self.amount(g[2...5]), !m.1.isEmpty { return make(m, g[1]) }
        if let g = Self.cost.groups(t), let m = Self.amount(g[2...5]), !m.1.isEmpty { return make(m, g[1]) }
        if let g = Self.hinglishSpent[0].groups(t) { return make(Self.amount(g[1...4]), g[5]) }
        if let g = Self.hinglishSpent[1].groups(t) { return make(Self.amount(g[2...5]), g[1]) }
        return nil
    }

    // MARK: people

    private static let about = Rx(#"^(.+?) (?:about|regarding|re) (.+)$"#)
    private static func splitAbout(_ t: String) -> (String, String) { about.groups(t).flatMap { g in g[1].flatMap { a in g[2].map { (a, $0) } } } ?? (t, "") }
    private static let meetingWords = "(?:quick |short |long |brief |phone |video |great |good |nice )*(call|phone call|email|e-mail|meeting|chat|conversation|coffee|lunch|dinner|catch-?up|message)"
    private static let logWith = Rx(#"^(?:log|record|put down)(?: that)?(?: i)?(?: had)? (?:a |an |the |my |another )?"# + meetingWords + " with (.+)$")
    private static let hadWith = Rx(#"^(?:had|finished|did|wrapped up|got off|came out of|got out of) (?:a |an |the |my |another )?"# + meetingWords + " with (.+)$")
    private static let did = Rx(#"^(called|phoned|rang|emailed|e-mailed|mailed|met(?: up)?(?: with)?|spoke(?:n)? (?:to|with)|talked (?:to|with)|messaged|texted|pinged|whatsapped|caught up with|chatted with|followed up with|replied to|reached out to) (.+)$"#)
    private static let they = Rx(#"^(.+?) (?:just )?(called|phoned|rang|emailed|e-mailed|mailed|messaged|texted|pinged)(?: me| us)?(?: back)?$"#)
    private static let hinglishDid = Rx(#"^(?:maine |main |humne |aaj )*(\S+(?: \S+)?) (?:se|ko) (?:(.+?) (?:ke baare me|ke baare mein|ke bare mein|ke bare me|par|pe) )?(baat|call|phone|meeting|mail|email|message|mila|mili|mile)\b(?: (?:ki|kiya|kari|hui|hua|kar li|kar liya|ho gayi|tha|thi))*$"#)

    static func kind(_ w: String) -> String {
        let w = w.lowercased()
        if w.hasPrefix("e-mail") || w.contains("mail") || w.hasPrefix("replied") { return "email" }
        if w.hasPrefix("met") || w.hasPrefix("meeting") || ["coffee", "lunch", "dinner", "mila", "mili", "mile"].contains(w) || w.hasPrefix("catch") || w.hasPrefix("caught") { return "meeting" }
        if w.contains("call") || w.contains("phone") || w == "rang" || w.hasPrefix("spoke") || w.hasPrefix("talked") || w == "baat" { return "call" }
        return "chat"
    }

    private func interaction(_ t: String) -> Spoken? {
        if Self.future.matches(Self.splitAbout(t).0) { return nil }
        for (r, sure) in [(Self.logWith, true), (Self.hadWith, false), (Self.did, false)] {
            if let g = r.groups(t), let k = g[1], let rest = g[2] { let (who, about) = Self.splitAbout(rest); return .interaction(kind: Self.kind(k), who: who, about: about, sure: sure) }
        }
        let (head, about) = Self.splitAbout(t)
        if let g = Self.hinglishDid.groups(head), let who = g[1], let k = g[3] { return .interaction(kind: Self.kind(k), who: who, about: g[2] ?? about, sure: false) }
        if let g = Self.they.groups(head), let who = g[1], let k = g[2], who.split(separator: " ").count <= 4, !["i", "we", "i just", "he", "she", "they", "someone", "somebody", "nobody"].contains(who.lowercased()) {
            return .theyCalled(kind: Self.kind(k), who: who, about: about)
        }
        return nil
    }

    private static let followUp = Rx(#"^(?:(?:remind me|i need|i have|i want) to |i should |i must |(?:set|set up|schedule|add|create|make|put in) (?:a |an )?)?(?:follow[- ]?up|check in|circle back|touch base|get back|chase up|chase)(?: again)?(?: with| to| for)? (.+)$"#)
    private static let bareFollowUp = Rx(#"follow[- ]?up (?:on|for)?\b(?! with)|get back (?!to )"#)
    private static let moveFollowUp = Rx(#"^(?:move|push|postpone|reschedule|shift|delay|change|bump) (?:(?:the |my )?follow[- ]?up (?:with|for) (.+?)|(.+?)'?s follow[- ]?up) (?:back )?(?:to|until|till|by|for) (.+)$"#)

    private func follow(_ t: String) -> Spoken? {
        if let g = Self.moveFollowUp.groups(t), let who = g[1] ?? g[2], let when = g[3] { return .moveFollowUp(who: who, when: when) }
        guard let g = Self.followUp.groups(t), let rest = g[1], !rest.lowercased().hasPrefix("on "), !rest.lowercased().hasPrefix("done") else { return nil }
        let ex = resolver.extract(from: rest)
        let (who, about) = Self.splitAbout(ex.rest)
        return .followUp(who: who.replacingOccurrences(of: "^with ", with: "", options: [.regularExpression, .caseInsensitive]), about: about, when: ex.whenText)
    }

    private static let addTo = Rx(#"^(?:add|save|put|store) (.+?)(?: (?:from|at|of) (.+?))? (?:to|in|into|as) (?:my |a |an |the |new )*(?:contacts?|people|address book|network)(?: list)?(?: as (?:the |an? )?(.+))?$"#)
    private static let newContact = Rx(#"^(?:new |add new )(?:contact|person|prospect)[:,]? (.+?)(?: (?:from|at|of) (.+?))?(?: as (?:the |an? )?(.+))?$"#)
    private static let setField = Rx(#"^(?:change|set|update|correct) (.+?)(?:'s|s') (company|org|organi[sz]ation|employer|role|title|job|name) to (.+)$"#)
    private static let rename = Rx(#"^rename (?:the |my )?(?:contact |person )?(.+?) to (.+)$"#)
    private static let worksAt = Rx(#"^(.+?) (?:is now (?:at|with)|now works (?:at|for)|works (?:at|for)|(?:has )?(?:moved to|joined|switched to)|is (?:moving to|joining)) (.+)$"#)
    private static let roleIs = Rx(#"^(.+?)(?:'s|s') (?:role|title|job) is (?:now )?(?:the |an? )?(.+)$"#)

    /// Something finished and how long it took, said with a verb the life log does not know. nil: not that.
    static func report(_ raw: String) -> String? {
        let t = plain(raw).text
        if let g = wrappedUp.groups(t) ?? putMe.groups(t), let much = g[1], let what = g[2] { return "worked \(much) on \(what)" }
        if let g = didMy.groups(t), let much = g[1], let what = g[2]?.lowercased(), let verb = ["reading": "read", "meditation": "meditated", "meditating": "meditated", "yoga": "did yoga", "walking": "walked", "running": "ran", "swimming": "swam", "cycling": "cycled", "deep work": "did deep work", "journaling": "journaled"][what] {
            return "\(verb) for \(much)" + (g[3].map { " \($0)" } ?? "")
        }
        return nil
    }
    private static let putMe = Rx(#"^(?!.*\b(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day|tomorrow|next|coming|tonight|later)\b)(?:(?:and|so|ok|okay|please)[, ]+)*(?:put me down for|clock me(?: for| at)?|log me(?: for)?) "# + muchTime + #" (?:on|of|for) (?:the |my |our )?(.+?)(?:,? (?:(?:just|i(?:'ve)? just|which i) )(?:finished|did|done|wrapped up)(?: it)?)?$"#)
    private static let muchTime = #"((?:about |around |almost |nearly )?(?:an?|half an?|\d+(?:\.\d+)?|one|two|three|four|five|six|seven|eight|nine|ten|fifteen|twenty|thirty|forty|forty[- ]five|fifty|sixty|ninety|a couple of|a solid \w+)(?: and a half)? (?:hours?|hrs?|minutes?|mins?)(?: and (?:a half|\w+ minutes?))?)"#
    private static let wrappedUp = Rx(#"^(?:(?:and|so|ok|okay|i|i've|we)[, ]+)*(?:just |finally )*(?:wrapped up|finished(?: up)?|put in|got in|clocked|completed|got through) "# + muchTime + #"(?: of (?:work|focus))? (?:on|working on) (?:the |my |our )?(.+)$"#)
    private static let didMy = Rx(#"^(?:(?:and|so|ok|okay|i|i've)[, ]+)*(?:just |finally )*(?:did|done|finished|completed|got in|managed) (?:my |the |another )?"# + muchTime + #" of ([a-z]+(?: work)?)(?: (today|yesterday|last night|this (?:morning|afternoon|evening)))?$"#)
    /// "Leela Nair, she runs procurement": a name ends at the comma, and what follows says who it is.
    static func contact(_ name: String, _ org: String?, _ role: String) -> Spoken {
        let parts = name.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, !parts[0].isEmpty, Rx(#"^(?:she|he|they|who|the|an?|our|my)\b"#).matches(parts[1]) else { return .addContact(name: name, org: org, role: role) }
        let what = Rx(#"^(?:(?:she|he|they|who)(?:'s|'re)? (?:is |are )?)?(?:the |an? |our |my )?"#).removing(from: parts[1], with: "")
        return .addContact(name: parts[0], org: org, role: role.isEmpty ? what : role)
    }
    private func people(_ t: String) -> Spoken? {
        for r in [Self.addTo, Self.newContact] { if let g = r.groups(t), let n = g[1], Self.amount(in: n) == nil { return Self.contact(n, g[2], g[3] ?? "") } }
        if let g = Self.setField.groups(t), let who = g[1], let f = g[2]?.lowercased(), let v = g[3] {
            return .person(who, f == "name" ? .name : f.hasPrefix("role") || f == "title" || f == "job" ? .role : .org, v, sure: true)
        }
        if let g = Self.rename.groups(t), let who = g[1], let v = g[2] { return .person(who, .name, v, sure: true) }
        if let g = Self.roleIs.groups(t), let who = g[1], let v = g[2] { return .person(who, .role, v, sure: false) }
        if let g = Self.worksAt.groups(t), let who = g[1], let v = g[2], resolver.extract(from: v).whenText == nil { return .person(who, .org, v, sure: false) }
        return nil
    }

    // MARK: deals and applications

    private static let stages = "(lead|contacted|call|proposal|won|lost)"
    private static let toStage = Rx(#"^(?:move|advance|push|shift|take|change|set) (.+?) (?:to|into|in|as) (?:the )?"# + stages + "(?: stage)?$")
    private static let toOne = Rx(#"^(?:move|advance|push|shift) (.+?) to (?:one|1)$"#)
    private static let isAt = Rx(#"^(.+?) (?:is|has|just|now|went|moved|gone|got|was|\s)+(?:to|at|in)? ?(?:the )?"# + stages + "(?: stage)?$")
    private static let newDeal = Rx(#"^(?:we have |there(?:'s| is) )?(?:a )?new (deal|lead)[:,]? (?:called |named |with |for |from )?(.+)$"#)
    private static let theDeadline = Rx(#"^(?:the )?deadline (?:for|of) (?:the )?(.+?) (?:is|was moved to|moved to) (.+)$"#)

    private func deals(_ t: String) -> Spoken? {
        if let g = Self.toStage.groups(t), let q = g[1], let s = g[2].flatMap({ DealStage(rawValue: $0.lowercased()) }) { return .stage(q, s, sure: s != .call) }
        if let g = Self.toOne.groups(t), let q = g[1] { return .stage(q, .won, sure: true) }
        if let g = Self.isAt.groups(t), let q = g[1], let s = g[2].flatMap({ DealStage(rawValue: $0.lowercased()) }) { return .stage(q, s, sure: false) }
        if let g = Self.newDeal.groups(t), let k = g[1]?.lowercased(), let n = g[2] { return .addDeal(title: n, org: k == "lead" ? n : nil, lead: k == "lead") }
        if let g = Self.theDeadline.groups(t), let p = g[1], let w = g[2] { return .deadline(p, w) }
        return nil
    }

    // MARK: stored items

    private static let kinds = "(note|expense|decision|call|meeting|email|chat|interaction|contact|person|deal|lead|application)"
    private static let removeLast = Rx(#"^(?:delete|remove|erase|scrap|discard) (?:the |my |that )?(?:last|latest|most recent|previous) "# + kinds + "$")
    private static let removeNamed = Rx(#"^(?:delete|remove|erase|scrap|discard) (?:the |my )?"# + kinds + #" (?:(?:about|on|for|with|called|named|to|of|that says) )?(.+)$"#)
    /// "The call task" is a reminder to call, not a logged call.
    private static let aTask = Rx("^(?:tasks?|reminders?|to-?dos?|ones?|things?|items?)$")
    private static let removeNamedDeal = Rx(#"^(?:delete|remove|erase|scrap|discard) (?:the |my )(.+?) (note|expense|decision|deal|lead|application|contact)$"#)
    private static let changeLast = Rx(#"^(?:change|correct|update|fix|make) (?:the |my )?(?:last|latest|most recent|previous) (note|expense|decision) (?:to |say )?(.+)$"#)
    private static let changeNamed = Rx(#"^(?:change|correct|update|fix) (?:the |my )?(?:(note|expense|decision) (?:about|on|for|to) (.+?)|(.+?) (note|expense|decision)) to (.+)$"#)
    private static let expenseWas = Rx(#"^(?:the |my )?(?:(last|latest|previous)|(.+?)) expense (?:was|is|should be|should have been) (.+?)(?:,? not .+)?$"#)

    static func stored(_ w: String?) -> StoredKind? {
        switch w?.lowercased() {
        case "call", "meeting", "email", "chat", "interaction": return .interaction
        case "person": return .contact
        case "lead": return .deal
        case let k?: return StoredKind(rawValue: k)
        case nil: return nil
        }
    }
    private func stored(_ t: String) -> Spoken? {
        if let g = Self.removeLast.groups(t), let k = Self.stored(g[1]) { return .remove(k, about: nil) }
        if let g = Self.changeLast.groups(t), let k = Self.stored(g[1]), let v = g[2] { return .amend(k, about: nil, to: v) }
        if let g = Self.changeNamed.groups(t), let k = Self.stored(g[1] ?? g[4]), let a = g[2] ?? g[3], let v = g[5] { return .amend(k, about: a, to: v) }
        if let g = Self.expenseWas.groups(t), let v = g[3], Self.amount(in: v) != nil { return .amend(.expense, about: g[2], to: v) }
        if let g = Self.removeNamedDeal.groups(t), let a = g[1], let k = Self.stored(g[2]) { return .remove(k, about: a) }
        if let g = Self.removeNamed.groups(t), let k = Self.stored(g[1]), let a = g[2], !Self.aTask.matches(a) { return .remove(k, about: a) }
        return nil
    }

    // MARK: the whole sentence

    private static let subject = Rx(#"^(?:i|we)(?:'ve| have)? (?:just |also |already |only )*(?=\S)|^just (?=\S)"#)
    private static let logCue = Rx(#"^(?:(log|record|track)(?: down)?(?: (that|this))?|(?:(?:note|write|jot|put) down|add to (?:my |the )?(?:journal|log|notes|diary))(?: (that|this))?)[:,]? (.+)$"#)
    private static let notLogging = Rx(#"^log (?:in|out|off|on|into|onto|me)\b"#)
    private static let noteMore = Rx(#"^(?:(?:add|take|save|make|write|leave)(?: me)?(?: a| another)?(?: quick)? note|(?:journal|diary)(?: entry)?|new note|(?:ek |yeh? )?note (?:likho|likh (?:lo|do|lena|dena)|bana(?:o| lo| do)))(?: down)?(?: that| ki| saying| which says)?[:,]? (?!to\b)(.+)$"#)
    static let down = Rx(#"^(?:down(?: that|:)? |(?:(?:kar|likh|le) (?:do|lo|dena|lena)|do|lo)(?: ki|:) |(?:kar|likh) (?:do|lo|dena|lena) )"#)
    private static let noteTo = Rx(#"^(?:make a |take a )?note to (?!self\b)"#)
    private static let decisionMore = Rx(#"^(?:(?:log|record|note|add|save)(?: down)? (?:a |the |my |our )?decision|(?:my|our|the) decision(?: is| was)?)[:,]?(?: that| to|:)? (.+)$"#)

    /// nil = not a sentence for the deals notes or the journal.
    func parse(_ t: String, question: Bool = false) -> (what: Spoken, day: Date?)? {
        let crm = CrmRouter.command(in: t), journal = JournalRouter.command(in: t)
        if crm == .question || journal == .question { return (.ask, nil) }
        guard !question else { return nil }
        if journal == .resolve { return (.resolve, nil) }
        if Self.noteTo.matches(t) { return nil }       // "note to call Priya" is a reminder
        if case .note(let n)? = journal { return (.note(Self.down.removing(from: n)), nil) }
        if let s = stored(t) { return (s, nil) }
        if let g = Self.noteMore.groups(t), let n = g[1] { return (.note(n), nil) }
        let (loggedText, loggedDay) = splitDay(t, wide: true), logged = Self.subject.removing(from: loggedText)
        if let x = expense(logged) ?? interaction(logged) { return (x, loggedDay) }
        let (dayless, day) = splitDay(t)
        let s = Self.subject.removing(from: dayless)
        // "Today ... for the trip in March", "on Monday last week ...": the day is worked out, or asked for, from the whole sentence.
        if let x = expense(s) ?? expense(Self.subject.removing(from: splitDay(loggedText).text)) { return (x, nil) }
        if let x = follow(t) ?? deals(t) ?? people(t) { return (x, nil) }
        if let g = Self.decisionMore.groups(t), let d = g[1], case .decision(let text, let c)? = JournalRouter.command(in: "decided " + d) { return (.decision(text, confidence: c), day) }
        switch journal {
        case .expense(let a, let c, let w)?: return (.expense(amount: a, currency: c, what: w), day)
        case .decision?:
            if case .decision(let text, let c)? = JournalRouter.command(in: "decided " + s.replacingOccurrences(of: #"^(?:decided? (?:that |on )?|decision\s*[:-]\s*)"#, with: "", options: [.regularExpression, .caseInsensitive])) { return (.decision(text, confidence: c), day) }
        default: break
        }
        if s.lowercased().hasPrefix("decided "), case .decision(let text, let c)? = JournalRouter.command(in: "decided " + s.dropFirst(8).description.replacingOccurrences(of: #"^(?:that|on) "#, with: "", options: [.regularExpression, .caseInsensitive])) {
            return (.decision(text, confidence: c), day)
        }
        switch crm {
        case .addContact(let n, let o, let r)?: return (.addContact(name: n, org: o, role: r), nil)
        case .addDeal(let n, let o, let l)?: return (.addDeal(title: n, org: o, lead: l), nil)
        case .stage(let q, let st, let sure)?: return (.stage(q, st, sure: sure), nil)
        case .applied(let p)?: return (.applied(p), day)
        case .appStatus(let q, let st)?: return (.appStatus(q, st), nil)
        case .track(let p, let d)?: return (.track(p, due: d), nil)
        case .deadline(let p, let w)?: return (.deadline(p, w), nil)
        default: break
        }
        if let g = Self.logCue.groups(t), let body = g[4], !Self.notLogging.matches(t) {
            let inner = Self.plain(body).text
            if let x = parse(inner) { switch x.what { case .expense, .interaction, .theyCalled, .decision, .stage: return x; default: break } }
            if let cue = g[1]?.lowercased(), g[2] == nil, cue != "log" || body.split(separator: " ").count < 3 { return nil }
            return (.note(Self.down.removing(from: body)), nil)
        }
        return nil
    }
}
