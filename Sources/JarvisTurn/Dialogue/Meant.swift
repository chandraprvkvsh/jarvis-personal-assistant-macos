import Foundation
import JarvisCore
import JarvisScheduler

/// Words that point at the sentence before: "remind me to call him", "how many days away is that". Rules only, and nothing is guessed: with two
/// names or two dates nothing comes back, and the question is asked as before.
enum Meant {
    private static let order = Rx(#"(?i)^(?:(?:and|so|also|ok|okay|please|jarvis|hey|(?:can|could) you)[, ]+)*(?:remind me|don'?t let me forget|set (?:a|me a) reminder)\b[^?]*?\b(him|her)\b"#)
    /// "Call her mother": somebody else.
    private static let owned = Rx(#"(?i)\bher (?!(?:on|at|by|in|back|up|about|after|before|for|to|today|tomorrow|tonight|this|next|every|again|when|and|then|now|later|soon|please|that|the|a)\b)\w"#)
    private static let pronoun = Rx(#"(?i)\b(?:him|her)\b"#)
    private static let place = Rx(#"(?i)(?:^|\s)(?:in|at|(?:moved?|moving|went|going|go|flew|flying|shifted|shifting|travel\w*|back) to)$"#)
    private static let noName: Set<String> = Set("i i'm i've i'll i'd he she it we they you this that there these those what when where who why how my our his her their your the a an some any everyone everybody nobody someone somebody nothing everything work life today tomorrow yesterday tonight monday tuesday wednesday thursday friday saturday sunday january february march april may june july august september october november december yes no ok okay and but so also just maybe well hey hi jarvis please have has had been feeling missing not still really honestly mom mum dad god diwali holi christmas eid english hindi wellbeing momentum vitalis google whatsapp india".split(separator: " ").map(String.init))

    /// The sentence with the one name that was said right before it in place of "him". nil: no such order, or nobody or more than one was named.
    static func person(in raw: String, before: String?) -> String? {
        guard let before, raw.count <= 200, order.matches(raw), !owned.matches(raw), names(in: raw).isEmpty, let name = names(in: before).sole else { return nil }
        return pronoun.removing(from: raw, with: name)
    }
    /// "I've been missing Imran lately": the recogniser writes names with a capital. The place somebody lives in is none.
    static func names(in s: String) -> [String] {
        var out: [String] = [], run: [String] = [], before = ""
        let words = s.replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).map(String.init)
        func close() { if !run.isEmpty, !place.matches(before) { let n = run.joined(separator: " "); if !out.contains(n) { out.append(n) } }; run = [] }
        for (i, w) in words.enumerated() {
            let ended = w.last.map { ",.;:!?".contains($0) } ?? false
            var core = w.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?\"()"))
            if core.hasSuffix("'s") { core = String(core.dropLast(2)) }
            // "GST" is no person.
            let isName = core.count > 1 && core.first!.isUppercase && core.dropFirst().allSatisfy { $0.isLowercase } && !noName.contains(core.lowercased())
            if isName { if run.isEmpty { before = words[..<i].suffix(2).joined(separator: " ") }; run.append(core); if ended || w.hasSuffix("'s") { close() } } else { close() }
        }
        close()
        return out
    }

    private static let howFar = Rx(#"^(?:(?:and|so|ok|okay|jarvis|then)[, ]+)*(?:how many (?:more )?(?:days|weeks) (?:(?:away|off|left|more) )?(?:is (?:that|it)|are (?:there|left)(?: (?:to|until|till) (?:that|then|it))?|(?:until|till|to) (?:that|then|it))(?: (?:from (?:now|today)|away|off))?|how (?:far|long) (?:(?:away|off) )?(?:is (?:that|it)(?: (?:away|off|from (?:now|today)))?|(?:until|till) (?:that|then|it))|(?:us ?(?:mein|me|ko) |abhi )?kitne din (?:baa?ki|bache|reh gaye|door)(?: (?:hai|hain))?)$"#)
    static func asksHowFar(_ raw: String) -> Bool { howFar.matches(SpokenForms.plain(raw).text) }
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let month = #"(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"#
    private static let dayFirst = try! NSRegularExpression(pattern: #"\b(\d{1,2})(?:st|nd|rd|th)?(?: of)? "# + month + #"\b(?:,? (\d{4})\b)?"#, options: [.caseInsensitive])
    private static let monthFirst = try! NSRegularExpression(pattern: #"\b"# + month + #" (\d{1,2})(?:st|nd|rd|th)?\b(?:,? (\d{4})\b)?"#, options: [.caseInsensitive])
    private static let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    private static let weekday = try! NSRegularExpression(pattern: #"(?<!\blast )\b((?:sun|mon|tues|wednes|thurs|fri|satur)day)\b(?! was\b)"#, options: [.caseInsensitive])
    static func daysTo(theDateIn text: String, now: Date, zone: TimeZone) -> String? {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let all = NSRange(text.startIndex..., in: text)
        func g(_ m: NSTextCheckingResult, _ i: Int) -> String { Range(m.range(at: i), in: text).map { String(text[$0]) } ?? "" }
        var found: [(Int, Int, Int?)] = dayFirst.matches(in: text, range: all).map { (Int(g($0, 1)) ?? 0, (months.firstIndex(of: g($0, 2).lowercased().prefix(3).description) ?? -1) + 1, Int(g($0, 3))) }
        if found.isEmpty { found = monthFirst.matches(in: text, range: all).map { (Int(g($0, 2)) ?? 0, (months.firstIndex(of: g($0, 1).lowercased().prefix(3).description) ?? -1) + 1, Int(g($0, 3))) } }
        let today = cal.startOfDay(for: now)
        // "Your next appointment is on Wednesday at 11 AM."
        if found.isEmpty {
            let days = Set(weekday.matches(in: text, range: all).compactMap { names.firstIndex(of: g($0, 1).lowercased()) })
            guard let w = days.first, days.count == 1 else { return nil }
            let n = (w + 1 - cal.component(.weekday, from: today) + 7) % 7
            return names[w].capitalized + (n == 0 ? " is today." : n == 1 ? " is tomorrow." : " is \(n) days away.")
        }
        guard let (d, m, y) = found.first, found.allSatisfy({ $0 == (d, m, y) }) else { return nil }
        let this = cal.component(.year, from: now)
        func date(_ year: Int) -> Date? { cal.date(from: DateComponents(year: year, month: m, day: d)).flatMap { cal.component(.day, from: $0) == d ? $0 : nil } }
        guard let on = y.map(date) ?? (this...(this + 8)).lazy.compactMap(date).first(where: { $0 >= today }), let n = cal.dateComponents([.day], from: today, to: on).day else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = y == nil ? "d MMMM" : "d MMMM yyyy"
        return "\(f.string(from: on)) " + (n == 0 ? "is today." : n == 1 ? "is tomorrow." : n > 0 ? "is \(n) days away." : n == -1 ? "was yesterday." : "was \(-n) days ago.")
    }
}
