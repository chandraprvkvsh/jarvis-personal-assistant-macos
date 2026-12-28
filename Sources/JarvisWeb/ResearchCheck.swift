import Foundation

/// Holds what the model wrote about the pages against the pages. Nothing it names, prices or states is used before it was found there by code.
struct ResearchCheck {
    let ask: String
    let limits: ResearchLimits
    /// Numbered from 1 in the order the model saw them.
    let pages: [WebPages.Page]

    /// "OPTION | name | price | 1, 3 | why"
    struct Line: Equatable { let key: String; let fields: [String] }
    static func lines(_ s: String) -> [Line] {
        // The model at times puts the page numbers on a line of their own.
        let joined = s.replacingOccurrences(of: #"\s*\n+\s*(?=\d{1,2}(?:\s*,\s*\d{1,2})*\s*(?:\n|$))"#, with: " | ", options: .regularExpression)
        return joined.split(whereSeparator: \.isNewline).compactMap { l in
            let t = l.trimmingCharacters(in: CharacterSet(charactersIn: " -*#`\t"))
            guard let g = ResearchLimits.groups(#"^\**(PICK|BEST|OPTION|ANSWER|POINT|CAVEAT|MISSING|SEARCH)\**(?:\s*\d{1,2})?\s*[|:]\s*(.+)$"#, t), let k = g[1], let rest = g[2] else { return nil }
            let key = k.uppercased() == "BEST" ? "OPTION" : k.uppercased()
            var f = rest.components(separatedBy: "|").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " *")) }
            // The title of a shop has such signs in it too: "Smart Plus 750W | 5 Jars | Ink Blue | ₹3,299 | 2 | ...". The price tells where the fields go on.
            if ["OPTION", "PICK"].contains(key), let i = f.indices.dropFirst().first(where: { f[$0] == "?" || WebText.has(#"^\W*"# + priceMark + #"[^|]{0,12}$"#, f[$0]) }), i > 1 { f.removeSubrange(1..<i) }
            return Line(key: key, fields: f)
        }
    }
    func cited(_ f: String?) -> [Int] {
        var seen: Set<Int> = []
        return WebText.matches(#"\d{1,2}"#, f ?? "").compactMap { Int($0) }.map { $0 - 1 }.filter { pages.indices.contains($0) && seen.insert($0).inserted }
    }

    // MARK: things to choose

    /// Written alike: "20,000 mAh" and "20000mAh".
    static func plain(_ s: String) -> String {
        WebText.fold(s).replacingOccurrences(of: #"(?<=\d),(?=\d{2,3}\b)|(?<=\d),(?=\d{3})"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=\d) (?=(?:mah|gb|tb|w|hz|inch|mm|kg|l|ltr)\b)"#, with: "", options: .regularExpression)
    }
    private func product(_ name: String) -> ProductName { ProductName(name, ask: ask) }
    func names(_ page: WebPages.Page, _ name: String) -> Bool { product(name).isNamed(in: page.source.title + " | " + page.text) }

    static let priceMark = #"(?:(?:₹|\brs\.?|\binr\b|\$|\busd\b)\s?(\d[\d,]*(?:\.\d{1,2})?)\s*(k\b|lakhs?\b|lacs?\b|crores?\b)?|\b(\d[\d,]*(?:\.\d{1,2})?)\s*(k\b|lakhs?\b|lacs?\b|crores?\b)?\s?(?:rupees|rs\b|inr\b|dollars|usd\b))"#
    /// The amount in what the model wrote as a price.
    static func price(_ s: String) -> Int? {
        if let g = ResearchLimits.groups(priceMark, s) { return ResearchLimits.value(g[1] ?? g[3], g[2] ?? g[4]) }
        return ResearchLimits.groups(#"^\D{0,3}(\d[\d,]*(?:\.\d+)?)\s*(k|lakhs?)?$"#, s).flatMap { ResearchLimits.value($0[1], $0[2]) }
    }
    /// What things cost now. "M.R.P. ₹2,999" is what one does not cost, nor is "Buy at ₹48,140" with the offer of some bank, nor a rate of "₹14,830 x 3m".
    private static func prices(on page: WebPages.Page) -> [(at: NSRange, value: Int)] {
        let text = page.text as NSString
        guard let rx = try? NSRegularExpression(pattern: priceMark, options: [.caseInsensitive]) else { return [] }
        return rx.matches(in: page.text, range: NSRange(location: 0, length: text.length)).compactMap { hit in
            func g(_ i: Int) -> String? { hit.range(at: i).location == NSNotFound ? nil : text.substring(with: hit.range(at: i)) }
            let from = max(0, hit.range.location - 24), before = text.substring(with: NSRange(location: from, length: hit.range.location - from))
            let end = NSMaxRange(hit.range), after = text.substring(with: NSRange(location: end, length: min(12, text.length - end)))
            guard let v = ResearchLimits.value(g(1) ?? g(3), g(2) ?? g(4)), !WebText.has(#"m\.?r\.?p\.?|strike|sav(?:e|ings?)\b|off\b|list price|\bwas\b|\bbuy at\b"#, before), !WebText.has(#"^\s*x \d"#, after) else { return nil }
            return (hit.range, v)
        }
    }
    func isTooDear(_ name: String) -> Bool {
        guard let most = limits.most else { return false }
        let own = product(name), values = pages.filter { own.isNamed(in: $0.source.title) }.map { p in
            Self.prices(on: p).filter { x in !WebText.has(#"up to|\bpay\b|fee|exchange|\+\s*$"#, (p.text as NSString).substring(with: NSRange(location: max(0, x.at.location - 12), length: min(12, x.at.location)))) }.map(\.value).filter { $0 * 3 > most }
        }.filter { !$0.isEmpty }
        return !values.isEmpty && values.allSatisfy { $0.min()! > most }
    }
    /// Is this amount, written as money, on the page next to the name? On a page about that one thing its title is enough.
    /// In a shop's list the price stands behind the name, and the next name behind the price: nothing else may be priced between the two.
    func shows(_ page: WebPages.Page, _ amount: Int, of name: String) -> Bool {
        let own = product(name), text = page.text as NSString
        let prices = Self.prices(on: page)
        let about = own.isNamed(in: page.source.title)
        func other(_ from: Int, _ to: Int) -> Bool { prices.contains { $0.value != amount && $0.at.location >= from && NSMaxRange($0.at) <= to } }
        return prices.contains { p in
            guard p.value == amount else { return false }
            if about { return true }
            let start = p.at.location, end = NSMaxRange(p.at)
            // The name, then its price.
            let back = NSRange(location: max(0, start - 400), length: min(400, start))
            if let named = own.places(in: text.substring(with: back)).last, !other(back.location + named.location, start) { return true }
            // "At ₹1,299 the Miisso Slim": only in running text, and close by.
            let ahead = text.substring(with: NSRange(location: end, length: min(120, text.length - end))).components(separatedBy: CharacterSet(charactersIn: "|\n")).first ?? ""
            return !ahead.contains("...") && own.isNamed(in: ahead)
        }
    }

    /// The candidates that stand on the pages, best first: a price within the limit before no price, the wanted shop and a second source before none.
    func options(_ l: [Line]) -> [ResearchOption] {
        var out: [(option: ResearchOption, rank: Int)] = []
        for x in l where ["PICK", "OPTION"].contains(x.key) {
            var name = AnswerCheck.speakable(x.fields[0])
            // The whole title of a shop: the name is what stands before the first comma or bracket.
            if name.count > 90, let cut = name.firstIndex(where: { ",(|;".contains($0) }), name.distance(from: name.startIndex, to: cut) >= 8 { name = String(name[..<cut]).trimmingCharacters(in: .whitespaces) }
            guard (2...140).contains(name.count), !WebText.has(#"^(?:none|n/a|not found|\?)$|\b(?:under|below|within) (?:rs\.? ?|₹ ?)?\d"#, name) else { continue }
            let at = pages.indices.filter { names(pages[$0], name) }
            guard !at.isEmpty, !out.contains(where: { product($0.option.name).isSame(as: product(name)) }) else { continue }
            var o = ResearchOption(name: name), sites: [String] = []
            for i in at where !sites.contains(where: { Self.sameOwner($0, pages[i].source.site) }) { sites.append(pages[i].source.site) }
            o.sites = sites
            func wanted(_ i: Int) -> Bool { limits.site.map { ResearchNotes.same(pages[i].source.site, $0) } ?? false }
            let order = at.filter(wanted) + at.filter { !wanted($0) }
            if let p = x.fields.dropFirst().first.flatMap(Self.price) {
                if let i = order.first(where: { shows(pages[$0], p, of: name) }) { o.price = p; o.priceSite = pages[i].source.site }
            }
            // Its own page when one was read. The page of another product that shows it on the side would mislead, and no page of one product belongs to two.
            func single(_ i: Int) -> Bool { WebText.has(#"/(?:dp|gp/product|p)/"#, pages[i].source.url.path) }
            func own(_ i: Int) -> Bool { let n = product(name); return n.words.count >= 2 && n.isNamed(in: pages[i].source.title) && !(single(i) && out.contains { $0.option.url == pages[i].source.url }) }
            o.url = (order.first { single($0) && own($0) } ?? order.first(where: own) ?? order.first { !single($0) }).map { pages[$0].source.url }
            if let p = o.price, let most = limits.most, p > most { continue }
            if o.price == nil, isTooDear(name) { continue }
            // Its own pages must say it, not some other page about some other thing.
            if let why = x.fields.dropFirst(3).first.map(AnswerCheck.speakable), why.count >= 8, why.count <= 200, at.contains(where: { AnswerCheck.supports(pages[$0].text + " " + pages[$0].source.title, why, query: ask + " " + name) }) { o.why = Self.sentence(why) }
            // "On Amazon": what is priced there goes before what more sites name and somebody else sells.
            let priced = o.price != nil || (limits.most == nil && limits.site == nil), there = limits.site.map { s in o.priceSite.map { ResearchNotes.same($0, s) } ?? false } ?? true
            out.append((o, (!priced ? 5 : there ? 0 : 3) + (sites.count >= 2 ? 0 : 2) + (limits.site == nil || at.contains(where: wanted) ? 0 : 1)))
        }
        var sorted = out.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element.option)
        if limits.cheapest { sorted = sorted.enumerated().sorted { ($0.element.price ?? .max, $0.offset) < ($1.element.price ?? .max, $1.offset) }.map(\.element) }
        return Array(sorted.prefix(5))
    }

    // MARK: things to state

    /// "cdn.amazon.in" and "amazon.in" are one source, not two.
    static func sameOwner(_ a: String, _ b: String) -> Bool {
        func root(_ s: String) -> String { let l = s.split(separator: "."), n = l.count >= 3 && ["co", "com", "org", "net", "gov", "ac", "nic", "edu"].contains(l[l.count - 2]) ? 3 : 2; return l.suffix(n).joined(separator: ".") }
        return root(a) == root(b)
    }

    static func sentence(_ s: String) -> String {
        let t = ResearchNotes.closed(s.trimmingCharacters(in: CharacterSet(charactersIn: " ;,-")))
        return t.prefix(1).uppercased() + t.dropFirst()
    }
    /// The sites that say it. A sentence put together from several pages counts only with the pages the model named, and as one source.
    func backing(_ s: String, _ named: [Int]) -> [String]? {
        var sites: [String] = []
        for p in pages where !sites.contains(where: { Self.sameOwner($0, p.source.site) }) && AnswerCheck.supports(p.text + " " + p.source.title, s, query: ask) && says(p, s) { sites.append(p.source.site) }
        if !sites.isEmpty {
            let first = named.map { pages[$0].source.site }.filter(sites.contains)
            return first.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } } + sites.filter { !first.contains($0) }
        }
        // Far apart, so that a figure of one page never stands next to a word of the other.
        guard named.count >= 2, named.count <= 4 else { return nil }
        let joined = named.map { pages[$0].source.title + " " + pages[$0].text }.joined(separator: String(repeating: " ", count: 620))
        return AnswerCheck.supports(joined, s, query: ask) ? [pages[named[0]].source.site] : nil
    }
    /// Half of the words, and one of the figures if there are any. Only for a page the model named: less than `backing`, which stands on its own.
    func touches(_ p: Int, _ s: String) -> Bool {
        let page = pages[p].source.title + " " + pages[p].text, asked = AnswerCheck.numbers(ask), figures = AnswerCheck.numbers(s).subtracting(asked)
        let text = Set(WebText.words(page).map { $0.prefix(5) }), own = Set(WebText.words(s).filter { $0.count >= 4 && !$0.contains(where: \.isNumber) })
        return (figures.isEmpty || !figures.isDisjoint(with: AnswerCheck.numbers(page))) && own.filter { text.contains($0.prefix(5)) }.count * 2 >= own.count
    }
    /// A sentence without a figure or a name of its own needs more of its words on a page to count as said there.
    private func says(_ p: WebPages.Page, _ s: String) -> Bool {
        let asked = AnswerCheck.numbers(ask), proof = AnswerCheck.numbers(s).subtracting(asked)
        if !proof.isEmpty { return true }
        let known = Set(WebText.words(ask)), text = Set(WebText.words(p.text + " " + p.source.title).map { $0.prefix(5) }), own = Set(WebText.words(s).filter { $0.count >= 4 && !known.contains($0) })
        return own.isEmpty || own.filter { text.contains($0.prefix(5)) }.count * 100 >= own.count * 55
    }
    func points(_ l: [Line]) -> [ResearchPoint] {
        var out: [ResearchPoint] = []
        for x in l where ["ANSWER", "POINT"].contains(x.key) {
            let s = Self.sentence(AnswerCheck.speakable(x.fields[0]))
            guard s.count >= 8, s.count <= 280, !WebText.has(#"^not found\b"#, s), !out.contains(where: { Self.alike($0.text, s) }) else { continue }
            let at = cited(x.fields.dropFirst().first)
            guard let sites = backing(s, at) else {
                // "Go is the safer pick for you" stands on no page. It may be said as Jarvis' own conclusion when it names nothing and counts nothing that the pages do not.
                if x.key == "ANSWER", out.isEmpty, !at.isEmpty, AnswerCheck.numbers(s).isSubset(of: AnswerCheck.numbers(ask)), AnswerCheck.missing(at.map { pages[$0].source.title + " " + pages[$0].text }.joined(separator: " "), s, query: ask).isEmpty {
                    out.append(ResearchPoint(text: s, sites: at.map { pages[$0].source.site }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }, concluded: true))
                }
                continue
            }
            out.append(ResearchPoint(text: s, sites: sites))
        }
        return Array(out.prefix(7))
    }
    static func alike(_ a: String, _ b: String) -> Bool {
        let x = Set(WebText.words(a).filter { $0.count > 3 }), y = Set(WebText.words(b).filter { $0.count > 3 })
        return x.intersection(y).count * 10 >= min(x.count, y.count) * 8
    }
    func caveat(_ l: [Line]) -> String {
        guard let x = l.first(where: { $0.key == "CAVEAT" }) else { return "" }
        let s = Self.sentence(AnswerCheck.speakable(x.fields[0]))
        return s.count >= 8 && s.count <= 200 && !WebText.has(#"^(?:none|n/a)\b"#, s) && backing(s, cited(x.fields.dropFirst().first)) != nil ? s : ""
    }
}
