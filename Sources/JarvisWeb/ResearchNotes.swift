import Foundation

/// One thing to choose, as far as code could find it on the pages.
public struct ResearchOption: Codable, Sendable, Equatable {
    public var name: String
    public var price: Int?
    /// Where that price stood.
    public var priceSite: String?
    /// Checked against the pages; empty when nothing was left of it.
    public var why = ""
    /// The sites that name it.
    public var sites: [String] = []
    public var url: URL?
}

public struct ResearchPoint: Codable, Sendable, Equatable {
    public var text: String
    /// The sites that say it.
    public var sites: [String]
    /// No page says it in so many words: the model concludes it from these sites, and it is said to be that.
    public var concluded: Bool?
}

/// Everything a research found, for the screen and for questions about it later. Words of the web: said and shown, never acted on.
public struct ResearchNotes: Codable, Sendable, Equatable {
    public struct Page: Codable, Sendable, Equatable { public let source: WebSource; let text: String }
    public var limits: ResearchLimits
    /// Best first.
    public var options: [ResearchOption] = []
    /// The answer first, then what stands beside it.
    public var points: [ResearchPoint] = []
    public var caveat = ""
    public var searches: [String] = []
    public var read: [Page] = []
    public var seconds = 0
    /// The time ran out, or the model stopped, before all was checked.
    public var cutShort = false

    /// Addresses for the screen: what the answer rests on first.
    var sources: [WebSource] {
        let named = Set(options.compactMap(\.url)), sites = Set(points.flatMap(\.sites) + options.flatMap(\.sites))
        let all = read.map(\.source)
        return all.filter { named.contains($0.url) } + all.filter { !named.contains($0.url) && sites.contains($0.site) } + all.filter { !named.contains($0.url) && !sites.contains($0.site) }
    }
    var isEmpty: Bool { options.isEmpty && points.isEmpty }

    // MARK: spoken

    /// At most four sentences: the pick with its price, why, and one caveat.
    func spoken() -> String {
        if let first = options.first {
            var s = ["Research done: I'd go for the \(Self.short(first.name))\(priceClause(first))."]
            if !first.why.isEmpty { s.append(Self.closed(first.why)) }
            s.append(warning(first))
            if options.count > 1 { s.append(options.count == 2 ? "One more option is on your screen." : "\(options.count - 1) more options are on your screen.") }
            return s.joined(separator: " ")
        }
        guard let first = points.first else { return "" }
        var s = [(first.concluded == true ? "Research done, and this is my own conclusion: " : "Research done: ") + Self.closed(first.text)], used = first.sites
        // About 20 seconds of talking. The warning goes before a second fact; that one stands on the screen.
        if points.count > 1, [first.text, points[1].text, caveat].joined(separator: " ").split(separator: " ").count <= 45 { s.append(Self.closed(points[1].text)); used += points[1].sites }
        if first.sites.count < 2, first.concluded != true { s.append("I found that on only one site, \(first.sites.first ?? "the web").") } else if !caveat.isEmpty { s.append(Self.closed(caveat)) }
        if first.sites.count >= 2 || first.concluded == true { s.append(AnswerCheck.credit(used.compactMap { WebSource(title: "", address: "https://" + $0) }).trimmingCharacters(in: .whitespaces)) }
        return s.joined(separator: " ")
    }

    private func onSite(_ site: String?) -> Bool { limits.site.map { w in site.map { Self.same($0, w) } ?? false } ?? true }
    static func same(_ site: String, _ wanted: String) -> Bool { site == wanted || site.hasSuffix("." + wanted) }

    private func priceClause(_ o: ResearchOption) -> String {
        guard let p = o.price, let at = o.priceSite else { return "" }
        return onSite(at) && limits.site != nil ? ", listed at \(ResearchLimits.spoken(p, limits.currency)) on \(at)" : ", which \(at) gives at \(ResearchLimits.spoken(p, limits.currency))"
    }
    /// What the user must know before relying on it. What code knows goes before what the model wrote.
    private func warning(_ o: ResearchOption) -> String {
        if o.price == nil, let s = limits.site { return "I could not read a price for it on \(s), so check that it is within your budget." }
        if o.price == nil, limits.most != nil { return "I could not find its price, so check that it is within your budget." }
        if !onSite(o.priceSite), let s = limits.site { return "I could not read the price on \(s) itself, so check it there." }
        if o.sites.count < 2 { return "Only one site I read names it, so take that with care." }
        if !caveat.isEmpty, !isAboutAnother(o) { return Self.closed(caveat) }
        return o.price != nil ? "Prices change, so check before you buy." : "That is from \(o.sites.prefix(2).joined(separator: " and "))."
    }

    /// A pick without a confirmed reason gives way to the first option that has one, is known as well and has its price from the same kind of place.
    mutating func preferReasons() {
        guard !limits.cheapest, let pick = options.first, pick.why.isEmpty,
              let i = options.firstIndex(where: { !$0.why.isEmpty && $0.sites.count >= pick.sites.count && (pick.price == nil || ($0.price != nil && (onSite($0.priceSite) || !onSite(pick.priceSite)))) }) else { return }
        options.insert(options.remove(at: i), at: 0)
    }

    /// A caveat about an option that was not picked belongs on the screen, not beside the pick.
    private func isAboutAnother(_ pick: ResearchOption) -> Bool {
        if ProductName(pick.name, ask: "").isAboutAnother(caveat, others: options.filter { $0.name != pick.name }.map { ProductName($0.name, ask: "") }) { return true }
        let said = Set(WebText.words(caveat)), own = Set(WebText.words(pick.name))
        // "The 1.2L capacity may be too small", beside a kettle of 1.8 litres: the size of another one.
        func sizes(_ s: String) -> Set<String> { Set(WebText.matches(#"\b\d+(?:\.\d+)? ?(?:mah|gb|tb|w|l|litres?|liters?|watts?|inch(?:es)?|jars?|ports?|kg)\b"#, s).map { $0.lowercased().replacingOccurrences(of: #"[ -]|itres?|iters?|atts?|(?<=jar|port)s"#, with: "", options: .regularExpression) }) }
        let mine = sizes(pick.name + " " + pick.why), foreign = sizes(caveat).subtracting(mine)
        if !foreign.isEmpty, options.contains(where: { $0.name != pick.name && !foreign.isDisjoint(with: sizes($0.name)) }) { return true }
        return own.isDisjoint(with: said.subtracting(QueryGuard.common).subtracting(WebText.words(limits.site ?? ""))) && options.contains { o in !Set(WebText.words(Self.short(o.name))).subtracting(own).subtracting(QueryGuard.common).isDisjoint(with: said) }
    }

    /// "Amazon Basics 20000 mAh Power Bank | 22.5W Fast Charging | ..." is too long to say.
    public static func short(_ name: String) -> String {
        // A mark at the very beginning ends nothing: "(Renewed) Sony ..." is the renewed Sony, "| JBL ..." the JBL.
        let edge = CharacterSet(charactersIn: "|,(); -:."), rest = name.replacingOccurrences(of: #"^\s*\(([^)]*)\)[\s|,;]*"#, with: "$1 ", options: .regularExpression)
        let from = rest.unicodeScalars.firstIndex { !edge.contains($0) }.map { String(rest[$0...]) } ?? name
        // A shop puts "2 Years Warranty" into the middle of the name.
        let cut = (from.components(separatedBy: CharacterSet(charactersIn: "|,(;")).first ?? from).replacingOccurrences(of: #"(?i)\b\d+ years? warranty\b ?"#, with: "", options: .regularExpression)
        let bare = cut.replacingOccurrences(of: #"(?i)(?<=\S )(?:with|built-in|inbuilt|(?:super |ultra |turbo )?fast[ -]charging)\b.*$"#, with: "", options: .regularExpression)
        var w = bare.split(separator: " ").prefix(7)
        while w.count > 1, ["in", "with", "for", "and", "of", "on", "by", "to", "from", "the", "a", "&", "w/", "-", "electric", "stainless", "steel"].contains(w.last!.lowercased()) { w.removeLast() }
        return w.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -:."))
    }
    /// For a further search: "20000mAh" would look like a code or an account number to the query guard, and the name does without it.
    public static func searchable(_ name: String) -> String { short(name).split(separator: " ").filter { $0.filter(\.isNumber).count < 4 }.joined(separator: " ") }
    static func closed(_ s: String) -> String { s.last.map { ".!?".contains($0) } == true ? s : s + "." }

    // MARK: on the screen

    /// The checked findings in full. The addresses are kept apart (`WebFinding.sources`).
    public func report(on query: String) -> String {
        var out = ["Research: \(query)"]
        if !limits.words.isEmpty { out.append("Limits: \(limits.words)") }
        if !options.isEmpty {
            out.append("")
            for (i, o) in options.enumerated() {
                let price = o.price.map { p in ResearchLimits.spoken(p, limits.currency) + (o.priceSite.map { " (\($0))" } ?? "") } ?? "no price found"
                out.append("\(i + 1). \(o.name): \(price)")
                if !o.why.isEmpty { out.append("   \(o.why)") }
                out.append("   Named by: \(o.sites.joined(separator: ", "))" + (o.url.map { "\n   \($0.absoluteString)" } ?? ""))
            }
        }
        if !points.isEmpty { out.append(""); out += points.map { "- \($0.concluded == true ? "My conclusion: " : "")\(Self.closed($0.text)) (\($0.sites.joined(separator: ", ")))" } }
        if !caveat.isEmpty { out += ["", "Note: \(Self.closed(caveat))"] }
        if let s = limits.site, !options.isEmpty, !options.contains(where: { $0.price != nil && onSite($0.priceSite) }) { out += ["", "No price could be read on \(s) itself."] }
        out += ["", "Read \(read.count) pages in \(seconds) seconds" + (cutShort ? "; there was no time to check every line twice" : "") + ". Searched for: " + searches.joined(separator: "; ") + "."]
        return out.joined(separator: "\n")
    }

    // MARK: questions about it, answered without a model

    public var withoutReasons: ResearchNotes { var n = self; for i in n.options.indices { n.options[i].why = "" }; n.caveat = ""; return n }

    public enum Question: Equatable, Sendable { case why, option(Int), other, cheapest, price }
    /// Which option a question turns to, when `focus` is the one last talked about. nil: it stays.
    public func turned(by q: Question, from focus: Int) -> Int? {
        switch q {
        case .option(let i): return options.indices.contains(i) ? i : nil
        case .other: return Self.other(than: focus, of: options.count)
        case .cheapest: return options.indices.filter { options[$0].price != nil }.min { options[$0].price! < options[$1].price! }
        case .why, .price: return nil
        }
    }
    /// "The other one": the next in the list, and after the last one the first.
    private static func other(than i: Int, of n: Int) -> Int? { n > 1 ? (i + 1 < n ? i + 1 : 0) : nil }

    public func answer(_ q: Question, focus: Int = 0) -> String {
        let looked = options.indices.contains(focus) ? options[focus] : options.first
        switch q {
        case .other: return answer(.option(Self.other(than: focus, of: options.count) ?? 1))
        case .why:
            guard let o = looked else {
                guard let p = points.first else { return "I have no pick to explain." }
                // What stands behind the answer, not the answer again.
                let behind = points.dropFirst().filter { !spoken().contains($0.text) }.prefix(2)
                // Each of the two is credited to its own site.
                let from = behind.compactMap(\.sites.first).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                if !behind.isEmpty { return behind.map { Self.closed($0.text) }.joined(separator: " ") + " That is from \(from.joined(separator: " and "))." }
                return "Because \(p.sites.count < 2 ? "\(p.sites.first ?? "one site") says so, and I found it nowhere else" : "\(p.sites.prefix(3).joined(separator: " and ")) agree on it")."
            }
            var s = [o.why.isEmpty ? "" : Self.closed(o.why)]
            // Which sites stands in the report on the screen; read aloud, addresses say nothing.
            s.append(o.sites.count < 2 ? "Only one site I read names it, so it is a weak pick." : "\(o.sites.count) of the sites I read name it.")
            if let p = o.price, let most = limits.most { s.append("At \(ResearchLimits.spoken(p, limits.currency)) it is \(p == most ? "just at" : "within") your limit.") }
            return s.filter { !$0.isEmpty }.joined(separator: " ")
        case .option(let i):
            guard !options.isEmpty else { return "That research had one answer and no options." }
            guard options.indices.contains(i) else { return options.count == 1 ? "There is only one option I could confirm: the \(Self.short(options[0].name))." : "I have only \(options.count) options." }
            let o = options[i]
            return ["\(["The first", "The second", "The third", "The fourth", "The fifth"][min(i, 4)]) option is the \(Self.short(o.name))\(o.price == nil ? ", but I found no price for it" : priceClause(o)).", o.why.isEmpty ? "" : Self.closed(o.why)].filter { !$0.isEmpty }.joined(separator: " ")
        case .cheapest:
            guard let o = turned(by: .cheapest, from: focus).map({ options[$0] }) else { return "I have no confirmed prices to compare." }
            return "The cheapest of them is the \(Self.short(o.name))\(priceClause(o))."
        case .price:
            guard let o = looked else { return "I have no price for that." }
            guard let p = o.price, let at = o.priceSite else { return "I could not find a price for the \(Self.short(o.name))." }
            return "\(ResearchLimits.spoken(p, limits.currency)), from \(at)."
        }
    }

    /// "The battery capacity of the second one": which option is meant, counted from 0. nil: none is named, so it is the one last talked about.
    public static func option(in question: String) -> Int? {
        let q = question.lowercased()
        guard let r = q.range(of: #"\b(?:first|second|third|fourth|fifth|other|1st|2nd|3rd|4th|5th)(?= (?:one|option|choice|pick|product|model|result)\b)|\b(?:option|number) (?:one|two|three|four|five|[1-5])\b"#, options: .regularExpression) else { return nil }
        let w = q[r].split(separator: " ").last.map(String.init) ?? ""
        return [["first", "1st", "one", "1"], ["second", "2nd", "two", "2", "other"], ["third", "3rd", "three", "3"], ["fourth", "4th", "four", "4"], ["fifth", "5th", "five", "5"]].firstIndex { $0.contains(w) }
    }
    /// The same, also by a word of its name that no other option has: "does the Butterfly have ...". `focus` is the one last talked about.
    public func option(meant question: String, focus: Int, asked: String) -> Int? {
        if WebText.has(#"\bother (?:one|option|choice)\b"#, question) { return Self.other(than: focus, of: options.count) ?? 1 }
        if let i = Self.option(in: question) { return i }
        if WebText.has(Self.pick, question) { return 0 }
        let hits = named(in: question, asked: asked)
        return hits.count == 1 ? hits[0] : nil
    }
    private static let pick = #"\b(?:your (?:top |best )?(?:pick|choice|recommendation|suggestion)|the one (?:that )?you (?:picked|chose|recommend(?:ed)?|suggest(?:ed)?))\b"#
    /// The options of which a word is said that no other one has.
    private func named(in question: String, asked: String) -> [Int] {
        let said = Set(WebText.words(question)), own = options.map { Set(ProductName($0.name, ask: asked).words) }
        return own.indices.filter { i in own[i].contains { w in w.count >= 4 && said.contains(w) && !QueryGuard.common.contains(w) && !own.enumerated().contains { $0.offset != i && $0.element.contains(w) } } }
    }

    // MARK: several of them, compared by code

    /// All options a sentence means, best first: "the first two", "the second and the third", "them", names. `group`: those talked about last.
    /// nil: it also speaks of something else (a warranty, a product that is not on the list), and the list alone cannot answer it.
    public func items(in question: String, focus: Int, group: [Int], asked: String) -> [Int]? {
        var q = " " + WebText.words(question.lowercased()).joined(separator: " ") + " ", out: [Int] = []
        func take(_ pattern: String, _ found: (String) -> [Int]) {
            for m in WebText.matches(pattern, q) { out += found(m); q = q.replacingOccurrences(of: m, with: " ") }
        }
        let order = [["first", "1st", "one", "1"], ["second", "2nd", "two", "2"], ["third", "3rd", "three", "3"], ["fourth", "4th", "four", "4"], ["fifth", "5th", "five", "5"]]
        func number(_ m: String) -> Int { WebText.words(m).compactMap { w in order.firstIndex { $0.contains(w) } }.last ?? 0 }
        take(#"\b(?:first|top|best) (?:two|three|four|five|[2-5])\b"#) { Array(0...number($0)) }
        take(#"\bother (?:one|option|choice)\b"#) { _ in Self.other(than: focus, of: options.count).map { [$0] } ?? [] }
        take(#"\b(?:first|second|third|fourth|fifth|1st|2nd|3rd|4th|5th)\b|\b(?:option|number) (?:one|two|three|four|five|[1-5])\b"#) { [number($0)] }
        take(Self.pick) { _ in [0] }
        take(#"\ball(?: of)?(?: the)?(?: them| these| those| three| four| five)?\b|\bthem all\b|\beach\b"#) { _ in Array(options.indices) }
        let names = named(in: question, asked: asked); out += names
        if out.isEmpty { take(#"\b(?:both|the two|these two|those two|them|they|these|those)\b"#) { m in group.count > 1 ? group : m.contains("two") || m.contains("both") ? Array(options.indices.prefix(2)) : Array(options.indices) } }
        take(#"\b(?:it|this one|that one)\b"#) { _ in [focus] }
        let known = Set(options.flatMap { WebText.words($0.name) } + WebText.words(thingOf(asked))).union(Self.idle)
        guard WebText.words(q).allSatisfy({ known.contains($0) || $0.count < 2 }) else { return nil }
        return Set(out).sorted()
    }
    /// The same while there is no list yet: "compare the first two", but not "compare oak and pine".
    public static func speaksOnlyOfTheList(_ question: String, asked: String) -> Bool { ResearchNotes(limits: .read(asked)).items(in: question, focus: 0, group: [], asked: asked) != nil }
    /// "The first two", "the second and the third", whatever else the sentence speaks of.
    public func several(in question: String) -> [Int] {
        let order = ["first", "second", "third", "fourth", "fifth"], q = question.lowercased()
        if let m = WebText.matches(#"\b(?:first|top|best) (?:two|three|[23])\b"#, q).first { return Array(options.indices.prefix(m.hasSuffix("three") || m.hasSuffix("3") ? 3 : 2)) }
        return Set(WebText.words(q).compactMap { order.firstIndex(of: $0) }).filter(options.indices.contains).sorted()
    }
    /// Words of a comparison that name nothing.
    private static let idle: Set<String> = Set("please hey jarvis ok okay and or but so now then can could would will you do does did how what which is are was be the of to with against versus vs than from for by between in on me us give show tell send get have want need there compare compares comparing comparison difference differences differ one ones two both option options choice choices pick picks product products cheaper cheapest costlier pricier expensive affordable less more lower higher price prices priced cost costs rupees link links open read up url page address web buy order find where online again that this it its".split(separator: " ").map(String.init))

    /// Which of these costs less, and by how much. Only the prices of the list, and never a guess where one is missing.
    public func cheaper(of items: [Int]) -> (text: String, option: Int?) {
        let i = items.filter(options.indices.contains), priced = i.filter { options[$0].price != nil }.sorted { options[$0].price! < options[$1].price! }
        func name(_ k: Int) -> String { "the " + Self.short(options[k].name) }
        func money(_ n: Int) -> String { ResearchLimits.spoken(n, limits.currency) }
        guard let low = priced.first else { return ("I found no price for \(i.count == 2 ? "either" : "any") of them, so I can't say which is cheaper.", nil) }
        // "On amazon.in" only where the two prices are from different shops.
        let several = Set(priced.compactMap { options[$0].priceSite }).count > 1
        func price(_ k: Int) -> String { money(options[k].price!) + (several ? options[k].priceSite.map { " on \($0)" } ?? "" : "") }
        let missing = i.filter { options[$0].price == nil }, none = missing.map(name).joined(separator: " and ")
        guard priced.count > 1 else { return ("I found no price for \(none), so I can't say which is cheaper. \(Self.capital(name(low))) is \(price(low)).", nil) }
        let rest = missing.isEmpty ? "" : " I found no price for \(none)."
        if priced.count == 2 {
            let gap = options[priced[1]].price! - options[low].price!
            if gap == 0 { return ("\(Self.capital(name(low))) and \(name(priced[1])) cost the same, \(money(options[low].price!)).\(rest)", nil) }
            return ("\(Self.capital(name(low))) is \(money(gap)) cheaper, at \(price(low)) against \(price(priced[1])) for \(name(priced[1])).\(rest)", low)
        }
        return ("The cheapest of them is \(name(low)), at \(price(low)). " + priced.dropFirst().map { "\(Self.capital(name($0))) is \(price($0))" }.joined(separator: ", ") + ".\(rest)", low)
    }
    /// The options side by side: the price first, then the reason of each, as they stand in the list.
    public func comparison(of items: [Int]) -> String {
        let reasons = items.count > 2 ? [] : items.filter { options.indices.contains($0) && !options[$0].why.isEmpty }.map { "\(["First", "Second", "Third", "Fourth", "Fifth"][min($0, 4)]), the \(Self.short(options[$0].name)): \(Self.closed(options[$0].why))" }
        return ([cheaper(of: items).text] + reasons).joined(separator: " ")
    }
    private static func capital(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    /// The addresses of these options, for the screen. Of one without a page of its own, the pages that were read about it.
    public func links(of items: [Int], asked: String) -> String {
        if options.isEmpty { return sources.isEmpty ? "I have no link for that." : sources.prefix(3).map(\.url.absoluteString).joined(separator: "\n") }
        return items.filter(options.indices.contains).map { i in
            let o = options[i], name = Self.short(o.name)
            if let u = o.url { return "The \(name): \(u.absoluteString)" }
            let named = only(WebPages(query: "", pages: read.map { WebPages.Page(source: $0.source, text: $0.text) }), about: o, asked: asked).sources.prefix(3).map(\.url.absoluteString)
            return named.isEmpty ? "I have no link for the \(name)." : "I have no page of its own for the \(name). It is named here:\n" + named.joined(separator: "\n")
        }.joined(separator: "\n")
    }
    /// "Which of them is the lightest": about all of them.
    static func isAboutAll(_ question: String) -> Bool { WebText.has(#"\b(?:them|they|these|those|which (?:one|option)|all of|any of|both)\b"#, question) && option(in: question) == nil }
    /// The option a question is about. nil: about all of them, or there are none.
    public func meant(_ question: String, focus: Int = 0, asked: String = "") -> ResearchOption? {
        if let i = option(meant: question, focus: focus, asked: asked) { return options.indices.contains(i) ? options[i] : nil }
        return Self.isAboutAll(question) ? nil : options.indices.contains(focus) ? options[focus] : options.first
    }
    /// The pages again, for a question that needs reading. For a question about one option only what they say about that one: the capacity of another
    /// product stood on the same page, and was told as its own.
    public func pages(for question: String, focus: Int = 0, asked: String = "", only one: Int? = nil) -> WebPages {
        let o = one.map { options[$0] } ?? meant(question, focus: focus, asked: asked), pick = o?.name ?? "", want = Set(WebText.words(question + " " + pick).filter { $0.count > 3 })
        let query = [Self.short(pick), question].filter { !$0.isEmpty }.joined(separator: " "), all = WebPages(query: query, pages: read.map { WebPages.Page(source: $0.source, text: $0.text) })
        let own = o.map { only(all, about: $0, asked: asked) } ?? all
        let best = own.pages.enumerated().map { ($0.offset, Set(WebText.words($0.element.text)).intersection(want).count, $0.element) }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }.prefix(5)
        return WebPages(query: query, pages: best.map(\.2), about: own.about)
    }
    /// What `found` says about this one option.
    public func only(_ found: WebPages, about o: ResearchOption, asked: String) -> WebPages {
        let f = ProductFocus(name: ProductName(o.name, ask: asked), others: options.filter { $0.name != o.name }.map { ProductName($0.name, ask: asked) })
        return WebPages(query: Self.short(o.name) + " " + found.query, pages: found.pages.compactMap { f.name.part(of: $0, others: f.others) }, about: f)
    }
    /// Pages about the kind of thing: used whole, but what one of them says of another product is still no answer.
    public func general(_ found: WebPages, about o: ResearchOption, asked: String) -> WebPages {
        var p = found; p.about = only(found, about: o, asked: asked).about; p.general = true; return p
    }
    /// The option that `question` is about, for one more search, with the kind of thing it is.
    public func subject(asked: String, question: String = "", focus: Int = 0) -> String? {
        guard let o = meant(question, focus: focus, asked: asked) else { return nil }
        let name = Self.searchable(o.name), have = Set(WebText.words(name))
        return ([name] + WebText.words(Researcher.kind(of: asked)).filter { !have.contains($0) && !$0.contains(where: \.isNumber) }).joined(separator: " ")
    }
    private func thingOf(_ asked: String) -> String { Researcher.thing(of: asked) }
}
