import Foundation

public struct SpendingAsk: Equatable, Sendable {
    /// What for, in small letters. nil: everything.
    public var on: String?
    public var from: Date, to: Date?
    /// "today", "in the last 7 days": said back, so that the user hears which days were counted.
    public var when: String
    /// Read from "what did X cost", which may be no question about the user's own money.
    public var isGuess = false
    /// The user named the days.
    public var dated: Bool

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func g(_ r: NSRegularExpression, _ s: String) -> [String?]? { JournalRouter.g(r, s) }
    private static let question = rx(#"^(?:(?:and|so|ok|okay|hey|then|but|jarvis|please|tell me|(?:can|could) you tell me|what about the money|how about the money|what about money)[, ]+)*(?:(?:what|how much)(?:'s| is| was| have| did| do| has| money| of it| cash| all)*(?: (?:i|we|been|the|my|total|in total))*(?: (?:already|actually|really))? (?:spen[dt]|blown?|blew|burn(?:t|ed)?|spending|paid)\b|(?:how much|what)(?:'s| is| has)? (?:(?:money|cash|of (?:it|my money|the money)) )?(?:has |have |did )?(?:i pay(?= (?:for|on|this|last|in|today|yesterday)\b|$)|(?:gone?|went) (?:on|for|to|towards)\b)|(?:kitna|kitne|kitni)\b.*\b(?:kharch\w*|gaya|gaye|lag[ae])\b)"#)
    /// Money that is still to come, or that somebody else has.
    private static let other = rx(#"\b(?:should|will|would|going to|need to|have to|budget|(?:was|were|been|get|got|be)(?: (?:i|we))? paid|in (?:january|february|march|april|may|june|july|august|september|october|november|december)|(?:last|this) (?:year|quarter)|per (?:day|week|month|seat|user)|time|hours?|minutes?|days? (?:did|have) i spen[dt])\b"#)
    private static let thing = rx(#"\b(?:on|for|towards)\s+(?:the |my |our |a |an )?([a-z][a-z' -]{1,40}?)\s*$"#)
    private static let period = rx(#"\s*\b(?:(?:in|over|during|for|on|since)\s+)?(?:the\s+)?(?:(?:last|past)\s+(\d{1,3}|two|three|four|five|six|seven|ten)\s+days|(this|last|past)\s+(week|month)|(today|yesterday|aaj|kal|so far)|((?:last\s+)?(?:mon|tues|wednes|thurs|fri|satur|sun)day)|(week|month))\b\s*"#)
    private static let span = rx(#"\b(?:last|past) (\d{1,2}|two|three|four|five|six|seven|ten) (weeks?|months?)\b"#)
    private static let numbers = ["two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "ten": 10]
    static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// "What did the team dinner cost us", "how much was the cab": one thing.
    private static let cost = rx(#"^(?:(?:and|so|ok|okay|hey|jarvis|please|tell me)[, ]+)*(?:(?:what|how much) (?:did|does|has) (?:the |my |our |that )?(.+?) costs?(?: (?:me|us))?|how much (?:was|were) (?:the |my |our |that )?(.+?))(?:$|,? (?:and|again)\b.*$)"#)

    private static let both = rx(#"^(?:the |my )?((?!what|how)[a-z]+(?: [a-z]+)? and (?:the |my )?[a-z]+(?: [a-z]+)?), (?:what|how much)\b.*\b(?:add up|come to|together|total|cost)\b"#)

    /// nil: no question about money that was spent.
    public static func parse(_ raw: String, now: Date, timeZone: TimeZone) -> SpendingAsk? {
        let t = raw.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        if let what = one(t) { var a = read("", now: now, timeZone: timeZone, days: 7); a.on = what; a.isGuess = true; return a }
        guard g(question, t) != nil, g(other, t) == nil else { return nil }
        return read(t, now: now, timeZone: timeZone, days: 7)
    }
    private static func one(_ t: String) -> String? {
        guard let c = g(cost, t), let what = c[1] ?? c[2], what.split(separator: " ").count <= 4, g(period, what) == nil, g(other, t) == nil else { return nil }
        return what
    }
    /// The same for a sentence already known to ask. `days`: what is counted when no day was named.
    public static func read(_ raw: String, now: Date, timeZone: TimeZone, days: Int) -> SpendingAsk {
        // "So far this month": the month says which days.
        var t = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?,")).replacingOccurrences(of: #"\bso far (?=(?:this|today|since)\b)|(?<=\w) so far$"#, with: "", options: .regularExpression)
        // "The last two weeks" is a number of days.
        if let m = g(span, t), let all = m[0], let n = m[1].flatMap({ Int($0) ?? numbers[$0] }), let unit = m[2] {
            t = t.replacingOccurrences(of: all, with: "last \(min(n * (unit.hasPrefix("week") ? 7 : 30), 999)) days")
        }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone; cal.firstWeekday = 2
        let today = cal.startOfDay(for: now)
        func back(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: today) ?? today }
        var ask = SpendingAsk(on: nil, from: now.addingTimeInterval(-Double(days) * 86400), to: nil, when: "in the last \(days) days", dated: false)
        if days == 1 { ask.from = today; ask.when = "today" }
        if let p = g(period, t) {
            ask.dated = true
            if let n = p[1].flatMap({ Int($0) ?? numbers[$0] }), n > 0 { ask.from = back(n - 1); ask.when = "in the last \(n) days" }
            else if let which = p[2], let unit = p[3] {
                if unit == "month" {
                    let start = cal.dateInterval(of: .month, for: now)?.start ?? today
                    if which == "this" { ask.from = start; ask.when = "this month" } else { ask.from = cal.date(byAdding: .month, value: -1, to: start) ?? start; ask.to = start; ask.when = "last month" }
                } else if which == "last" {
                    let start = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? today
                    ask.from = cal.date(byAdding: .day, value: -7, to: start) ?? start; ask.to = start; ask.when = "last week"
                } else { ask.from = now.addingTimeInterval(-7 * 86400); ask.when = "in the last 7 days" }
            } else if let d = p[4] {
                if d == "yesterday" || d == "kal" { ask.from = back(1); ask.to = today; ask.when = "yesterday" } else if d == "so far" { ask.dated = false } else { ask.from = today; ask.when = "today" }
            } else if let said = p[5], case let d = said.components(separatedBy: " ").last ?? said, let i = weekdays.firstIndex(of: d) {
                var n = (cal.component(.weekday, from: today) - 1 - i + 7) % 7
                if n == 0, said.hasPrefix("last") { n = 7 }
                ask.from = back(n); ask.to = back(n - 1); ask.when = n == 0 ? "today" : "on \(d.capitalized)"
            } else if p[6] == "month" { ask.from = now.addingTimeInterval(-30 * 86400); ask.when = "in the last 30 days" }
        }
        if ask.dated, let since = t.range(of: #"\bsince (?:the )?(?:last |this )?\w+"#, options: .regularExpression) { ask.to = nil; ask.when = String(t[since]).replacingOccurrences(of: "since the ", with: "since ") }
        if t.range(of: #"\byesterday and today\b|\btoday and yesterday\b"#, options: .regularExpression) != nil { ask.from = back(1); ask.to = nil; ask.when = "yesterday and today" }
        if let what = one(t) ?? g(both, t)?[1] { ask.on = what }
        let left = period.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: " ").trimmingCharacters(in: .whitespaces)
        if let w = g(thing, left)?[1], !["it", "that", "this", "all", "total", "everything", "what", "things", "stuff"].contains(w) { ask.on = w }
        return ask
    }

    /// Rupees are what an amount without a currency means to somebody who lives in India.
    static func home(_ tz: TimeZone) -> String { ["Asia/Kolkata", "Asia/Calcutta"].contains(tz.identifier) ? "INR" : "" }
    private static func stem(_ w: some StringProtocol) -> String { let w = String(w)
        // "groceries" and "grocery", "movies" and "movie".
        if w.count > 4, w.hasSuffix("ies") { return w.dropLast(3) + "y" }
        if w.count > 3, w.hasSuffix("ie") { return w.dropLast(2) + "y" }
        return w.count > 3 && w.hasSuffix("s") && !w.hasSuffix("ss") ? String(w.dropLast()) : w }
    static func fits(_ what: String, _ on: String) -> Bool {
        if on == "food" || on == "eating out" { return JournalRouter.food.firstMatch(in: what, range: NSRange(what.startIndex..., in: what)) != nil }
        // "The books and the cab": both.
        let both = on.components(separatedBy: " and ").map { $0.replacingOccurrences(of: "the ", with: "") }
        if both.count > 1, !what.lowercased().contains(on) { return both.contains { fits(what, $0) } }
        let have = Set(what.lowercased().split { !$0.isLetter && !$0.isNumber }.map(stem)), want = on.split { !$0.isLetter && !$0.isNumber }.map(stem)
        return !want.isEmpty && want.allSatisfy(have.contains)
    }
    /// The sum, how many entries, and what they were when there are few.
    public func answer(_ store: JournalStore, now: Date, timeZone: TimeZone) throws -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now
        let all = try store.expenses(limit: 5000).filter { $0.at < tomorrow && (on == nil || Self.fits($0.what, on!)) }
        var hits = all.filter { e in e.at >= from && to.map { e.at < $0 } ?? true }, when = when
        // One thing was asked about and no days: an older entry is a better answer than "nothing".
        if hits.isEmpty, on != nil, !dated { hits = all.filter { $0.at >= now.addingTimeInterval(-365 * 86400) }; if !hits.isEmpty { when = "in the last year" } }
        let about = on.map { "On \($0) \(when)" } ?? when.prefix(1).uppercased() + when.dropFirst()
        guard !hits.isEmpty else { return on.map { "Nothing is logged on \($0) \(when)." } ?? "No spending is logged \(when)." }
        let home = Self.home(timeZone), sums = Dictionary(grouping: hits) { $0.currency.isEmpty ? home : $0.currency }.mapValues { $0.reduce(0) { $0 + $1.amount } }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }
        return "\(about): " + sums.map { JournalRouter.moneyText($0.value, $0.key) }.joined(separator: " and ") + ", from \(hits.count) \(hits.count == 1 ? "entry" : "entries") (\(hits.prefix(4).map(\.what).joined(separator: ", "))\(hits.count > 4 ? " and more" : ""))."
    }
}
