import Foundation

/// "What time is it?", "aaj kya tareekh hai?", "how many days until Friday?": answered from the clock and the calendar, without a model and without
/// a data file. Matched on the whole sentence, so "what time is the meeting" or "remind me what day it is" is never taken.
public struct ClockFacts: Sendable {
    let now: Date, calendar: Calendar, resolver: TimeResolver
    public init(now: Date, timeZone: TimeZone) { self.now = now; resolver = TimeResolver(timeZone: timeZone); calendar = resolver.calendar }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: "^(?:" + p + ")$") }
    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : (s as NSString).substring(with: m.range(at: $0)) }
    }

    /// Lower case, no punctuation, without the name, greetings and politeness around the question.
    static func plain(_ raw: String) -> String {
        var t = raw.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        t = t.replacingOccurrences(of: "what's", with: "what is").replacingOccurrences(of: "whats ", with: "what is ").replacingOccurrences(of: "o'clock", with: "").replacingOccurrences(of: "today's", with: "todays").replacingOccurrences(of: "tomorrow's", with: "tomorrows").replacingOccurrences(of: "yesterday's", with: "yesterdays")
            .replacingOccurrences(of: #"\b([ap])\.\s?m\b\.?"#, with: "$1m", options: .regularExpression)
            .replacingOccurrences(of: #"[.,!?;।"]+(?=\s|$)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        t = t.replacingOccurrences(of: #"^(?:(?:hey|hi|hello|ok|okay|so|and|um+|uh+|please|jarvis|by the way|btw|quick question|sorry|yaar|bhai|arre|zara|suno|also|now|wait|जार्विस) )+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"^(?:(?:can|could|would|will) (?:you|i|u) |(?:please|just|quickly|kindly) |(?:tell|give|remind|get|know|have|check|see) (?:me )?(?=(?:what|which|the|todays|a|kitn|time|date|current|how) ?)|let me know |do you (?:know|have|happen to know) |any idea |i (?:want|need) (?:to know )?)+"#, with: "", options: .regularExpression)
        return t.replacingOccurrences(of: #"(?: (?:please|jarvis|thanks|thank you|yaar|bhai|sir|na|zara|for me|exactly|जार्विस))+$"#, with: "", options: .regularExpression)
    }

    private static let nowWords = #"(?: (?:now|right now|currently|at the moment|abhi|here))?"#
    private static let time = rx(#"(?:what time is it|what time it is|what is the (?:current |exact )?time(?: is)?|what the time is|(?:the |current |the current )?time(?: is it| check| it is)?|got the time|have you got the time|the time)"# + nowWords
        + #"|how late is it|(?:abhi |ab )?(?:kitne|kitna|kitni) (?:baje|baja|baj|bje)(?: (?:gaye|gaya|gye|rahe|raha))?(?: (?:hai|hain|he|h|ho|hue|hua))*(?: abhi)?|(?:abhi |ab )?(?:time|samay|waqt|vaqt) (?:kya|kitna)(?: (?:hai|he|h|hua|ho|gaya|raha|chal))*(?: abhi)?|(?:abhi |ab )?kya (?:time|samay|waqt)(?: (?:hai|he|h|hua|ho|gaya|raha|chal))*(?: abhi)?|(?:abhi (?:ka )?)?(?:time|samay) (?:batao|bata do|bata|bataiye|batana)|(?:अभी )?(?:कितने बजे|कितना बजा|कितने बज)(?: (?:हैं|है|रहे|गए))*|(?:अभी )?(?:समय|टाइम|वक्त) क्या(?: (?:है|हुआ|हो|रहा))*"#)
    private static let day = rx(#"(?:what|which) day (?:is it|it is|is today|today is|of the week is (?:it|today))(?: today| now)?|what is (?:the day|today)(?: today)?|(?:what )?day (?:is it )?today|todays day|(?:aaj |aj )(?:kaun ?sa|konsa|kya|kon sa) (?:din|day|vaar|war)(?: (?:hai|he|h))?|(?:aaj |aj )(?:ka )?(?:din|day) (?:kya|kaun ?sa|konsa)(?: (?:hai|he|h))?|(?:aaj |aj )kya hai din|आज (?:कौन सा|क्या) (?:दिन|वार)(?: है)?"#)
    private static let date = rx(#"(?:what|which) date (?:is it|it is|is today|today is)(?: today| now)?|what is (?:the |todays |the current |current )?date(?: today| is| now| is today)?|(?:what )?todays date(?: is)?(?: what)?|the date(?: today)?|date(?: today| please)?|what the date is(?: today)?|(?:aaj |aj )(?:ki |ka )?(?:date|tareekh|tarikh|taareekh|tarik)(?: (?:kya|kaun ?si|konsi|batao|bata do))?(?: (?:hai|he|h))?|(?:aaj |aj )(?:kya|kaun ?si|konsi|kon si) (?:date|tareekh|tarikh|taareekh)(?: (?:hai|he|h))?|(?:date|tareekh|tarikh) (?:kya|batao)(?: (?:hai|he|h))?(?: aaj)?|आज (?:की )?(?:क्या |कौन सी )?(?:तारीख|डेट)(?: क्या)?(?: है)?"#)
    private static let both = rx(#"(?:what is )?(?:the |todays |current |the current )?(?:date|day) and (?:the )?time(?: is it| now| right now)?|(?:what is )?(?:the |current |the current )?time and (?:the )?(?:date|day)(?: is it| now| today)?|what (?:day|date) and time is it(?: now)?|what is the day and (?:the )?date(?: today)?|(?:day and date|date and day)(?: today)?"#)
    private static let month = rx(#"(?:what|which) month is (?:it|this)(?: now)?|what is the (?:current )?month|(?:abhi |ye |yeh )?(?:kaun ?sa|konsa) (?:mahina|month)(?: chal raha)?(?: hai)?"#)
    private static let year = rx(#"(?:what|which) year is (?:it|this)(?: now)?|what is the (?:current )?year|(?:abhi |ye |yeh )?(?:kaun ?sa|konsa) (?:saal|year)(?: chal raha)?(?: hai)?"#)
    private static let week = rx(#"(?:what|which) week (?:number )?(?:is (?:it|this)|of the year is (?:it|this))|what is the (?:current )?week number"#)
    private static let near = rx(#"(?:what|which) (?:day|date) (?:is|was|will it be|will be|was it|is it) (the day after tomorrow|day after tomorrow|the day before yesterday|day before yesterday|tomorrow|yesterday)|what is (tomorrow|yesterday)s? (?:day|date)|what is the (?:day|date) (tomorrow|yesterday)|(tomorrow|yesterday)s (?:day|date)|what (?:is|was) (tomorrow|yesterday)"#)
    private static let kal = rx(#"kal (?:kaun ?sa|konsa|kya|kaun ?si|konsi) (?:din|day|date|tareekh|tarikh)(?: (hai|he|h|hoga|hogi|tha|thi))?"#)
    private static let isIt = rx(#"is (?:it|today) (?:a )?(monday|tuesday|wednesday|thursday|friday|saturday|sunday)(?: today)?|(?:aaj |aj )(monday|tuesday|wednesday|thursday|friday|saturday|sunday) (?:hai|he|h)(?: kya)?|(?:kya )(?:aaj |aj )(monday|tuesday|wednesday|thursday|friday|saturday|sunday) (?:hai|he|h)"#)
    private static let when = #"(christmas|new year|new years day|(?:next |this )?(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)|(?:the )?\d{1,2}(?:st|nd|rd|th)?(?: (?:of )?[a-z]{3,9})?|[a-z]{3,9} (?:the )?\d{1,2}(?:st|nd|rd|th)?)"#
    private static let dayOf = rx(#"(?:what|which) (?:day|date)(?: of the week)? (?:is|does|will|was)(?: it)?(?: on)? "# + when + #"(?: (?:be|fall|fall on|fall on this year|this year|on))?"#)
    private static let until = rx(#"(?:how many|kitne) days (?:are |is )?(?:left |there |are there )?(?:until|till|to|before|for) "# + when)
    private static let place = rx(#"(?:what time is it|what is the (?:current )?time|(?:the |current )?time|what time it is)(?: right now| now)? in ([a-z .]{2,30}?)(?: (?:now|right now|currently))?|([a-z ]{2,30}?) (?:mein|me) (?:abhi )?(?:time kya|kya time|kitne baje|kitna baja)(?: (?:hai|hain|he|h|hua|ho|raha))*"#)

    /// nil: not such a question.
    public func answer(_ raw: String) -> String? {
        guard raw.count <= 120 else { return nil }
        let t = Self.plain(raw)
        guard !t.isEmpty else { return nil }
        func hit(_ r: NSRegularExpression) -> [String]? { Self.groups(r, t) }
        if hit(Self.time) != nil { return "It is \(clock(now, calendar.timeZone))." }
        if hit(Self.both) != nil { return t.contains("time") ? "It is \(clock(now, calendar.timeZone)) on \(long(now))." : "Today is \(long(now))." }
        if hit(Self.day) != nil || hit(Self.date) != nil { return "Today is \(long(now))." }
        if hit(Self.month) != nil { return "It is \(text(now, "MMMM yyyy"))." }
        if hit(Self.year) != nil { return "It is \(text(now, "yyyy"))." }
        if hit(Self.week) != nil {
            var iso = Calendar(identifier: .iso8601); iso.timeZone = calendar.timeZone
            return "It is week \(iso.component(.weekOfYear, from: now))."
        }
        if let g = hit(Self.near), let w = g.dropFirst().first(where: { !$0.isEmpty }) {
            let n = w.contains("day after") ? 2 : w.contains("day before") ? -2 : w == "tomorrow" ? 1 : -1
            return shifted(n)
        }
        // "Kal" is tomorrow and yesterday. Only the verb tells.
        if let g = hit(Self.kal) { return shifted(g[1].hasPrefix("th") ? -1 : 1) }
        if let g = hit(Self.isIt), let d = g.dropFirst().first(where: { !$0.isEmpty }) {
            return (text(now, "EEEE").lowercased() == d ? "Yes, today is " : "No, today is ") + long(now) + "."
        }
        if let g = hit(Self.dayOf), let d = day(g[1]) { return "\(text(d, "d MMMM yyyy")) is a \(text(d, "EEEE"))." }
        if let g = hit(Self.until), let d = day(g[1]) {
            let n = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: d)).day ?? 0
            return n == 0 ? "That is today." : "\(n) day\(n == 1 ? "" : "s"), until \(long(d))."
        }
        if let g = hit(Self.place), let (name, zone) = Self.zone(g.dropFirst().first(where: { !$0.isEmpty }) ?? "") {
            var there = calendar; there.timeZone = zone
            let same = there.dateComponents([.year, .month, .day], from: now) == calendar.dateComponents([.year, .month, .day], from: now)
            return "It is \(clock(now, zone))\(same ? "" : " on \(text(now, "EEEE", zone))") in \(name)."
        }
        return nil
    }

    private func shifted(_ n: Int) -> String? {
        guard let d = calendar.date(byAdding: .day, value: n, to: now) else { return nil }
        return "\(n == 1 ? "Tomorrow is" : n == -1 ? "Yesterday was" : n > 0 ? "The day after tomorrow is" : "The day before yesterday was") \(long(d))."
    }
    /// A named day from today on.
    private func day(_ said: String) -> Date? {
        let s = said.hasPrefix("christmas") ? "25 december" : said.hasPrefix("new year") ? "1 january" : said
        let today = calendar.startOfDay(for: now)
        if s == text(now, "EEEE").lowercased() { return today }
        // "The 25th" and "the 25 of december" both need the form the resolver reads.
        let form = Int(s) != nil ? "the \(s)th" : s.range(of: #"^\d{1,2}(?:st|nd|rd|th)$"#, options: .regularExpression) != nil ? "the \(s)" : s
        guard resolver.extract(from: form).rest.isEmpty else { return nil }
        let words = form.replacingOccurrences(of: #"\d+(?:st|nd|rd|th)?"#, with: "", options: .regularExpression)
        // Today's own date counts as today, not as next year.
        if Int(form.filter(\.isNumber)) == calendar.component(.day, from: now), words.contains(text(now, "MMM").lowercased()) || words.trimmingCharacters(in: .whitespaces) == "the" { return today }
        return resolver.resolve(form, now: now).map { calendar.startOfDay(for: $0.date) }
    }
    private func text(_ d: Date, _ format: String, _ zone: TimeZone? = nil) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = calendar; f.timeZone = zone ?? calendar.timeZone; f.dateFormat = format
        return f.string(from: d)
    }
    private func long(_ d: Date) -> String { text(d, "EEEE, d MMMM yyyy") }
    private func clock(_ d: Date, _ zone: TimeZone) -> String { text(d, "h:mm a", zone).lowercased() }

    // MARK: places

    private static let aliases = ["india": "Asia/Kolkata", "delhi": "Asia/Kolkata", "new delhi": "Asia/Kolkata", "mumbai": "Asia/Kolkata", "bangalore": "Asia/Kolkata", "bengaluru": "Asia/Kolkata", "hyderabad": "Asia/Kolkata", "chennai": "Asia/Kolkata", "pune": "Asia/Kolkata",
        "san francisco": "America/Los_Angeles", "sf": "America/Los_Angeles", "california": "America/Los_Angeles", "la": "America/Los_Angeles", "seattle": "America/Los_Angeles", "palo alto": "America/Los_Angeles", "boston": "America/New_York", "washington": "America/New_York", "miami": "America/New_York",
        "nyc": "America/New_York", "austin": "America/Chicago", "texas": "America/Chicago", "uk": "Europe/London", "the uk": "Europe/London", "england": "Europe/London", "germany": "Europe/Berlin", "munich": "Europe/Berlin", "france": "Europe/Paris", "spain": "Europe/Madrid",
        "netherlands": "Europe/Amsterdam", "the netherlands": "Europe/Amsterdam", "japan": "Asia/Tokyo", "china": "Asia/Shanghai", "beijing": "Asia/Shanghai", "uae": "Asia/Dubai", "abu dhabi": "Asia/Dubai", "tel aviv": "Asia/Jerusalem", "israel": "Asia/Jerusalem", "geneva": "Europe/Zurich", "utc": "UTC", "gmt": "UTC"]
    private static let cities: [String: String] = Dictionary(TimeZone.knownTimeZoneIdentifiers.compactMap { id in
        id.contains("/") ? id.split(separator: "/").last.map { ($0.replacingOccurrences(of: "_", with: " ").lowercased(), id) } : nil }, uniquingKeysWith: { a, _ in a })
    private static func zone(_ raw: String) -> (String, TimeZone)? {
        let p = raw.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        guard let id = aliases[p] ?? cities[p], let z = TimeZone(identifier: id) else { return nil }
        return (p.count <= 3 ? p.uppercased() : p.split(separator: " ").map { $0 == "the" ? "the" : $0 == "uk" ? "UK" : $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " "), z)
    }
}
