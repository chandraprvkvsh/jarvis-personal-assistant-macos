import Foundation

/// Compares what the model wants to say with the pages. It proves that figures and names are on a page, not that the page is right,
/// and it can miss a turned meaning ("is" for "is not").
enum AnswerCheck {
    static let notConfirmed = "I could not confirm that on the pages I found."
    static let notThere = "I'm not sure. The pages I found do not say."
    static let tooLong = "I found it, but the answer is too long to say. The sources are on screen."
    /// What the model writes when the pages do not answer.
    static let nothing = "NOT FOUND"
    static let maxSpoken = 320
    private static let scale = #"(?:\s?(?:%|percent\b|per cent\b|thousand\b|million\b|billion\b|trillion\b|lakhs?\b|crores?\b))?"#
    private static let numberWords = ["two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "twenty", "thirty", "forty", "fifty", "hundred", "thousand", "million", "billion"]
    private static let months = ["jan": "january", "feb": "february", "mar": "march", "apr": "april", "jun": "june", "jul": "july", "aug": "august", "sep": "september", "sept": "september",
                                 "oct": "october", "nov": "november", "dec": "december",
                                 // Hindi names, as `fold` writes them
                                 "janavari": "january", "pharavari": "february", "faravari": "february", "marca": "march", "apraila": "april", "juna": "june", "jula": "july", "agasta": "august",
                                 "sitambara": "september", "aktubara": "october", "navambara": "november", "disambara": "december"]
    private static let signs: [(sign: Character, words: [String])] = [("₹", ["rs", "inr", "rupee", "rupees"]), ("$", ["usd", "dollar", "dollars"]), ("€", ["eur", "euro", "euros"]), ("£", ["gbp", "pound", "pounds"])]
    private static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// A figure as written: "04" is "4", "6.00" is "6", "1,27,180" is "127180". "3.10" stays, it may be a version.
    private static func plain(_ s: String) -> String {
        var t = s.lowercased().replacingOccurrences(of: ",", with: "").replacingOccurrences(of: "per cent", with: "%").replacingOccurrences(of: "percent", with: "%").replacingOccurrences(of: " ", with: "")
        if t.hasSuffix("lakhs") || t.hasSuffix("crores") { t.removeLast() }
        t = t.replacingOccurrences(of: #"^0(?=\d(?:\D|$))"#, with: "", options: .regularExpression)
        return t.replacingOccurrences(of: #"^(\d+)\.0+(?=\D|$)(?!\.)"#, with: "$1", options: .regularExpression)
    }
    /// Digits of every script as 0 to 9.
    private static func digits(_ s: String) -> String { s.unicodeScalars.allSatisfy(\.isASCII) ? s : String(s.map { c in c.isASCII ? c : c.wholeNumberValue.flatMap { (0...9).contains($0) && c.isNumber ? Character(String($0)) : nil } ?? c }) }

    static func numbers(_ s: String) -> Set<String> { Set(WebText.matches(#"\d+(?:[.,:]\d+)*"# + scale, digits(s)).map(plain)) }

    /// "92.86" for 92.86424801 and "47,253" for 47,252.87. Only a page's decimals are rounded away, never whole digits, and three figures must be left.
    private static func rounds(_ page: String, to said: String) -> Bool {
        func parts(_ x: String) -> (n: String, unit: String)? { x.range(of: #"^\d+(?:\.\d+)?"#, options: .regularExpression).map { (String(x[$0]), String(x[$0.upperBound...])) } }
        guard let p = parts(page), let q = parts(said), p.unit == q.unit, !p.unit.hasPrefix("."), !p.unit.hasPrefix(":"), !q.unit.hasPrefix("."), !q.unit.hasPrefix(":") else { return false }
        if !p.unit.isEmpty, Double(p.n) == Double(q.n) { return true }                  // 7.10% is 7.1%; without a unit it may be a version
        guard q.n.filter(\.isNumber).count >= 3 else { return false }
        let more = p.n.split(separator: ".").dropFirst().first?.count ?? 0, less = q.n.split(separator: ".").dropFirst().first?.count ?? 0
        guard more > less, let a = Double(p.n), let b = Double(q.n) else { return false }
        return abs(a - b) <= 0.5 * pow(10, -Double(less)) + 1e-9
    }

    /// Words of a text, with month names in one form and currency signs as words.
    private static func words(_ s: String) -> [String] {
        let degrees = [("C", "celsius"), ("F", "fahrenheit")].filter { s.range(of: #"(?:°|\d)\s?"# + $0.0 + #"\b"#, options: .regularExpression) != nil }.map(\.1)      // "78.37 C"
        return WebText.words(s).map { months[$0] ?? $0 } + signs.filter { s.contains($0.sign) }.flatMap(\.words) + degrees
    }
    private static func stem(_ w: String) -> String { String(w.prefix(4)) }

    /// Names of a Hindi page as they are usually written in Latin letters: "rajasthana" is "rajasthan", "gamga" is "ganga".
    private static func hindiSpellings(_ page: String) -> Set<String> {
        var out: Set<String> = []
        for w in page.split(whereSeparator: { !($0.isLetter || $0.isNumber) }) where w.unicodeScalars.contains(where: { (0x0900...0x097F).contains($0.value) }) {
            let l = WebText.words(String(w)).joined()
            guard l.count >= 4 else { continue }
            for x in [l, l.hasSuffix("a") ? String(l.dropLast()) : l] { out.insert(x); out.insert(x.replacingOccurrences(of: #"m(?=[gkcjtdn])"#, with: "n", options: .regularExpression)) }
        }
        return out
    }

    /// Words with a capital that are not simply the start of the sentence.
    static func names(_ s: String) -> [String] {
        let w = s.split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
        return w.enumerated().compactMap { i, x in
            guard x.first!.isUppercase, x != "I" else { return nil }
            if i == 0, !(w.count > 1 && w[1].first!.isUppercase) { return nil }
            // "The Milton Euroline": the article is no part of the name, and a short passage may not have it.
            if i == 0, ["The", "A", "An", "Its", "This"].contains(x) { return nil }
            return x
        }
    }

    private static func daysFit(_ sentence: String, query: String) -> Bool {
        let w = words(sentence), years = WebText.matches(#"\b20\d\d\b"#, sentence + " " + query).compactMap { Int($0) }
        guard Set(years).count == 1, let year = years.first else { return false }
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
        for (i, x) in w.enumerated() {
            guard let day = weekdays.firstIndex(of: x) else { continue }
            let near = w[(i + 1)...].prefix(3).filter { $0 != "the" }
            guard near.count >= 2, let month = near.prefix(2).compactMap({ monthNames.firstIndex(of: $0) }).first,
                  let date = near.prefix(2).compactMap({ Int($0.prefix { $0.isNumber }) }).first,
                  let d = c.date(from: DateComponents(year: year, month: month + 1, day: date)), c.component(.day, from: d) == date, c.component(.weekday, from: d) == day + 1 else { return false }
        }
        return true
    }

    /// What of the sentence is not on the page: figures and names. Empty when all of it is there.
    static func missing(_ page: String, _ sentence: String, query: String) -> [String] {
        let pageWords = Set(words(page)), known = pageWords.union(words(query)).union(hindiSpellings(page)), there = numbers(page)
        var out = numbers(sentence).filter { n in !there.contains(n) && !there.contains { rounds($0, to: n) } }.sorted()
        let lower = Set(words(sentence))
        for (i, n) in numberWords.enumerated() where lower.contains(n) && !pageWords.contains(n) {
            let digits = i < 11 ? String(i + 2) : "-"
            if !pageWords.contains(digits) { out.append(n) }
        }
        for n in names(sentence) {
            var parts = words(n); if parts.count > 1, parts.last == "s" { parts.removeLast() }
            if !parts.allSatisfy({ known.contains($0) || weekdays.contains($0) && daysFit(sentence, query: query) }) { out.append(n) }
        }
        return out
    }

    private static let hindiWords: Set<String> = ["hai", "hain", "ka", "ki", "ke", "ko", "mein", "ne", "se", "aur", "tha", "thi", "par", "lagbhag"]
    /// Hindi or Hinglish: on an English page its everyday words cannot be found, so figures and names have to carry the proof.
    private static func isHindi(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) } || Set(WebText.words(s)).intersection(hindiWords).count >= 2
    }

    /// Every figure stands near a word of the sentence or the question somewhere on the page, not just anywhere on it.
    private static func inPlace(_ page: String, _ sentence: String, query: String) -> Bool {
        let said = numbers(sentence)
        guard !said.isEmpty, let rx = try? NSRegularExpression(pattern: #"\d+(?:[.,:]\d+)*"# + scale, options: [.caseInsensitive]) else { return true }
        let about = Set((words(sentence) + words(query)).filter { $0.count >= 4 && Int($0) == nil }.map(stem))
        guard !about.isEmpty else { return true }
        let hindi = isHindi(sentence)
        let p = digits(page), hits = rx.matches(in: p, range: NSRange(p.startIndex..., in: p)).compactMap { Range($0.range, in: p) }
        return said.allSatisfy { n in
            hits.contains { r in
                let there = plain(String(p[r]))
                guard there == n || rounds(there, to: n) else { return false }
                let a = p.index(r.lowerBound, offsetBy: -300, limitedBy: p.startIndex) ?? p.startIndex, b = p.index(r.upperBound, offsetBy: 300, limitedBy: p.endIndex) ?? p.endIndex
                let near = String(p[a..<b])
                if !about.isDisjoint(with: words(near).map(stem)) { return true }
                return hindi && !numbers(near).subtracting([n]).isDisjoint(with: said)
            }
        }
    }

    static func supports(_ page: String, _ sentence: String, query: String) -> Bool {
        guard missing(page, sentence, query: query).isEmpty, inPlace(page, sentence, query: query) else { return false }
        let pageWords = Set(words(page)), content = Set(words(sentence)).filter { $0.count >= 4 }
        if isHindi(sentence) {
            let asked = Set(words(query))
            let proof = numbers(sentence).subtracting(numbers(query)).count + Set(names(sentence).flatMap(words)).subtracting(asked).count
            if proof >= 2 { return true }
        }
        return content.isEmpty ? !numbers(sentence).isEmpty : content.filter(pageWords.contains).count * 3 >= content.count
    }

    static func check(_ draft: String, pages: WebPages) -> SpokenAnswer {
        let plainDraft = speakable(draft)
        guard !WebText.has(#"^\W*not found\b"#, plainDraft) else { return SpokenAnswer(text: notThere, sources: pages.sources, confirmed: false) }
        var said = "", used: [WebSource] = []
        for (i, s) in WebText.sentences(plainDraft).prefix(4).enumerated() where said.split(separator: " ").count < 45 {
            guard let page = pages.pages.first(where: { supports($0.text + " " + $0.source.title, s, query: pages.query) }) else {
                // The first sentence is the answer. What follows it cannot stand in for it: "the reverse repo rate is ..." for the repo rate.
                if i == 0 { break } else { continue }
            }
            guard said.count + s.count <= maxSpoken else {
                // Found, only too long for speech: say that, and put its page first. A shortened sentence would be a claim nobody checked.
                if said.isEmpty { return SpokenAnswer(text: tooLong, sources: [page.source] + pages.sources.filter { $0 != page.source }, confirmed: true) }
                break
            }
            said += (said.isEmpty ? "" : " ") + s
            if !used.contains(page.source) { used.append(page.source) }
            if WebText.sentences(said).count >= 2 { break }
        }
        guard !said.isEmpty else { return SpokenAnswer(text: notConfirmed, sources: pages.sources, confirmed: false) }
        return SpokenAnswer(text: closed(said) + credit(used), sources: used + pages.sources.filter { !used.contains($0) }, confirmed: true)
    }

    /// For a second try of the model: why the first sentence was refused. Nil when there is nothing to put right.
    static func objection(_ draft: String, pages: WebPages) -> String? {
        guard let first = WebText.sentences(speakable(draft)).first, !check(draft, pages: pages).confirmed, !WebText.has(#"^\W*not found\b"#, first) else { return nil }
        let best = pages.pages.map { missing($0.text + " " + $0.source.title, first, query: pages.query) }.min { $0.count < $1.count } ?? []
        return "Your first sentence did not pass the check: no single page has all of it" + (best.isEmpty ? "." : ". Not on the closest page: \(best.prefix(6).joined(separator: ", ")).")
            + " Write the answer again in one short sentence, with figures, names and dates copied from one page and nothing added. If no page answers the question, write \(nothing)."
    }

    static func credit(_ s: [WebSource]) -> String {
        var sites: [String] = []
        for x in s where !sites.contains(x.site) { sites.append(x.site) }
        return sites.isEmpty ? "" : " That is from \(sites.prefix(2).joined(separator: " and "))."
    }
    private static func closed(_ s: String) -> String { s.last.map { ".!?".contains($0) } == true ? s : s + "." }

    /// No addresses, marks or source numbers in speech.
    static func speakable(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"(?:https?://|www\.)\S+"#, with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"\s*\[\d{1,3}(?:\s*,\s*\d{1,3})*\]"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[*_`#<>|]"#, with: "", options: .regularExpression)
        // The model wrote "₹1,65" for ₹165; heard, that is another price.
        t = t.replacingOccurrences(of: #"(₹ ?\d{1,2}),(\d{2})(?![\d,])"#, with: "$1$2", options: .regularExpression)
        // A stray Devanagari word in a Latin sentence cannot be read by the English voice.
        if t.contains(where: { $0.isASCII && $0.isLetter }) {
            t = t.replacing(#/[\u{0900}-\u{0963}\u{0970}-\u{097F}]+/#) { WebText.fold(String($0.output)) }
        }
        return WebText.clean(t)
    }

    private static let missingHead = #"^#+\W*(?:\d+[.)]\s*)?(?:what (?:is|was|remains) )?(?:(?:remaining|known|open|still|information|research|evidence|data) )*(?:gaps?(?! year)|limits(?! (?:on|of|for|to|in)\b)|limitations(?! act\b)|not (?:covered|checked|verified)|unverified|unknowns?)\b"#

    /// The first one or two sentences of a report `qh` has already checked against its sources, and the sites they cite.
    static func short(report: String, sources: [Int: WebSource]) -> String? {
        // Text under a title that only has such a word in it ("Singapore", "Limited") is read, but only what has a source: `qh` was laxer there.
        var parts: [(text: String, onlyCited: Bool)] = [("", false)]
        for line in report.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("#") {
                if WebText.has(missingHead, line) { break }
                parts.append(("", WebText.has(#"gap|limit|not checked|unverified|unknown"#, line)))
                continue
            }
            parts[parts.count - 1].text += " " + line.replacingOccurrences(of: #"^(?:[-*]|\d{1,2}\.)\s+"#, with: "", options: .regularExpression)
        }
        let cite = #"\[\d{1,3}(?:\s*,\s*\d{1,3})*\]"#
        var said = "", used: [WebSource] = []
        for s in parts.flatMap({ p in WebText.sentences(WebText.clean(p.text)).filter { !p.onlyCited || WebText.has(cite, $0) } }) {
            let plain = speakable(s)
            if plain.isEmpty { continue }
            guard said.count + plain.count <= maxSpoken else { break }
            said += (said.isEmpty ? "" : " ") + plain
            for c in WebText.matches(cite, s) {
                for n in c.split(whereSeparator: { !$0.isNumber }).compactMap({ Int($0) }) { if let x = sources[n], !used.contains(x) { used.append(x) } }
            }
            if WebText.sentences(said).count >= 2 { break }
        }
        return said.isEmpty ? nil : closed(said) + credit(used)
    }
}
