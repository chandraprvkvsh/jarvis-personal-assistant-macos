import Foundation

struct TimeWords {
    private(set) var text: String
    private var said: [(plain: String, raw: String)] = []

    /// Something that is a time but cannot be read for certain ("5/6", "5 pm EST"). It makes the resolver refuse instead of guess.
    static let unreadable = "unreadabletime"

    init(_ s: String) {
        text = TakenBack.times(in: s.replacingOccurrences(of: "’", with: "'"))
        let lowered = text.lowercased()
        for r in Self.rules where r.only.map({ Self.hit($0, lowered) }) ?? true { apply(r) }
    }

    /// The user's words for a piece of `text`.
    func raw(_ s: String) -> String {
        var t = s
        for (plain, raw) in said.reversed() where plain != raw {
            if let r = t.range(of: #"(?<![\w:])"# + NSRegularExpression.escapedPattern(for: plain) + #"(?![\w:])"#, options: [.regularExpression, .caseInsensitive]) { t.replaceSubrange(r, with: raw) }
        }
        return t
    }

    // MARK: rules

    private struct Rule { let rx: NSRegularExpression; let only: NSRegularExpression?; let to: (Groups) -> String? }
    struct Groups {
        let m: NSTextCheckingResult, s: NSString
        subscript(_ i: Int) -> String { i >= m.numberOfRanges || m.range(at: i).location == NSNotFound ? "" : s.substring(with: m.range(at: i)).trimmingCharacters(in: .whitespaces) }
        var before: String { s.substring(to: m.range.location) }
        var after: String { s.substring(from: m.range.location + m.range.length) }
    }
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func hit(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    private static func rule(_ p: String, only: String? = nil, _ to: @escaping (Groups) -> String?) -> Rule { Rule(rx: rx(p), only: only.map(rx), to: to) }

    private mutating func apply(_ r: Rule) {
        let ns = text as NSString
        var out = "", at = 0, new: [(String, String)] = []
        for m in r.rx.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let to = r.to(Groups(m: m, s: ns)) else { continue }
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at)) + to
            at = m.range.location + m.range.length
            new.append((to.trimmingCharacters(in: .whitespaces), raw(ns.substring(with: m.range)).trimmingCharacters(in: .whitespaces)))
        }
        guard !new.isEmpty else { return }
        text = out + ns.substring(from: at)
        said += new.filter { !$0.0.isEmpty }.map { (plain: $0.0, raw: $0.1) }
    }

    /// Cuts at any of `cuts`, but never inside a time: "in an hour and a half" is one piece.
    static func pieces(_ s: String, _ cuts: [String]) -> [String] {
        let safe = NSMutableString(string: s)
        for r in glued { for m in r.matches(in: safe as String, range: NSRange(location: 0, length: safe.length)).reversed() {
            safe.replaceOccurrences(of: "and", with: "\u{E002}", options: .caseInsensitive, range: m.range)
        } }
        return cuts.reduce([safe as String]) { a, c in a.flatMap { $0.components(separatedBy: c) } }.map { $0.replacingOccurrences(of: "\u{E002}", with: "and") }
    }
    private static let glued = [rx("\\b" + length + "\\b"), rx("\\bbetween " + hour + #"(?::\d\d)?(?: ?[ap]m)? and "#), rx("\\b(?:at|by) " + hour + #"(?::\d\d)?(?: ?[ap]m)? and (?:at |by )?"# + hour + #"\b(?= ?(?:[ap]m)?(?:$|[.,;!?]| tomorrow| today| on\b))"#)]

    // MARK: numbers

    private static let small = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
    private static let hindi = ["ek": 1, "do": 2, "teen": 3, "char": 4, "chaar": 4, "paanch": 5, "panch": 5, "che": 6, "chhe": 6, "chheh": 6, "cheh": 6, "chhah": 6, "saat": 7, "aath": 8, "nau": 9, "das": 10, "dus": 10, "gyarah": 11, "gyaarah": 11, "gyara": 11, "gyaara": 11, "gyarha": 11, "bara": 12, "baara": 12, "barah": 12, "baarah": 12,
                                "pandrah": 15, "bees": 20, "pachees": 25, "tees": 30, "chalis": 40, "paintalis": 45, "pachaas": 50]
    /// "twenty five", "7", "a couple of", "paanch"
    static func number(_ w: String) -> Double? {
        let l = w.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if let d = Double(l) { return d }
        if let i = small.firstIndex(of: l) { return Double(i + 1) }
        if let h = hindi[l] { return Double(h) }
        if ["a", "an", "the"].contains(l) { return 1 }
        if l.hasPrefix("a couple") { return 2 }
        if l == "a few" { return 3 }
        let p = l.split(separator: " ").map(String.init)
        guard let t = tens[p.first ?? ""] else { return nil }
        if p.count == 1 { return Double(t) }
        return p.count == 2 ? small.prefix(9).firstIndex(of: p[1]).map { Double(t + $0 + 1) } : nil
    }
    private static func int(_ w: String) -> Int? { number(w).map(Int.init) }
    private static func clock(_ h: Int, _ m: Int) -> String { "\(h):" + (m < 10 ? "0" : "") + "\(m)" }
    /// `m` minutes before the hour `h`, with the am or pm that belongs to `h`.
    private static func to(_ h: Int, _ m: Int, _ half: String) -> String {
        var x = half.lowercased(); if h == 12, !x.isEmpty { x = x == "am" ? "pm" : "am" }
        return clock(h == 1 ? 12 : h == 0 ? 23 : h - 1, 60 - m) + (x.isEmpty ? "" : " " + x)
    }

    private static let ones = small.prefix(9).joined(separator: "|")
    private static let words = "(?:twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)(?:[ -](?:" + ones + "))?|" + small.reversed().joined(separator: "|")
    private static let hour = "(?:\\d{1,2}|" + small.prefix(12).reversed().joined(separator: "|") + ")"
    private static let num = #"(?:\d+(?:\.\d+)?|a couple(?: of)?|a few|"# + words + "|an?)"
    private static let hnum = "(?:\\d{1,2}|" + hindi.keys.sorted { $0.count > $1.count }.joined(separator: "|") + "|" + small.prefix(12).reversed().joined(separator: "|") + ")"
    private static let unit = #"(?:sec(?:ond)?s?|min(?:ute)?s?|hours?|hrs?|days?|weeks?|fortnights?|months?)"#
    private static let part = #"(?:\band (?:an? )?(?:half|quarter)\b)"#
    private static let special = #"(?:(?:a )?half[ -](?:an? |of an )?(?:hour|minute)|(?:a )?quarter (?:of an )?hour|(?:three|3)[ -]quarters of an hour)"#
    private static let single = "(?:" + num + "(?: " + part + ")?[ -]?" + unit + #"\b(?: "# + part + ")?|\\d+ ?h(?: ?\\d+ ?m)?|\\d+ ?m)"
    /// A length of time.
    static let length = "(?:" + special + "|" + single + "(?:,? (?:and )?" + single + ")?)"
    private static let singleRx = rx("(" + num + ")(?: (" + part + "))?[ -]?(" + unit + #")\b(?: ("# + part + "))?")
    private static let shortRx = rx(#"^(?:(\d+) ?h)?(?: ?(\d+) ?m)?$"#), wholeRx = rx("^" + length + "$")

    struct Length: Equatable {
        var seconds = 0.0, days = 0, months = 0
        /// In the order the resolver counts them: whole days and months keep the time of day.
        var plain: String? {
            if months > 0 { return days == 0 && seconds == 0 ? "\(months) months" : nil }
            if days > 0 { return seconds == 0 ? "\(days) days" : "\(Int(seconds) + days * 86400) seconds" }
            return seconds >= 1 ? "\(Int(seconds)) seconds" : nil
        }
    }
    /// "an hour and a half", "1 hour 20 minutes", "90 min". nil when the whole text is not a length.
    static func length(_ s: String) -> Length? {
        var t = s.lowercased().trimmingCharacters(in: .whitespaces)
        guard hit(wholeRx, t) else { return nil }
        if let m = shortRx.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) {
            let g = Groups(m: m, s: t as NSString); return Length(seconds: (Double(g[1]) ?? 0) * 3600 + (Double(g[2]) ?? 0) * 60)
        }
        for (p, r) in [(#"\b(?:three|3)[ -]quarters of an hour\b"#, "45 minutes"), (#"\b(?:a )?quarter (?:of an )?hour\b"#, "15 minutes"), (#"\b(?:a )?half[ -](?:an? |of an )?hour\b"#, "30 minutes"), (#"\b(?:a )?half[ -]a minute\b"#, "30 seconds")] {
            t = t.replacingOccurrences(of: p, with: r, options: .regularExpression)
        }
        var out = Length(), last = Double.infinity
        for m in singleRx.matches(in: t, range: NSRange(t.startIndex..., in: t)) {
            let g = Groups(m: m, s: t as NSString)
            guard var n = number(g[1]) else { return nil }
            let extra = g[2] + g[4]; if !extra.isEmpty { n += extra.contains("half") ? 0.5 : 0.25 }
            let u = g[3], size: Double = u.hasPrefix("s") ? 1 : u.hasPrefix("mi") ? 60 : u.hasPrefix("h") ? 3600 : u.hasPrefix("d") ? 86400 : u.hasPrefix("w") ? 604800 : u.hasPrefix("f") ? 1209600 : 2592000
            guard size < last, n > 0, n < 100_000 else { return nil }      // "2 hours 30 minutes", never "5 minutes 2 days"
            last = size
            if u.hasPrefix("mo") { guard n == n.rounded() else { return nil }; out.months += Int(n) }
            else if size >= 86400, (n * size / 86400) == (n * size / 86400).rounded() { out.days += Int(n * size / 86400) } else { out.seconds += n * size }
        }
        return last == .infinity ? nil : out
    }
    /// The first length anywhere in `s`, and the text without it.
    static func firstLength(in s: String) -> (length: Length, rest: String)? {
        guard let r = s.range(of: #"\b"# + length + #"\b"#, options: [.regularExpression, .caseInsensitive]), let l = length(String(s[r])) else { return nil }
        return (l, s.replacingCharacters(in: r, with: " "))
    }

    // MARK: the list

    private static let days = "(?:mon|tues|wednes|thurs|fri|satur|sun)day"
    private static let months = "jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?"
    private static let prep = "(?:at|by|before|around|until|till|@)"
    /// Written or already rewritten clock times.
    private static let time = #"(?:\d{1,2}:\d\d(?: ?[ap]m)?|\d{1,2} ?[ap]m|noon|midday|midnight)"#
    private static let anyTime = "(?:" + time + #"|\b(?:at|by) "# + hour + #"\b(?! ?(?:people|%|percent)))"#
    /// What may follow a bare hour. A noun there ("ten to five people") means it is no time.
    private static let ends = #"(?= ?(?:$|[,.;!?]|\b(?:am|pm|on|to|tomorrow|today|tonight|in|every|and|or|for|about|at|this|next|by|that|please|jarvis|remind|"# + days + #")\b))"#
    private static let ordinals: [String] = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth", "twentieth",
        "twenty first", "twenty second", "twenty third", "twenty fourth", "twenty fifth", "twenty sixth", "twenty seventh", "twenty eighth", "twenty ninth", "thirtieth", "thirty first"]
    private static let ordinal = "(?:" + ordinals.sorted { $0.count > $1.count }.map { $0.replacingOccurrences(of: " ", with: "[ -]") }.joined(separator: "|") + ")"
    private static func nth(_ s: String) -> String? { ordinals.firstIndex(of: s.lowercased().replacingOccurrences(of: "-", with: " ")).map { "\($0 + 1)th" } }
    private static let hindiDays = [("som", "monday"), ("mangal", "tuesday"), ("budh", "wednesday"), ("(?:guru|brihaspati|veer)", "thursday"), ("shukra?", "friday"), ("shani", "saturday"), ("ravi", "sunday")]

    private static let rules: [Rule] = {
        var r: [Rule] = []
        func add(_ p: String, only: String? = nil, _ to: @escaping (Groups) -> String?) { r.append(rule(p, only: only, to)) }
        // Spelling.
        add(#"(?<=\d|\d |[a-z] )([ap])\.? ?m\.(?!\w)|(?<=\d|\d |[a-z] )([ap])\. ?m\b"#) { " " + ($0[1] + $0[2]) + "m" }
        add("\\b(" + hour + #") ?o'? ?clock\b"#) { g in int(g[1]).map { clock($0, 0) } }
        add(#"\b(\d{1,2})\.([0-5]\d)(?= ?[ap]m\b)"#) { "\($0[1]):\($0[2])" }
        add("(?<=\\b" + prep + #" )(\d{1,2})\.([0-5]\d)\b(?! ?(?:hours?|hrs?|%|percent|rupees|rs|dollars|lakhs?|crores?|km|kg|\d))"#) { "\($0[1]):\($0[2])" }
        add(#"(?<=\d:\d\d|[ap]m)[ -]?ish\b"#) { _ in "" }
        add("\\b(?:(" + prep + ") )?(" + hour + ")[ -]?ish\\b") { g in (g[1].isEmpty ? "around " : g[1] + " ") + g[2] }

        // Hinglish. "Do" is a number only in front of "baje" and "ghante".
        let tail = #"(?: (?:mein|me|main|baad|ke baad|ke andar))"#
        add("\\b(?:sava|sawa) (" + hnum + #") baje\b"#) { g in int(g[1]).map { clock($0, 15) } }
        add("\\b(?:saadhe|sadhe|saade|sade) (" + hnum + #") baje\b"#) { g in int(g[1]).map { clock($0, 30) } }
        add("\\b(?:paune|pone) (" + hnum + #") baje\b"#) { g in int(g[1]).map { to($0, 15, "") } }
        add(#"\bdedh baje\b"#) { _ in "1:30" }
        add(#"\b(?:dhai|adhai|dhaai) baje\b"#) { _ in "2:30" }
        add("\\b(" + hnum + ") (?:bajke|bajkar|baj ke|baj kar) (" + hnum + #")(?: (?:minute|min))?\b"#) { g in int(g[1]).flatMap { h in int(g[2]).map { clock(h, $0) } } }
        add(#"\b(\d{1,2}:\d\d) baje\b"#) { $0[1] }
        add("\\b(" + hnum + #") baje\b"#) { g in int(g[1]).map { clock($0, 0) } }
        add(#"\b(?:ek )?(?:dedh|ded) ghante?"# + tail + "\\b") { _ in "in 5400 seconds" }
        add(#"\b(?:dhai|adhai|dhaai) ghante?"# + tail + "\\b") { _ in "in 9000 seconds" }
        add(#"\b(?:aadh[ae]|adh[ae]) ghant[ae]"# + tail + "\\b") { _ in "in 1800 seconds" }
        add(#"\b(?:pona|pauna|paune) ghant[ae]"# + tail + "\\b") { _ in "in 2700 seconds" }
        add(#"\b(?:sava|sawa) ghant[ae]"# + tail + "\\b") { _ in "in 4500 seconds" }
        add("\\b(?:saadhe|sadhe) (" + hnum + ") ghante" + tail + "\\b") { g in int(g[1]).map { "in \($0 * 3600 + 1800) seconds" } }
        add("\\b(" + hnum + ") (ghant[ae]|ghanton|minutes?|min|din|dino|hafte|hafta|mahine|mahina)" + tail + "\\b") { g in
            guard let n = int(g[1]) else { return nil }; let u = g[2].lowercased()
            return "in " + (u.hasPrefix("gh") ? "\(n * 3600) seconds" : u.hasPrefix("mi") ? "\(n * 60) seconds" : u.hasPrefix("d") ? "\(n) days" : u.hasPrefix("h") ? "\(n * 7) days" : "\(n) months")
        }
        add(#"\b(hafte|mahine) baad\b"#) { $0[1].lowercased() == "hafte" ? "in 7 days" : "in 1 months" }
        for (h, e) in hindiDays { add("\\b" + h + #"(?:va+r|wa+r)(?: ko)?\b"#) { _ in e } }
        add(#"\b(?:itva+r|itwa+r)(?: ko)?\b"#) { _ in "sunday" }
        add(#"\bagle (hafte|mahine)\b"#) { $0[1].lowercased() == "hafte" ? "next week" : "next month" }
        add("\\bagle (?=" + days + ")") { _ in "next " }
        add(#"\baaj raat(?: ko)?\b"#) { _ in "tonight" }
        add(#"\bkal(?: ko)?\b"#) { _ in "tomorrow" }
        add(#"\b(?:parso|parson|parsoon)(?: ko)?\b"#) { _ in "day after tomorrow" }
        add(#"\baaj\b"#) { _ in "today" }
        add(#"\b(?:subah|subha|savere|sawere)(?: ko| ke)?\b"#) { _ in "morning" }
        add(#"\b(?:dopahar|dopeher|dopahr)(?: ko| ke)?\b"#) { _ in "afternoon" }
        add(#"\bshaam(?: ko| ke)?\b|\bsham(?: ko\b|(?= \d| tak\b))"#) { _ in "evening" }
        add(#"\braat(?: ko| ke)?\b"#) { _ in "night" }
        // With its "on", or "22 tarikh caterer" would be a caterer of the 22nd.
        add(#"\b(\d{1,2}) (?:tareekh|tarikh|tarik)(?: ko)?\b"#) { ($0.after.range(of: #"^ (?:tak|se pehle)\b"#, options: .regularExpression) == nil ? "on " : "") + "the \($0[1])th" }
        let dayish = "(?:tomorrow|today|tonight|" + days + "|the \\d+th|next week|next month)"
        add("\\b((?:" + dayish + "(?: (?:morning|evening|night|afternoon))? )?" + time + "|" + dayish + ") (?:ko )?(?:tak|se pehle)\\b") { "by \($0[1])" }
        add("(?<=\\d\\d|day|morrow) ko\\b", only: #"\b(?:karna|kar|dena|bhejna|lena|remind|call)\b"#) { _ in "" }

        // Minutes around the hour.
        add("\\b(?:a )?(half|quarter) (past|after|to|till|before) (" + hour + ")(?: ?([ap]m)\\b|\\b)") { g in
            guard let h = int(g[3]), h <= 23 else { return nil }
            let m = g[1].lowercased() == "half" ? 30 : 15, back = ["to", "till", "before"].contains(g[2].lowercased())
            return back ? (m == 15 ? to(h, 15, g[4]) : nil) : clock(h, m) + (g[4].isEmpty ? "" : " " + g[4])
        }
        add("(?<=\\b" + prep + " )half (" + hour + ")\\b" + ends) { g in int(g[1]).map { clock($0, 30) } }
        add("\\b(?:(" + prep + ") )?(\\d{1,2}|" + words + ")( minutes?| mins?)? (to|till|past|after) (" + hour + ")(?: ?([ap]m)\\b|\\b" + ends + ")") { g in
            guard let m = int(g[2]), (1...29).contains(m), let h = int(g[5]), (1...12).contains(h) else { return nil }
            // "Five past nine" is an hour in any place; "ten to six" may be a move.
            let past = g[4].lowercased() == "past" && m % 5 == 0
            guard past || !g[1].isEmpty || !g[3].isEmpty || (!g[6].isEmpty && !g.before.lowercased().hasSuffix("from ")) else { return nil }
            let back = ["to", "till"].contains(g[4].lowercased())
            if g[3].isEmpty, m % 5 != 0 { return nil }      // "move that one to 6 pm"
            // "Remind me in 10 minutes to 5 ...", "after" without minutes: no clock time.
            if g[3].isEmpty, g[4].lowercased() == "after" || g[4].lowercased() == "till" { return nil }
            if g[1].isEmpty, g.before.lowercased().range(of: #"\b(?:in|for|after|every) $"#, options: .regularExpression) != nil { return nil }
            return (g[1].isEmpty ? "at " : g[1] + " ") + (back ? to(h, m, g[6]) : clock(h, m) + (g[6].isEmpty ? "" : " " + g[6]))
        }
        // "three thirty", "seven oh five", "6 45 pm"
        let mins = "(?:(?:oh|o|zero)[ -]?(?:" + ones + "|[1-9])|[0-5]\\d|(?:twenty|thirty|forty|fifty)(?:[ -](?:" + ones + "))?|" + small[9...].reversed().joined(separator: "|") + ")"
        let noUnit = "(?! ?(?:" + unit + #"|people|percent|%|rupees|rs|dollars|euros|pages|items|[:/\d]))"#
        func minute(_ s: String) -> Int? { int(s.lowercased().replacingOccurrences(of: #"^(?:oh|o|zero)[ -]?"#, with: "", options: .regularExpression)) }
        add("\\b(" + hour + ")[ -](" + mins + ") ?([ap]m)\\b") { g in int(g[1]).flatMap { h in h > 12 ? nil : minute(g[2]).map { clock(h, $0) + " " + g[3] } } }
        add("(?<=\\b(?:at|around|until|till|@|today|tonight|morning|evening|night|afternoon|morrow|day) )(" + hour + ")[ -](" + mins + ")\\b" + noUnit) { g in int(g[1]).flatMap { h in h > 23 ? nil : minute(g[2]).map { clock(h, $0) } } }
        add("(?<=\\b(?:by|before|for|to) )(" + hour + ")[ -](" + mins + ")\\b" + noUnit + ends) { g in int(g[1]).flatMap { h in h > 23 ? nil : minute(g[2]).map { clock(h, $0) } } }
        // "eleven thirty in the morning"
        add("(?<!\\b" + prep + " )(?<![:\\d])\\b(" + hour + ")[ -](" + mins + ")(?= (?:(?:in the|this) (?:morning|afternoon|evening)|at night)\\b)") { g in int(g[1]).flatMap { h in h > 12 ? nil : minute(g[2]).map { "at " + clock(h, $0) } } }
        // "1730", "0600 hours", "530 pm"
        add(#"(?<=\b(?:at|@) )([01]\d|2[0-3])([0-5]\d)(?: ?(?:hours|hrs))?\b"# + noUnit) { "\($0[1]):\($0[2])" }
        add(#"\b([01]\d|2[0-3])([0-5]\d) ?(?:hours|hrs)\b"#) { "\($0[1]):\($0[2])" }
        add(#"\b(1[0-2]|[1-9])([0-5]\d) ?([ap]m)\b"#) { "\($0[1]):\($0[2]) \($0[3])" }
        add("(?<=\\b" + prep + " )([1-9])([0-5]\\d)\\b" + noUnit + ends) { "\($0[1]):\($0[2])" }
        add("(?<!\\b" + prep + " )(?<![:\\d])\\b(" + hour + ") (?=(?:(?:in the|this) (?:morning|afternoon|evening)|at night)\\b)") { g in int(g[1]).map { "at \($0) " } }
        add(#"(?<=\d|[ap]m|noon)(?: sharp| on the dot| exactly)\b"#) { _ in "" }
        add("(?<=\\b(?:at|by) )(?:exactly|sharp|about|around) (?=" + hour + "\\b)") { _ in "" }

        // "tomorrow 5", "5 tomorrow"
        add("(?<=\\b(?:tomorrow|today|tonight|morning|afternoon|evening|night|" + days + ") )(" + hour + ")\\b(?!:| ?[ap]m)" + ends) { "at " + $0[1] }
        let counted = #"\b(?:to|and|or|top|chapter|page|part|bill|version|number|no|room|gate|platform|phase|step|level|unit|lesson|question|section|item|task|invoice|episode|season|exercise|sheet|draft|day|week|round|test|module|line|slot|block|flat|floor|sector|the|of|last|first|next) $"#
        add("(?<!\\b" + prep + " )(?<![:\\d])\\b(" + hour + ") (?=(?:tomorrow|tonight)\\b)") { g in
            g.before.range(of: counted, options: [.regularExpression, .caseInsensitive]) != nil ? nil : "at \(g[1]) " }

        // "from 3 to 4 pm": the beginning counts. "At 4 and at 6": two times are no time.
        let edge = "(" + hour + "(?::\\d\\d)?)(?: ?([ap]m))?"
        func start(_ g: Groups, _ i: Int) -> String? {
            func h(_ s: String) -> Int? { int(String(s.split(separator: ":")[0])) }
            guard let a = h(g[i]), let b = h(g[i + 2]), a <= 23, b <= 23 else { return nil }
            var half = g[i + 1].lowercased()
            if half.isEmpty, !g[i + 3].isEmpty { half = g[i + 3].lowercased(); if a % 12 > b % 12 { half = half == "pm" ? "am" : "pm" } }
            let t = g[i].contains(":") ? g[i] : "\(a)"
            return "at " + t + (half.isEmpty ? "" : " " + half)
        }
        add("\\b(?:between|from) " + edge + " ?(?:and|to|till|until|-) ?" + edge + "\\b" + noUnit) { start($0, 1) }
        add("\\b(?:at )?" + edge + " ?[-–] ?" + edge + "\\b(?<=[ap]m)") { start($0, 1) }
        let one = "(?:" + time + "|" + hour + ")"
        add("\\b(?:at|by) " + one + " (?:and|or) (?:(?:at|by) " + one + "|" + time + "|" + hour + "(?: ?[ap]m)?)\\b" + noUnit + #"(?= ?(?:$|[.,;!?]|(?:on|to|tomorrow|today|tonight|every|"# + days + #")\b))"#) { _ in unreadable }
        // A place's own time.
        add("(" + time + #") ?(est|edt|pst|pdt|cst|cdt|gmt|utc|bst|cet|cest|(?-i:ET|PT)|eastern|pacific)\b(?: time)?"#) { _ in unreadable }
        add("(?<=[ap]m|\\d) ist\\b") { _ in "" }

        add("(?:\\b(?:at|by) )?(?:" + time + "|" + hour + ")(?: on)? yesterday\\b(?!')|\\byesterday at " + one) { _ in unreadable }

        // Dates.
        add(#"\b(?:on )?(?:the )?last day of (?:the|this) month\b"#) { _ in "end of the month" }
        add(#"(?<=\b(?:on|by|before|until|till|for) )(?:the )?(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d\d))?\b"#) { g in
            guard let a = Int(g[1]), let b = Int(g[2]), a > 0, b > 0 else { return unreadable }
            let year = g[3].isEmpty ? "" : " " + (g[3].count == 2 ? "20" + g[3] : g[3]), name = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
            if a == b, a <= 12 { return "\(a)th \(name[b - 1])" + year }
            if a > 12, b <= 12 { return "\(a)th \(name[b - 1])" + year }
            if b > 12, a <= 12 { return "\(b)th \(name[a - 1])" + year }
            return unreadable      // 5/6 is the fifth of June to one person and the sixth of May to another
        }
        add("\\b(" + ordinal + ")(?= (?:of )?(?:" + months + ")\\b)") { nth($0[1]) }
        add("(?<=\\b(?:" + months + ") )(?:the )?(" + ordinal + ")\\b") { nth($0[1]) }
        add("(?<=\\b(?:on|by|before|for|until|till) the |^the )(" + ordinal + ")\\b(?= (?:of next month|at|in the)\\b|$)") { nth($0[1]) }
        // "Thursday the twenty-first, eleven thirty": the day of the month, not "Friday, first thing".
        add("(?<=\\b(?:mon|tues|wednes|thurs|fri|satur|sun)day )(?:the )?(" + ordinal + ")\\b(?= ?(?:$|[.,;!?]|(?:at|in the|by|around|to)\\b))") { nth($0[1]).map { "the " + $0 } }
        add(#"\b(\d{1,2}(?:st|nd|rd|th)) of (?=next month\b)"#) { $0[1] + " " }
        add(#"\b(\d{1,2}(?:st|nd|rd|th)) of this month\b"#) { $0[1] }
        let holiday = #"(?= ?(?:$|[.,;!?]|(?:at|to|by|morning|evening|night|afternoon)\b))"#
        add("(?<=\\b(?:on|by|before|until|till) )(?:christmas|xmas) eve" + holiday) { _ in "24th dec" }
        add("(?<=\\b(?:on|by|before|until|till) )(?:christmas|xmas)(?: day)?" + holiday) { _ in "25th dec" }
        add("(?<=\\b(?:on|by|before|until|till) )new year'?s eve" + holiday) { _ in "31th dec" }
        add("(?<=\\b(?:on|by|before|until|till) )new year(?:'?s)?(?: day)?" + holiday) { _ in "1th jan" }

        // Before and after another time. Hours need a clock time to count from, days a day.
        let anchor = "(?:" + days + "|tomorrow|the \\d{1,2}(?:st|nd|rd|th)|\\d{1,2}(?:st|nd|rd|th)? (?:of )?(?:" + months + ")|(?:" + months + ") \\d)"
        add("\\b(" + num + #" hours?) (?:and )?(10|15|20|30|40|45|ten|fifteen|twenty|thirty|forty|forty five)\b(?! ?(?::|"# + unit + "))") { "\($0[1]) \($0[2]) minutes" }
        add("(?:\\bthe )?\\b(?:\\d+ ?(?:to|or|-) ?(?=\\d+ ?min))?(" + length + "|(?:the )?day) (before|after|from|prior to)\\b(?! now\\b)(?: (" + hour + ")\\b(?!:| ?[ap]m)" + ends + ")?") { g in
            let word = g[2].lowercased(), sign = word == "before" || word == "prior to" ? "minus" : "plus", text = g[1].lowercased()
            guard let l = text.hasSuffix("day") && text.count <= 7 ? Length(days: 1) : length(text), let plain = l.plain, l.months == 0 else { return nil }
            func has(_ p: String, _ s: String) -> Bool { s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil }
            if l.seconds > 0 {
                guard word != "from", !has(anyTime, g.before) else { return nil }
                if !g[3].isEmpty { return "\(sign) \(plain) at \(g[3])" }
                return has(anyTime, g.after) ? "\(sign) \(plain) " : nil
            }
            guard g[3].isEmpty, !(sign == "plus" && l.days == 1 && has("^ tomorrow\\b", g.after)), has("^ ?(?:on |next |this )?" + anchor, g.after) else { return nil }
            return "\(sign) \(plain) "
        }

        // From now.
        let about = "(?:about |around |like |another |the next |exactly |roughly )?"
        add("\\b(?:at )?(?:this|the same|same) time tomorrow\\b") { _ in "in 1 days" }
        add("\\b(?:at )?(?:this|the same|same) time next week\\b") { _ in "in 7 days" }
        // "Nightly at eleven": every night, and the hour is one of the night.
        add("\\b(?:nightly|every night|each night)(?: at)? (" + hour + ")\\b(?!:| ?[ap]m)" + ends) { "at \($0[1]) at night" }
        add("\\bin " + about + "(\\d+|" + words + ")(?: or | to | ?- ?)(?:\\d+|" + words + ") (" + unit + ")\\b") { g in length("\(g[1]) \(g[2])")?.plain.map { "in " + $0 } }
        add("\\b(?:in|within|after) " + about + "(" + length + ")\\b(?:'?s? time\\b| from now\\b| or (?:so|two)\\b)?(?! (?:of|before)\\b)") { g in length(g[1])?.plain.map { "in " + $0 } }
        add("\\b" + about + "(" + length + ") (?:from (?:now|today)|hence)\\b") { g in length(g[1])?.plain.map { "in " + $0 } }
        add("(?<=\\bremind me )(" + length + ") later\\b") { g in length(g[1])?.plain.map { "in " + $0 } }
        add("\\bafter (" + time + "|" + hour + "\\b(?!:| ?[ap]m)" + ends + ")") { "at " + $0[1] }
        add("(?:\\b(?:for|of) )?" + about + "\\b(" + length + ")\\b(?: ka\\b)?", only: #"\btimer\b(?!.*\bin \d+ seconds\b)"#) { g in
            if g.before.lowercased().hasSuffix("in ") { return nil }
            return length(g[1])?.plain.map { "in " + $0 }
        }
        add("\\bfor (" + hour + ")\\b(?!:| ?[ap]m)" + ends, only: #"\b(?:alarm|wake)\b"#) { "at " + $0[1] }
        return r
    }()
}
