import Foundation
import KitAdvice
import JarvisBrain
import JarvisCore
import JarvisLLM
import JarvisScheduler
import JarvisWeb

/// What the user says to start research, and about what it found. Read by rules, so it works every time and at once.
enum ResearchAsk: Equatable {
    case about(ResearchNotes.Question)
    /// Everything on the screen.
    case details
    /// "Compare the first two", "which one is cheaper", "give me the link". Which options are meant, only the list can tell.
    case compare, cheaper, link

    private static let polite = #"^(?:(?:please|hey|ok(?:ay)?|jarvis|now|so|(?:can|could|would|will) you(?: please)?|i want you to|i need you to|i'd like you to|go(?: and)?)[ ,]+)*"#
    private static let forMe = #"(?:(?: for me| please| quickly| online| on the (?:web|internet)))*"#
    private static let verb = Rx(polite + #"(?:(?:do|run|start)(?: me)? (?:(?:some|a|an|bit of|a bit of|quick|deep|proper|thorough|little) )*(?:research|deep[- ]dive|investigation)|research|deep[- ]dive)"# + forMe + #"(?: (?:on|about|into|for|to find(?: out)?|and (?:find(?: out)?|tell me)|whether))?"# + forMe + #"[ ,:]+(.+)$"#)
    /// "The research budget is approved", "research paper is due": the word as a thing.
    private static let noun = Rx(#"^(?:the |my |our )?research (?:(?:budget|paper|papers|team|grant|report|proposal|work|note|notes|plan|project|intern|call|meeting|deck|phase)\b|(?:\w+ ){0,2}(?:is|are|was|were|has|needs?|got|went) )"#)
    private static let recommend = Rx(polite + #"(?:(?:find|get|suggest|recommend)(?: me| us)? .+|(?:what(?:'s| is| are)|which(?: is| are)?|which .+ should i (?:buy|get)) .+)$"#)

    static let why = Rx(#"^(?:(?:but|and|so|ok|okay)[ ,]+)*(?:why (?:that|this)(?: one)?|why (?:do|did|would) you (?:pick|choose|chose|suggest|recommend|prefer)\b.*|why not .+|what makes (?:it|that|that one|this one) .+)$"#)
    private static let justWhy = Rx(#"^(?:(?:but|and|so)[ ,]+)*why(?: is that| so)?$"#)
    private static let option = Rx(#"^(?:(?:and|so|ok|okay)[ ,]+)*(?:(?:what(?:'s| is| was| about)|tell me(?: about)?|give me|how about|which (?:is|was)) )?(?:the |your )?(first|second|third|fourth|next|other|1st|2nd|3rd) (?:best )?(?:option|choice|pick|recommendation)s?$|^(?:what(?:'s| is| was| about)|tell me(?: about)?|give me|how about) (?:the )?(first|second|third|fourth|next|other)(?: best)?(?: one)?$|^(?:what(?:'s| is| are| were)|any|give me|tell me) (?:the |any |your )?(other|else) (?:options|choices)$"#)
    private static let own = Rx(#"\b(?:options?|choices?|picks?|recommendations?|research|findings)\b"#)
    private static let more = Rx(#"^(?:(?:please|and|ok|okay|can you|could you)[ ,]+)*(?:(?:(?:send|give|show|tell|read|open)(?: me)?(?: (?:the|your|some|all(?: of)?(?: the)?))? (?:(?:more|full|further|whole|complete) )?(?:details?|findings|research|sources|links|research report|report (?:on|of|about) (?:the|your|that) research|research (?:report|results|findings))(?: (?:of|on|about|from) (?:it|that|this|(?:the|your|that) research))?)|(?:more|further|full) details?|tell me more(?: about (?:it|that|the research))?)(?: please)?$"#)
    private static let cheapest = Rx(#"^(?:(?:and|so|ok)[ ,]+)*(?:which (?:one )?is (?:the )?cheapest|what(?:'s| is) the cheapest(?: one| option)?|(?:is there )?any(?:thing| of them) cheaper|the cheapest one)$"#)
    private static let comparing = Rx(polite + #"(?:compare\b.*|(?:show|give)(?: me)? a comparison\b.*|how do(?:es)? .+ compare\b.*|(?:what(?:'s| is| are) )?(?:the )?differences? between .+)$"#)
    private static let costsLess = Rx(#"^(?:(?:and|but|so|ok|okay)[ ,]+)*(?:which|what|is|are)\b.*\b(?:cheaper|costlier|pricier|(?:less|more) (?:expensive|affordable)|costs? (?:less|more))\b.*$"#)
    private static let address = Rx(polite + #"(?:(?:(?:(?:send|give|show|tell|share|get|open|read)(?: me)?(?: up)?|(?:what|where)(?:'s| is)|(?:can|could|may) i (?:get|have|see)|do you have|i (?:want|need)) )?(?:(?:the|a|its|that|your|any) )?(?:(?:first|second|third|fourth|fifth|1st|2nd|3rd|4th|5th) )?(?:(?:product|shop|shopping|buying|page) )?(?:links?|url|web address)(?: (?:to|for|of) .+)?(?: (?:again|please))*|where (?:can|do|could) i (?:buy|order|get) (?:it|that one|this one|the .+ (?:one|option)))$"#)
    private static let pick = Rx(#"^(?:(?:and|but|so|ok|okay)[ ,]+)*(?:(?:what|which)(?:'s| is| was| one is| one was) your (?:top |best )?(?:pick|choice|recommendation|suggestion)|which (?:one )?(?:do|did|would) you (?:pick|choose|recommend|suggest))$"#)
    private static let price = Rx(#"^(?:(?:and|so|ok)[ ,]+)*(?:how much (?:is|does|was) (?:it|that|that one)(?: cost)?|what(?:'s| is| does) (?:the|its) (?:price|cost)|what does it cost)$"#)
    /// A question about the thing that was found: "is it allowed on a flight", "does that one have USB C".
    private static let aboutIt = Rx(#"^(?:(?:and|but|so|ok|okay)[ ,]+)*(?:is|are|does|do|can|will|has|have|how|what|when|where|which|who|any)\b.*\b(?:it|its|that one|this one|they|them|these|those|your (?:(?:first|second|third|top) )?(?:pick|choice|recommendation|suggestion)|the one you \w+|the (?:first|second|third|fourth|fifth|other) (?:one|option))\b|^(?:(?:and|but|so|ok|okay)[ ,]+)*(?:(?:tell me|give me|show me|what about|and) )?(?:the )?[\w -]{3,60} (?:of|for|on|in) the (?:first|second|third|fourth|fifth|other) (?:one|option)$"#)

    /// "What about the warranty": no "it", but nothing else can be meant right after a thing was talked about.
    private static let itsPart = Rx(#"^(?:(?:and|but|so|ok|okay)[ ,]+)*(?:(?:what(?:'s| is| are| about)|how about|how(?:'s| is)|tell me(?: about)?) )?(?:the |its )?(?:(?:battery |charging |build |sound |picture |screen |noise |water )?(?:capacity|life|warranty|guarantee|weight|size|dimensions|wattage|power|output|rating|ratings|reviews|material|speed|ports|display|screen|ram|memory|storage|processor|camera|range|mileage|colou?rs?|level|quality|resistance|battery)|drawbacks?|downsides?|problems with it|pros and cons|specs|specifications|features)(?: like)?$"#)
    /// Said of the day, not of a thing.
    private static let ofTheDay = Rx(#"\b(?:rain\w*|snow\w*|weather|what time|today|tonight|tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b"#)
    private static let naming = Rx(#"^(?:(?:and|so|ok|okay)[ ,]+)*(?:what about|how about|tell me(?: more)? about|and) (?:the )?[\w -]{2,60}$"#)
    private static let asking = Rx(#"^(?:(?:and|but|so|ok|okay)[ ,]+)*(?:is|are|does|do|can|will|has|have|how|what|when|where|which|who)\b"#)
    /// "What about the Butterfly", "does the Butterfly have a steel body": the option is meant by its name.
    static func byName(_ raw: String) -> (whole: Bool, asks: Bool) { let s = plain(raw); return ofTheDay.matches(s) ? (false, false) : (naming.matches(s), asking.matches(s)) }

    static func start(_ raw: String) -> String? {
        let s = plain(raw)
        guard !noun.matches(s) else { return nil }
        if let q = verb.groups(s)?[1] {
            let t = q.replacingOccurrences(of: #"[ ,]+(?:for me|please)$"#, with: "", options: [.regularExpression, .caseInsensitive])
            return t.split(separator: " ").contains { $0.count > 2 } && !Rx(#"^(?:it|that|this|them)$"#).matches(t) ? t : nil
        }
        // "What is the best power bank under 2000 on Amazon": something to choose, with a budget or a shop, takes more than one page.
        // The form of the sentence first: this runs for every sentence, and reading the limits costs more.
        guard recommend.matches(s) else { return nil }
        let l = ResearchLimits.read(s)
        guard l.isChoice, l.most != nil || l.site != nil, !Rx(#"\b(?:my|our|i (?:have|had|bought|spent|noted|saved)|last (?:week|month))\b"#).matches(s) else { return nil }
        return s.replacingOccurrences(of: polite, with: "", options: [.regularExpression, .caseInsensitive]).replacingOccurrences(of: #"^(?:(?:find|get|suggest|recommend)(?: me| us)?|what(?:'s| is| are)|which(?: is| are)(?= the))\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
    /// `latest`: research was the last thing that was talked about, so "why" and "tell me more" mean it. `newest`: nothing at all was said since; only then
    /// "which is cheaper" means it and not the trains and flights that were asked about in between.
    static func about(_ raw: String, latest: Bool, newest: Bool = true) -> ResearchAsk? {
        let s = plain(raw)
        if let g = option.groups(s), latest || own.matches(s) {
            let w = (g[1] ?? g[2] ?? g[3] ?? "").lowercased()
            return .about(["other", "else", "next"].contains(w) ? .other : .option(["first": 0, "1st": 0, "third": 2, "3rd": 2, "fourth": 3][w] ?? 1))
        }
        if more.matches(s), latest || Rx(#"\b(?:research|findings)\b"#).matches(s) { return .details }
        guard latest else { return nil }
        if why.matches(s) || justWhy.matches(s) { return .about(.why) }
        if cheapest.matches(s) { return .about(.cheapest) }
        if pick.matches(s) { return .about(.option(0)) }
        if comparing.matches(s) { return .compare }
        if address.matches(s) { return .link }
        if newest, costsLess.matches(s) { return .cheaper }
        return price.matches(s) ? .about(.price) : nil
    }
    /// "Which one is lighter", "compare the first two on battery life", "which has more RAM": something the list does not have, asked of several.
    private static let weighing = Rx(#"^(?:(?:and|but|so|ok|okay)[ ,]+)*(?:which (?:one|of (?:them|these|those|the two)) (?:is|has|have|uses?|needs?|lasts?|comes?|gives?|charges?|weighs?|supports?|gets?|takes?)|which (?:is|has|uses|lasts|weighs) (?:the )?(?:better|best|more|most|less|least|longer|longest|bigger|biggest|lighter|lightest|heavier|smaller|faster|fastest|\w+er)\b).*$"#)
    private static let several = Rx(#"\b(?:first|top|best|other) (?:two|three|2|3)\b|\b(?:them|their|these|those|both|the two)\b|\b(?:first|second|third) (?:one |option )?(?:and|with|to|against) (?:the )?(?:first|second|third|fourth)\b"#)
    static func isWeighing(_ raw: String) -> Bool { let s = plain(raw); return !ofTheDay.matches(s) && (weighing.matches(s) || comparing.matches(s) && several.matches(s)) }
    static func isAboutIt(_ raw: String) -> Bool { let s = plain(raw); return (aboutIt.matches(s) || itsPart.matches(s)) && !ofTheDay.matches(s) }
    private static func plain(_ raw: String) -> String { raw.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,\n")) }
}

/// Which turn the research was last talked about in. Follow-ups without a name ("why that one") count only right after it.
final class ResearchTalk: @unchecked Sendable {
    private let lock = NSLock(); private var turn: Int?, at = Date.distantPast, runs = false, focus: (finding: Date, option: Int, group: [Int])?
    func note(turn t: Int) { lock.withLock { turn = t; at = Date() } }
    /// Started now: until it has ended, "why that one" is about something that is not there yet, and never about an older finding.
    func began(turn t: Int) { lock.withLock { turn = t; at = Date(); runs = true; focus = nil } }
    func ended(turn t: Int) { lock.withLock { turn = t; at = Date(); runs = false; focus = nil } }
    var last: Int { lock.withLock { turn ?? -1 } }
    var isUnderWay: Bool { lock.withLock { runs } }
    /// The option "it" means: the one last talked about, and the pick of a finding that is new.
    func option(of f: WebFinding) -> Int { lock.withLock { focus.flatMap { $0.finding == f.finishedAt ? $0.option : nil } ?? 0 } }
    /// The options that were talked about together last: the one before and the one now, or those that were compared.
    func group(of f: WebFinding) -> [Int] { lock.withLock { focus.flatMap { $0.finding == f.finishedAt ? $0.group : nil } ?? [] } }
    func look(at i: Int, of f: WebFinding) {
        let was = option(of: f), had = group(of: f)
        lock.withLock { focus = (f.finishedAt, i, had.contains(i) ? had : was == i ? [] : [was, i].sorted()) }
    }
    func compared(_ items: [Int], of f: WebFinding) { let was = option(of: f); lock.withLock { focus = (f.finishedAt, items.contains(was) ? was : items.first ?? 0, items) } }
    /// Nothing was talked about since.
    func isNewest(turn t: Int) -> Bool { lock.withLock { turn.map { t - $0 <= 1 } == true } }
    /// One other turn may lie between ("thanks").
    func isLatest(turn t: Int) -> Bool { lock.withLock { turn.map { t - $0 <= 2 } == true && Date().timeIntervalSince(at) < 900 } }
}

extension BrainRouter {
    /// "Research ...", and questions about what it found. nil: something else.
    func research(_ raw: String, asked: Bool) async -> RoutedReply? {
        guard let web else { return nil }
        let latest = !asked && talkOfResearch.isLatest(turn: runtime.turns), newest = talkOfResearch.isNewest(turn: runtime.turns)
        if talkOfResearch.isUnderWay, await web.isResearching() {
            guard let ask = ResearchAsk.about(raw, latest: latest, newest: newest), !Self.isElsewhere(ask, raw, about: await web.underWay().first ?? "") else { return nil }
            talkOfResearch.note(turn: runtime.turns)
            return RoutedReply(lines: [await Self.stillAt(web)])
        }
        var what = ResearchAsk.about(raw, latest: latest, newest: newest)
        if let ask = what, let last = await web.latestFinding(), last.notes == nil, Self.isElsewhere(ask, raw, about: last.query) { what = nil }
        // It ended without a result: there is no pick to explain, and "why that one" is no search either.
        if latest, what != nil || ResearchAsk.isAboutIt(raw), what != .details, let last = await web.latestFinding(), !last.succeeded {
            talkOfResearch.note(turn: runtime.turns)
            return RoutedReply(lines: ["That research ended without a result, so I have nothing to compare. Ask me for it again in a few minutes."])
        }
        // What the list cannot answer ("compare their warranty", "the link to the meeting") goes on as any other sentence.
        if [.compare, .cheaper, .link].contains(what), let (finding, notes) = await web.latestNotes() {
            if let r = await fromTheList(what!, raw, finding, notes, web) { return r }
            what = nil
        }
        if what == nil {
            guard latest, let (finding, notes) = await web.latestNotes() else { return nil }
            if newest, ResearchAsk.isWeighing(raw), notes.options.count > 1 { return await weighed(raw, finding, notes) }
            let named = ResearchAsk.byName(raw), i = named.whole || named.asks ? notes.option(meant: raw, focus: talkOfResearch.option(of: finding), asked: finding.query) : nil
            if named.whole, let i, notes.options.indices.contains(i), !ResearchAsk.isAboutIt(raw) { what = .about(.option(i)) } else {
                if ResearchAsk.isAboutIt(raw) || (named.asks && i != nil) { return await readAgain(raw, finding, notes, web) }
                // "What about under 1000 rupees": the same thing once more, within the new limit.
                if let q = finding.thread?.request(with: raw) { return await searchAgain(raw, q, web) }
                return nil
            }
        }
        guard let what else { return nil }
        guard let (finding, notes) = await web.latestNotes() else { return await web.isResearching() ? RoutedReply(lines: [await Self.stillAt(web)]) : nil }
        talkOfResearch.note(turn: runtime.turns)
        switch what {
        case .details:
            let whole = await Self.screen(told(finding))
            TurnReport.current?.whole = whole; keep(whole: whole)
            return RoutedReply(lines: [AdviceTurn.current == nil ? whole : "All of it is on your screen, with the links."], modelWritten: AdviceTurn.current == nil)
        case .compare, .cheaper, .link: return nil
        case .about(let q):
            let focus = talkOfResearch.option(of: finding), raw = notes.answer(q, focus: focus)
            // A reason that reads like health advice is left out whole; what is left stands before the same gate.
            let said = await TurnGate.line(raw) == raw ? raw : notes.withoutReasons.answer(q, focus: focus)
            if let i = notes.turned(by: q, from: focus) { talkOfResearch.look(at: i, of: finding) }
            return RoutedReply(lines: [await named(finding, await TurnGate.line(said) == said ? said : Self.heldBack, web)], modelWritten: true)
        }
    }
    /// "Compare oak and pine furniture", "the link to the meeting": the form of a question about the list, and other things in it. While there is no list.
    private static func isElsewhere(_ ask: ResearchAsk, _ raw: String, about query: String) -> Bool {
        [.compare, .cheaper, .link].contains(ask) && !ResearchNotes.speaksOnlyOfTheList(raw, asked: query)
    }
    static func stillAt(_ web: any WebSearching) async -> String {
        guard let q = await web.underWay().first else { return "I am still researching. I will tell you when I have it." }
        return "I am still looking into: \(q). I will tell you when I have it."
    }
    /// Another research runs already: whose pick this was is said along, so that it is never taken for the other's.
    private func named(_ f: WebFinding, _ line: String, _ web: any WebSearching) async -> String {
        guard await web.isResearching() else { return line }
        return "About \(f.query): \(line) " + (await web.underWay().first.map { "I am still looking into: \($0)." } ?? "The other research is still running.")
    }
    /// A comparison, or an address, out of the list that is on the screen. No model. nil: it is about more than the list has.
    private func fromTheList(_ what: ResearchAsk, _ raw: String, _ finding: WebFinding, _ notes: ResearchNotes, _ web: any WebSearching) async -> RoutedReply? {
        let focus = talkOfResearch.option(of: finding), group = talkOfResearch.group(of: finding)
        guard var items = notes.items(in: raw, focus: focus, group: group, asked: finding.query), what == .link || !notes.options.isEmpty else { return nil }
        if let i = items.first(where: { !notes.options.indices.contains($0) }), !notes.options.isEmpty { talkOfResearch.note(turn: runtime.turns); return RoutedReply(lines: [notes.answer(.option(i))], modelWritten: true) }
        if what == .link {
            if items.isEmpty { items = [focus] }
            talkOfResearch.note(turn: runtime.turns)
            if items.count == 1 { talkOfResearch.look(at: items[0], of: finding) }
            // Read aloud an address says nothing.
            let whole = await Self.allowed(notes.links(of: items, asked: finding.query)) ?? Self.heldBack
            TurnReport.current?.whole = whole; keep(whole: whole)
            let one = items.count == 1 && notes.options.indices.contains(items[0]) ? "The link to the \(ResearchNotes.short(notes.options[items[0]].name)) is on your screen." : "The links are on your screen."
            return RoutedReply(lines: [AdviceTurn.current == nil || !whole.contains("://") ? whole : one], modelWritten: true)
        }
        // One is named: beside the one talked about with it, else beside the pick. None is: those talked about last, else all.
        if items.count == 1 { items = Set(items + (group.first { $0 != items[0] }.map { [$0] } ?? [items[0] == 0 ? 1 : 0])).filter(notes.options.indices.contains).sorted() }
        if items.isEmpty { items = group.count > 1 ? group : Array(notes.options.indices) }
        talkOfResearch.note(turn: runtime.turns)
        guard items.count > 1 else { return RoutedReply(lines: [notes.answer(.option(1))], modelWritten: true) }
        talkOfResearch.compared(items, of: finding)
        let text = what == .cheaper ? notes.cheaper(of: items).text : notes.comparison(of: items)
        let said = await TurnGate.line(text) == text ? text : notes.withoutReasons.comparison(of: items)
        if what == .cheaper, let i = notes.cheaper(of: items).option { talkOfResearch.look(at: i, of: finding) }
        return RoutedReply(lines: [await named(finding, await TurnGate.line(said) == said ? said : Self.heldBack, web)], modelWritten: true)
    }

    /// Research has ended: its line waits to be said, and what follows may be about it.
    public func found(_ finding: WebFinding) async -> String {
        // Stopped for its wording: written once more, for the ear and for the screen each. What is stopped again is held back whole.
        var spoken = finding.spoken, answer = finding.answer
        if finding.succeeded, await Self.allowed(spoken) == nil, let new = await AnswerWording.reworded(spoken, question: finding.query, brain: self) { spoken = new }
        if finding.succeeded, !answer.isEmpty, await Self.allowed(answer) == nil, let new = await AnswerWording.reworded(answer, question: finding.query, brain: self) { answer = new }
        // Still stopped: the list with its prices and links, without the reasons, stands before the same gate.
        if finding.succeeded, let bare = finding.notes?.withoutReasons.report(on: finding.query), await Self.allowed(answer) == nil, await Self.allowed(bare) != nil { answer = bare }
        let f = finding.worded(spoken: spoken, answer: answer), l = await Self.line(of: f)
        inbox.add(f, line: l); talkOfResearch.ended(turn: runtime.turns); return l
    }
    /// The finding as it may be told, when it is the one that was.
    func told(_ f: WebFinding) -> WebFinding { inbox.shown.flatMap { $0.finishedAt == f.finishedAt && $0.query == f.query ? $0 : nil } ?? f }

    /// Everything that was found, for the screen. The same gate as for every text a model had a part in.
    static func screen(_ f: WebFinding) async -> String {
        guard !f.answer.isEmpty else { return await line(of: f) }
        return (await allowed(f.answer) ?? heldBack) + "\n\nSources\n" + f.sources.prefix(10).map(\.url.absoluteString).joined(separator: "\n")
    }

    /// `text`, when the output gate lets all of it through. A stopped text is stopped whole.
    static func allowed(_ text: String) async -> String? { await TurnGate.line(text) == text ? text : nil }

    static let heldBack = "I did the research, but my safety rules hold back what I found, because it reads like health advice with amounts. The pages are linked on your screen."
    /// The line that is said. The gate decides as for every other text; only what is said instead is about research.
    static func line(of f: WebFinding) async -> String { await allowed(f.spoken) ?? heldBack }

    /// "Is it allowed on a flight?": first the pages that were read, then one quick search with the name of the pick.
    private func readAgain(_ raw: String, _ finding: WebFinding, _ notes: ResearchNotes, _ web: any WebSearching) async -> RoutedReply? {
        guard let model, !runtime.modelRests, runtime.mayRead?(raw) ?? false else { return nil }
        // "Is the second one heavy": from now on that one is "it".
        var focus = talkOfResearch.option(of: finding)
        if let i = notes.option(meant: raw, focus: focus, asked: finding.query), notes.options.indices.contains(i) { focus = i; talkOfResearch.look(at: i, of: finding) }
        await web.ownerTurn(true)
        let r = await BrainTurn(self, model, raw, asked: false, plans: nil).aboutResearch(finding, notes, focus: focus)
        await web.ownerTurn(false)
        if r != nil { talkOfResearch.note(turn: runtime.turns) }
        return r
    }
    /// Each of them is looked up on its own in the pages that were read, so nothing said of one is told of the other.
    private func weighed(_ raw: String, _ finding: WebFinding, _ notes: ResearchNotes) async -> RoutedReply? {
        guard let model, let web, !runtime.modelRests, runtime.mayRead?(raw) ?? false else { return nil }
        let group = talkOfResearch.group(of: finding)
        var items = notes.several(in: raw)
        if items.count < 2 { items = group.count > 1 ? group : Array(notes.options.indices) }
        items = Array(items.prefix(3))
        await web.ownerTurn(true)
        let lines = await BrainTurn(self, model, raw, asked: false, plans: nil).beside(items, finding, notes)
        await web.ownerTurn(false)
        talkOfResearch.note(turn: runtime.turns); talkOfResearch.compared(items, of: finding)
        return RoutedReply(lines: [lines], modelWritten: true)
    }
    private func searchAgain(_ raw: String, _ request: String, _ web: any WebSearching) async -> RoutedReply? {
        guard let model, !runtime.modelRests, runtime.mayRead?(raw) ?? false else { return nil }
        await web.ownerTurn(true)
        let r = await BrainTurn(self, model, raw, asked: false, plans: nil).web(.research, request, ownerSaid: request)
        await web.ownerTurn(false)
        return r
    }

    /// The model for the rounds of research: words in, words out, no tools. It is shown the guarded request and web pages, nothing else.
    public static func thinker(_ model: any ToolModel) -> ResearchThinker {
        { messages, tokens, limit in
            var said = ""
            let request = ToolChatRequest(messages: messages.map { m in switch m.role { case .system: return .system(m.text); case .user: return .user(m.text); case .assistant: return .assistant(m.text) } },
                                          maxTokens: tokens, first: limit, whole: limit, tools: false)
            do { for try await d in model.stream(request) { if case .text(let t) = d { said += t } } } catch {
                // Whole lines that came before the time was up still count; the last one may be cut.
                guard !Task.isCancelled, let end = said.lastIndex(of: "\n") else { return nil }
                said = String(said[..<end])
            }
            return Task.isCancelled || said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : said
        }
    }
}

extension TurnWiring {
    /// What to show for lines that are said unasked: research comes with all its findings and links, though only the short answer is said.
    public static func onScreen(_ lines: String, on runtime: Runtime) async -> String {
        guard let f = brain(on: runtime)?.inbox.shown, !f.answer.isEmpty, await lines.contains(BrainRouter.line(of: f)) else { return lines }
        return lines + "\n\n" + (await BrainRouter.screen(f))
    }
    /// Lines that come unasked: what is said of them, and what the screen gets.
    public static func unasked(_ lines: [String], on runtime: Runtime) async -> (aloud: [String], whole: String) {
        (SpokenForm.unasked(lines), await onScreen(lines.joined(separator: "\n"), on: runtime))
    }
}
