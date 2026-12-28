import Foundation

/// What the user's sentence itself demands of an answer: a budget, a shop. Read by code, so no model can forget it.
public struct ResearchLimits: Codable, Sendable, Equatable {
    /// The most it may cost, in whole units of `currency`.
    public var most: Int?
    public var currency = "INR"
    /// "amazon.in"
    public var site: String?
    /// Things to choose from, best first; otherwise a question to answer.
    public var isChoice = false
    /// The cheapest is wanted, not the best.
    public var cheapest = false

    private static let limitWord = #"(?:under|below|less than|up ?to|within|max(?:imum)?(?: of)?|at most|not (?:more than|above|over)|no more than|budget(?: of| is)?|around|about|cheaper than)"#
    private static let sign = #"(?:rs\.?|inr|₹|\$|usd|us dollars?)"#
    private static let unit = #"(?:rupees?|rupaye|rs\b\.?|inr|bucks|dollars?|usd)"#
    private static let amount = limitWord + #"\s+(?:a |the )?("# + sign + #")?\s*(\d[\d,]*(?:\.\d+)?)\s*(k\b|thousand\b|lakhs?\b|lacs?\b|crores?\b)?\s*("# + unit + #")?(?!\s*-?(?:mah|w\b|watts?|gb|tb|kg|kms?\b|km|cm|inch|years?|days?|hours?|hrs?|minutes?|mins?|months?|weeks?|people|persons?|calories|kcal|%|percent))"#
    private static let hindiAmount = #"(\d[\d,]*(?:\.\d+)?)\s*(k\b|thousand\b|hazaar\b|hazar\b|lakhs?\b)?\s*(?:"# + unit + #")?\s*(?:ke andar|se kam|tak ka|tak ki|tak|budget)\b"#
    private static let shops = ["amazon": "amazon.in", "flipkart": "flipkart.com", "croma": "croma.com", "myntra": "myntra.com", "ajio": "ajio.com", "nykaa": "nykaa.com", "reliance digital": "reliancedigital.in", "meesho": "meesho.com", "ikea": "ikea.com"]
    private static let buying = #"\b(?:buy|buying|purchase|order|price|cheap(?:est|er)?|deals?|budget|shop|under|below)\b"#
    private static let best = #"\b(?:best|top|good|great|cheapest|recommend\w*|suggest\w*|which .+ (?:should|to) (?:i |we )?(?:buy|get|choose))\b"#
    /// "The best time to visit" has one answer, and nothing to choose from.
    private static let noThing = #"\b(?:best|good|top|right|cheapest) (?:time|month|season|way|ways|age|practi[cs]es?|route|day|days|hours?|method|approach|exercise to|tips)\b|\b(?:vs\.?|versus|compare|comparison|difference between)\b"#

    public static func read(_ sentence: String) -> ResearchLimits {
        let s = digitised(WebText.clean(sentence)).replacingOccurrences(of: #" dot (in|com|co\.in|org)\b"#, with: ".$1", options: [.regularExpression, .caseInsensitive])
        var l = ResearchLimits()
        let choice = WebText.has(best, s) && !WebText.has(noThing, s), buys = WebText.has(buying, s)
        if let g = groups(amount, s), let n = value(g[2], g[3]) {
            // Without a currency only when something is to be bought: "under 40" may be an age.
            if g[1] != nil || g[4] != nil || (n >= 100 && (choice || buys)) { l.most = n; if [g[1], g[4]].compactMap({ $0 }).contains(where: { WebText.has(#"\$|usd|dollar"#, $0) }) { l.currency = "USD" } }
        } else if let g = groups(hindiAmount, s), let n = value(g[1], g[2]), n >= 100 { l.most = n }
        if let g = groups(#"\b(?:on|from|at|in|only) ((?:[a-z0-9-]+\.)+(?:in|com|org|net))\b"#, s), let host = g[1] { l.site = host.lowercased().replacingOccurrences(of: #"^www\."#, with: "", options: .regularExpression) }
        else if let g = groups(#"\b(?:on|from|at|in|only) (\#(shops.keys.sorted().joined(separator: "|")))\b"#, s), let shop = g[1], choice || buys { l.site = shops[shop.lowercased()] }
        l.isChoice = choice || (l.most != nil && buys && !WebText.has(noThing, s))
        l.cheapest = WebText.has(#"\bcheapest\b"#, s)
        return l
    }

    /// One fact is looked up; a choice, a comparison or a "should I" is researched.
    public static func depth(of sentence: String) -> WebKind {
        let s = WebText.clean(sentence), l = read(s)
        if l.isChoice || l.most != nil { return .research }
        let fact = #"^(?:about |on )?(?:when|who|where|what year|how (?:tall|old|far|many|high|long is|big)|(?:what(?:'s| is| was) )?(?:the )?(?:height|capital|population|distance|date|age|full form|meaning|address|exchange rate|currency) (?:of|between|for)|is it true)\b"#
        let wide = #"\b(?:best|compar\w+|versus|vs|pros|cons|why|should|impact|effects?|trends?|options|ways|how to|difference|better|worth|guide|and (?:how|why|what))\b"#
        return WebText.has(fact, s) && !WebText.has(wide, s) && s.split(separator: " ").count <= 14 ? .lookup : .research
    }

    /// A budget in a request for research needs no question of its own: the user just said it as a limit, and it is all the number there is.
    func isOnlyTheBudget(_ query: String) -> Bool {
        guard let most else { return false }
        let said = WebText.matches(QueryGuard.money, query).map { m in Self.groups(#"(\d[\d,]*(?:\.\d+)?)\s*(k\b|thousand\b|lakhs?\b|lacs?\b|crores?\b)?"#, m).flatMap { Self.value($0[1], $0[2]) } }
        return !said.isEmpty && said.allSatisfy { $0 == most }
    }

    /// "At most 2,000 rupees; sold on amazon.in", for the model and the screen.
    var words: String {
        [most.map { "at most \(Self.spoken($0, currency))" }, site.map { "from \($0)" }].compactMap { $0 }.joined(separator: ", ")
    }
    static func spoken(_ n: Int, _ currency: String) -> String { "\(grouped(n, currency)) \(currency == "USD" ? "dollars" : "rupees")" }
    /// 1,27,500 as it is written in India.
    static func grouped(_ n: Int, _ currency: String) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: currency == "INR" ? "en_IN" : "en_US")
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    // MARK: numbers

    static func value(_ digits: String?, _ scale: String?) -> Int? {
        guard let digits, let d = Double(digits.replacingOccurrences(of: ",", with: "")) else { return nil }
        let s = scale?.lowercased() ?? "", by: Double = s.isEmpty ? 1 : s.hasPrefix("k") || s.hasPrefix("th") || s.hasPrefix("ha") ? 1000 : s.hasPrefix("c") ? 10_000_000 : 100_000
        let v = d * by
        return v >= 1 && v < 1e12 ? Int(v.rounded()) : nil
    }
    private static let small = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
                                "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
    /// "Two thousand five hundred" as 2500. Only runs with a hundred, thousand or lakh in them.
    static func digitised(_ s: String) -> String {
        var out: [String] = [], run: [String] = []
        func flush() {
            defer { run = [] }
            guard run.contains(where: { ["hundred", "thousand", "lakh", "lakhs"].contains($0.lowercased()) }), small[run[0].lowercased()] != nil else { out += run; return }
            var total = 0, part = 0
            for w in run.map({ $0.lowercased() }) {
                if let n = small[w] { part += n } else if w == "hundred" { part = max(1, part) * 100 } else if w == "thousand" { total += max(1, part) * 1000; part = 0 } else { total += max(1, part) * 100_000; part = 0 }
            }
            out.append(String(total + part))
        }
        for w in s.split(separator: " ").map(String.init) {
            let l = w.lowercased()
            if small[l] != nil || ["hundred", "thousand", "lakh", "lakhs"].contains(l) { run.append(w) } else { if !run.isEmpty { flush() }; out.append(w) }
        }
        if !run.isEmpty { flush() }
        return out.joined(separator: " ")
    }
    static func groups(_ pattern: String, _ s: String) -> [String?]? {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]), let m = rx.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
    }
}
