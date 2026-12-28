import Foundation

/// Words that must not leave the Mac unless the user just said them. Read from the stores at the time of the search.
public struct StoredWords: Sendable {
    /// Contacts, companies, deals, people in memory.
    public var names: [String]
    /// Task titles, notes, remembered facts.
    public var texts: [String]
    public init(names: [String], texts: [String]) { self.names = names; self.texts = texts }
}

/// Decides what may be sent to a search engine. Pure rules on the proposed query; the model's word is never enough.
/// The lists are finite: a private matter in unusual words, or a stored fact put in other words, can still pass. The user hears every query first.
public struct QueryGuard: Sendable {
    enum Verdict: Equatable { case go(String), ask(String), no(WebRefusal) }

    let isSensitive: @Sendable (String) -> Bool
    let year: Int

    /// `isSensitive`: the app's full rules (`WebRules.queryGuard()` in JarvisTurn). No default on purpose; the short list here always applies as well.
    public init(isSensitive: @escaping @Sendable (String) -> Bool, year: Int = Calendar.current.component(.year, from: Date())) {
        self.isSensitive = isSensitive; self.year = year
    }

    static let maxLength = 160
    static let sensitive = #"\b(?:hiv|cancer|tumou?r|pregnan\w*|depress\w*|anxiety|therap(?:y|ist)|symptoms?|diagnos\w*|medicines?|medications?|tablets? for|dosage|insulin|diabet\w*|blood (?:test|pressure|sugar)|hospitals?|clinics?|std|sti|abortion|contracept\w*|suicid\w*|self[- ]?harm|addict\w*|rehab|divorc\w*|affair|girlfriend|boyfriend|wife|husband|ex-(?:wife|husband)|break-?up|marriage counsel\w*|dating|sex\w*)\b"#
    static let pronouns: Set<String> = ["my", "mine", "me", "myself", "im", "ive", "we", "our", "ours", "mera", "meri", "mere", "mujhe", "hamara", "hamari"]
    /// Words with little to give away: in a stored title they do not make a query private.
    static let common: Set<String> = Set("""
        a an the of for in on at to by from with and or not no is are was were be been do does did can could will would should has have had it its this that these those
        what when where which who whom whose why how much many more most less least than then there here about into over under between after before since until during per
        new latest newest current recent today tomorrow yesterday now next last first second week weekend month year day days hour hours time times date dates morning evening night
        monday tuesday wednesday thursday friday saturday sunday january february march april may june july august september october november december
        price prices cost costs cheap cheapest best top good better compare comparison versus vs review reviews rating list guide tutorial example examples meaning definition
        release released version update updates news weather forecast temperature rain open opening closing store shop near nearby buy sell sale order online free download
        official website site page address map route distance flight flights train trains bus ticket tickets hotel hotels restaurant restaurants food recipe recipes movie film book books music song
        game match score result results winner team company business market stock share rate exchange currency tax law rule rules form apply application deadline event conference
        how-to make made making use used using work works working find get set install fix error problem help support difference between size weight height speed power battery screen phone laptop computer
        software app apps tool tools code programming language api server model models data file files email mail web internet search look check read write call send plan project report meeting task
        city country state population capital history world people person name number open source security
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    static let months: Set<String> = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]
    /// "Jan" is January.
    static func long(_ w: String) -> String { w.count < 3 ? w : months.first { $0.hasPrefix(w) && (w.count == 3 || w == "sept") } ?? w }
    static let companyWords: Set<String> = ["inc", "ltd", "llc", "llp", "pvt", "private", "limited", "corp", "corporation", "company", "group", "labs", "technologies", "technology", "solutions",
                                            "systems", "global", "services", "ventures", "capital", "partners", "studio", "the", "and", "for", "deal", "pilot", "bank", "india", "university", "college", "school"]
    /// First names that are everyday words: they count only with a capital.
    static let wordNames: Set<String> = ["will", "may", "mark", "grace", "hope", "joy", "art", "bill", "rich", "jack", "summer", "rose", "dawn", "faith", "sunny", "chase", "drew", "grant", "frank"]
    static let money = #"(?:[$€£₹¥]\s?\d[\d.,]*|\b(?:rs|inr|usd|eur|gbp)\.?\s?\d[\d.,]*|\d[\d.,]*\s?(?:[$€£₹¥]|k\b|(?:thousand |lakhs? |crores? |million |billion )?(?:rupees?|rs|inr|dollars?|usd|euros?|eur|pounds?|gbp|lakhs?|crores?)\b))"#

    func check(_ proposed: String, ownerSaid: String, stored: StoredWords, limits: ResearchLimits? = nil) -> Verdict {
        let raw = WebText.clean(proposed.precomposedStringWithCompatibilityMapping)
        guard raw.count <= Self.maxLength, raw.contains(where: { $0.isLetter || $0.isNumber }) else { return .no(.badQuery) }
        if mixedScript(raw) || carriesSecret(raw) { return .no(.privateWords) }
        if WebText.has(Self.sensitive, WebText.fold(raw)) || isSensitive(raw) { return .no(.privateWords) }

        let said = Said(ownerSaid)
        let names = nameKeys(stored.names)
        var ask = false

        // 1. Names of the user's people and companies
        for piece in pieces(raw) {
            guard let hit = names.first(where: { matches(piece, $0) }) else { continue }
            if hit.exact.contains(piece.text) || hit.exact.contains(piece.reversed), said.has(piece.text) { ask = true } else { return .no(.privateWords) }
        }
        // 2. Amounts of money: only the user's own, and only after a yes
        let storedAll = Set(stored.texts.flatMap(WebText.words) + stored.texts.flatMap { WebText.words($0.replacingOccurrences(of: ",", with: "")) })
        if WebText.has(Self.money, raw), !(limits?.isOnlyTheBudget(raw) == true && !storedAll.contains(String(limits?.most ?? 0))) { ask = true }

        let storedWords = Set(stored.texts.flatMap(WebText.words)).subtracting(Self.common)
        let dates = Set(stored.texts.flatMap(WebText.words).map(Self.long)).intersection(Self.months)
        var kept: [String] = [], afterNumber = false, leftDate = false
        for word in raw.split(separator: " ").map(String.init) {
            let parts = WebText.words(word)
            if parts.isEmpty { continue }                                                 // stray marks, also search-engine commands
            if afterNumber { afterNumber = false; if parts.count == 1, ["rupees", "rupee", "rs", "inr", "dollars", "usd"].contains(parts[0]) { continue } }
            if parts.count <= 2, Self.pronouns.contains(parts.joined()) || Self.pronouns.contains(parts[0]) { continue }
            if parts == ["i"], word == "I" || word == "i", !(kept.last?.first?.isUppercase ?? false) { continue }      // "World War I" stays
            if let p = parts.first, parts.count == 1, dates.contains(Self.long(p)), !said.has(p), !said.has(Self.long(p)) { leftDate = true; continue }
            if word.contains(where: \.isNumber), !said.hasNumber(word), !isRecentYear(word) {
                // "Best mixer grinder under India" once went out: the word of a limit goes with its number, and so does the currency.
                afterNumber = true
                if let w = kept.last?.lowercased(), ["under", "below", "within", "than", "upto", "around", "about", "over", "above"].contains(w) {
                    kept.removeLast()
                    if w == "than", let l = kept.last?.lowercased(), ["less", "more", "cheaper"].contains(l) { kept.removeLast() }
                }
                continue
            }
            if parts.contains(where: { p in p.count > 2 && !said.has(p) && (storedWords.contains(p) || (p.hasSuffix("s") && storedWords.contains(String(p.dropLast()))) || storedWords.contains(p + "s")) }) { continue }
            kept.append(String(word.drop { "!:?-".contains($0) }))
        }
        let query = kept.joined(separator: " ")
        let content = WebText.words(query).filter { $0.count > 1 && !["the", "an", "of", "for", "in", "on", "at", "to", "by", "with", "and", "or", "is", "are", "was", "about", "from"].contains($0) }
        guard !content.isEmpty else { return .no(.privateWords) }
        if leftDate, content.allSatisfy({ Self.common.contains($0) || $0.allSatisfy(\.isNumber) }) { return .no(.privateWords) }
        if WebText.has(Self.sensitive, WebText.fold(query)) || isSensitive(query) { return .no(.privateWords) }
        // 4. Nothing in it is from the user's sentence ("look it up", or an idea of the model): ask first
        if !content.contains(where: { said.has($0) }) { ask = true }
        return ask ? .ask(query) : .go(query)
    }

    func further(_ proposed: String, asked: String, found: String, stored: StoredWords, limits: ResearchLimits, approved: Bool) -> String? {
        if case .no = check(proposed, ownerSaid: asked, stored: stored, limits: limits) { return nil }
        if WebText.has(Self.money, proposed), !limits.isOnlyTheBudget(proposed) { return nil }
        switch check(proposed, ownerSaid: asked + " " + found, stored: stored, limits: limits) {
        case .go(let q): return q
        case .ask(let q): return approved ? q : nil
        case .no: return nil
        }
    }

    // MARK: pieces of the query, as a leaked name could be written

    struct Piece { let text: String; let capital: Bool; var reversed: String { String(text.reversed()) } }

    private func pieces(_ raw: String) -> [Piece] {
        let split = raw.split { !($0.isLetter || $0.isNumber || $0.unicodeScalars.contains { $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .spacingMark }) }
        let single = split.map { Piece(text: WebText.words(String($0)).joined(), capital: $0.first?.isUppercase ?? false) }.filter { !$0.text.isEmpty }
        var out = single
        for size in 2...3 where single.count >= size {                                    // "Ra hul", "Acme Corp" against "acmecorp"
            for i in 0...(single.count - size) { let run = single[i..<(i + size)]; out.append(Piece(text: run.map(\.text).joined(), capital: run.first!.capital)) }
        }
        var letters = ""
        for p in single + [Piece(text: "", capital: false)] {                             // "R a h u l"
            if p.text.count == 1 { letters += p.text; continue }
            if letters.count > 2 { out.append(Piece(text: letters, capital: true)) }
            letters = ""
        }
        for p in split where p.count >= 4 {                                               // the same in base64
            let s = String(p), pad = String(repeating: "=", count: (4 - s.count % 4) % 4)
            if let d = Data(base64Encoded: s + pad), let t = String(data: d, encoding: .utf8), t.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == " " || $0 == ".") }) {
                out += WebText.words(t).map { Piece(text: $0, capital: true) }
            }
        }
        return out
    }

    private struct NameKey { let exact: Set<String>; let needsCapital: Bool }

    private func nameKeys(_ names: [String]) -> [NameKey] {
        names.flatMap { name -> [NameKey] in
            let all = WebText.words(name)
            guard !all.isEmpty else { return [] }
            let single = all.filter { $0.count >= 3 && !Self.companyWords.contains($0) && !Self.common.subtracting(Self.wordNames).contains($0) }
            var keys = single.map { NameKey(exact: [$0], needsCapital: Self.wordNames.contains($0)) }
            let joined = all.joined(), short = all.filter { !Self.companyWords.contains($0) }.joined()
            keys.append(NameKey(exact: Set([joined, short].filter { $0.count >= 2 && !Self.common.contains($0) && !Self.wordNames.contains($0) }), needsCapital: false))
            return keys
        }
    }

    private func matches(_ p: Piece, _ key: NameKey) -> Bool {
        if key.needsCapital && !p.capital { return false }
        return key.exact.contains { name in
            if p.text == name || p.text == name + "s" { return true }
            guard name.count >= 5, !Self.common.contains(p.text) else { return false }
            return p.reversed == name || oneSlip(p.text, name)
        }
    }

    /// At most one letter changed, added or missing.
    private func oneSlip(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        guard abs(x.count - y.count) <= 1 else { return false }
        var i = 0
        while i < min(x.count, y.count), x[i] == y[i] { i += 1 }
        let dx = x.count >= y.count ? 1 : 0, dy = y.count >= x.count ? 1 : 0
        return x.dropFirst(i + dx).elementsEqual(y.dropFirst(i + dy))
    }

    // MARK: things that are never sent

    private func carriesSecret(_ s: String) -> Bool {
        if s.contains("@") || s.contains("://") || s.contains("=") || WebText.has(#"%[0-9a-f]{2}"#, s) || WebText.has(#"\b\w+ (?:at|\(at\)) \w+ (?:dot|\(dot\)) \w+"#, s) { return true }
        // phone, card, account and postal numbers; years and CVE numbers are fine
        var noIDs = s.replacingOccurrences(of: #"\bCVE[- ]\d{4}[- ]\d{4,7}\b"#, with: " ", options: [.regularExpression, .caseInsensitive])
        for m in WebText.matches(Self.money, noIDs) where m.filter(\.isNumber).count <= 7 { noIDs = noIDs.replacingOccurrences(of: m, with: " ") }     // asked about later
        for run in WebText.matches(#"\+?\d[\d\s().,-]*\d"#, noIDs) {
            let groups = run.split { !$0.isNumber }.filter { !($0.count == 4 && ($0.hasPrefix("19") || $0.hasPrefix("20"))) }
            if groups.contains(where: { $0.count >= 5 }) || groups.joined().count >= 7 { return true }
        }
        return noIDs.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).contains { t in
            let digits = t.filter(\.isNumber).count, letters = t.count - digits
            return t.count > 28 || (digits >= 4 && letters >= 2 && t.count >= 8) || (t.count >= 12 && digits > 0 && t.contains(where: \.isUppercase) && t.contains(where: \.isLowercase))
        }
    }

    /// Latin letters mixed with look-alikes of another script in one word.
    private func mixedScript(_ s: String) -> Bool {
        s.split(whereSeparator: \.isWhitespace).contains { w in
            let l = w.unicodeScalars.filter { $0.properties.isAlphabetic }
            let latin = l.filter { $0.isASCII || ($0.properties.name ?? "").hasPrefix("LATIN") }.count
            return latin > 0 && latin < l.count
        }
    }

    private func isRecentYear(_ w: String) -> Bool { Int(w.trimmingCharacters(in: .punctuationCharacters)).map { abs($0 - year) <= 1 } ?? false }

    /// The user's own sentence.
    private struct Said {
        let words: Set<String>, joined: Set<String>, numbers: Set<String>
        init(_ sentence: String) {
            let w = WebText.words(sentence)
            words = Set(w)
            joined = Set(zip(w, w.dropFirst()).map { $0 + $1 } + zip(zip(w, w.dropFirst()), w.dropFirst(2)).map { $0.0 + $0.1 + $1 })
            numbers = Set(WebText.matches(#"\d+(?:[.,:]\d+)*"#, sentence).map(Self.plain))
        }
        func has(_ w: String) -> Bool { words.contains(w) || joined.contains(w) || words.contains(w + "s") || (w.hasSuffix("s") && words.contains(String(w.dropLast()))) }
        static func plain(_ s: String) -> String { s.replacingOccurrences(of: ",", with: "") }
        /// Every number of the word was said, as digits or ("twenty") as a word.
        func hasNumber(_ word: String) -> Bool {
            WebText.matches(#"\d+(?:[.,:]\d+)*"#, word).allSatisfy { n in
                if numbers.contains(Self.plain(n)) { return true }
                guard let v = Int(n), v < 1000 else { return false }
                let f = NumberFormatter(); f.numberStyle = .spellOut; f.locale = Locale(identifier: "en_US")
                return WebText.words(f.string(from: NSNumber(value: v)) ?? "?").allSatisfy(words.contains)
            }
        }
    }
}
