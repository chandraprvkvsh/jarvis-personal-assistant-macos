import Foundation

/// What Momentum keeps besides today's tasks (`GET /jarvis/v1/records`). All of it the user's text or counted by Momentum's code.
public struct MomentumRecords: Codable, Equatable, Sendable {
    public struct Goal: Codable, Equatable, Sendable { public var title: String, why: String, target: String, done: Int, open: Int, idle_days: Int?, next: String }
    public struct Project: Codable, Equatable, Sendable { public var title: String, goal: String, outcome: String, done: Int, open: Int }
    public struct Habit: Codable, Equatable, Sendable { public var title: String, cadence: String, done: Int, planned: Int, last_done: Int, last_planned: Int }
    public struct Block: Codable, Equatable, Sendable { public var title: String, start: String, end: String }
    public struct Day: Codable, Equatable, Sendable { public var date: String, planned_min: Int, blocks: [Block] }
    public var goals: [Goal], projects: [Project], habits: [Habit], days: [Day], someday: [String], slipped: [String], slipped_last: [String], about: [String: String], waiting: Int
}

/// What Project Wellbeing knows about the user: single things they told it, and their own pages about parts of their life.
public struct WellbeingRecords: Equatable, Sendable {
    public struct Memory: Equatable, Sendable { public let text: String, domain: String; public init(_ text: String, domain: String = "") { self.text = text; self.domain = domain } }
    public struct Page: Equatable, Sendable { public let slug: String, title: String, text: String; public init(slug: String, title: String, text: String) { self.slug = slug; self.title = title; self.text = text } }
    public let memories: [Memory], pages: [Page], talks: [String]
    public init(memories: [Memory] = [], pages: [Page] = [], talks: [String] = []) { self.memories = memories; self.pages = pages; self.talks = talks }
    /// Without headings, comments and list marks. Empty for a page nobody has written on.
    static func plain(_ md: String) -> String {
        md.replacingOccurrences(of: #"(?s)<!--.*?-->"#, with: "", options: .regularExpression).components(separatedBy: "\n")
            .filter { !$0.hasPrefix("#") }.map { $0.replacingOccurrences(of: #"^\s*(?:[-*+]|\d+\.)\s+|\*\*"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// A question about what one of the two services has stored. Whole sentences only; everything else goes on as before.
public enum RecordAsk: Equatable, Sendable {
    public enum Day: Equatable, Sendable { case offset(Int), weekday(Int), week, now }
    case goals, projects, habits, slipped(last: Bool), someday, about(String), planned(Day), waiting
    /// "How is the field guide going": only when Momentum has something by that name.
    case thing(String)
    case life([String], String), talks

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).map { m in (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" } }
    }
    private static let lead = rx(#"^(?:(?:hey|ok|okay|so|and|jarvis|please|(?:can|could) you|tell me|remind me|do you know|(?:ask|check|look in) (?:my |the )?(?:project )?(?:momentum|well-?being)(?: for| about)?)[, ]+)+"#), place = rx(#",? (?:in|from|on|with|according to) (?:my |the )?(?:project )?(?:momentum|well-?being)$"#)
    private static let goalsRx = rx(#"^(?:how far (?:am i|along am i) (?:with|on|from) my goals?|(?:when are|what are) my goals? due|(?:what|which) (?:goals|targets) (?:do i have|have i set|am i working (?:on|towards?))|(?:which|what) goals? (?:have i|am i|did i) (?:been )?(?:neglect\w*|ignor\w*|not touch\w*|forget\w*|forgot\w*|falling behind on))$"#)
    private static let projectsRx = rx(#"^(?:(?:what|which) projects (?:am i working on|do i have|are (?:active|open|running|going on))|(?:how are|what are|show(?: me)?|list) my projects(?: going| doing| coming along)?)(?: right now| now| at the moment)?$"#)
    private static let habitsRx = rx(#"^(?:how are my habits(?: going| doing| coming along| looking)?|what (?:are my habits|habits (?:do i have|am i (?:tracking|building|working on)))|(?:am i|have i been) keeping up (?:with )?my (?:habits?|routines?)|(?:show(?: me)?|list) my habits|did i (?:keep|stick to|do) my habits)(?: (?:today|this week|lately|so far))*$"#)
    private static let slippedRx = rx(#"^what (?:slipped|(?:did|have) i (?:put off|postponed?|miss(?:ed)?|not (?:get to|finish(?:ed)?|done)|fail(?:ed)? to (?:do|finish)|push(?:ed)? back)|(?:didn't|did not) i (?:finish|get to|get done|do))(?: (?:this|(last)) week)$"#)
    private static let somedayRx = rx(#"^what(?:'s| is| do i have| have i(?: put)?) on my some ?day list$|^what (?:did|have) i set aside for (?:some ?day|later)$"#)
    private static let waitingRx = rx(#"^(?:what(?:'s| is) waiting(?: for (?:me|my ok))?|does momentum need anything(?: from me)?|(?:any|what) (?:suggestions|proposals)(?: are there)?)$"#)
    private static let plannedRx = rx(#"^(?:what(?:'s| is| does) (?:on )?my (?:schedule|agenda|calendar|plan)(?: look(?:ing|s)? like| for| on)?|what(?:'s| is| have i| do i have)(?: got)? (?:planned|scheduled|blocked out)(?: for| on)?|what time blocks do i have(?: for| on)?|what am i (?:supposed|meant|scheduled) to (?:be doing|do|be working on|work on)|how (?:full|busy) is my (?:day|schedule|week)|how (?:many hours|much time)(?: do i)? have (?:i )?planned(?: for| on)?)(?: (today|tomorrow|(?:right )?now|this week|my week|(?:on )?(?:next )?(?:mon|tues|wednes|thurs|fri|satur|sun)day))?$"#)
    private static let work = rx(#"^(?:what are my (?:working|work|focus) hours|when (?:do i work best|am i most (?:productive|focused|awake)|is my (?:energy|focus) (?:best|highest)))$"#), aboutRx = rx(#"^what (?:are|is) my (ambitions?|constraints|commitments|(?:usual |daily )?routines?)$"#)
    private static let thingRx = rx(#"^(?:how(?:'s| is| are) (?:my |the )?(.+?) (?:going|coming along|progressing|coming on|moving along)|how far (?:am i|along am i) (?:with|on) (?:my |the )?(.+)|(?:what(?:'s| is) the |when is the )(?:deadline|target date|due date|next step|status) (?:for|of|on) (?:my |the )?(.+)|why did i (?:set|choose|pick) (?:my |the )?goal (?:of |to |about )?(.+))$"#)
    private static let knows = rx(#"^what (?:does (?:project )?well-?being (?:know|remember|have)|(?:did|have) i (?:tell|told|say to|said to|shared? with) (?:project )?well-?being)(?: (?:about|on) (.+))?$"#), youKnow = rx(#"^what (?:do you|does jarvis) (?:know|remember) about (me|my .+)$"#), tellAbout = rx(#"^(?:tell me )?about my (relationships?|family|career|finances|habits|values|personality|goals in life|life goals|aspirations|challenges)$"#)
    private static let talksRx = rx(#"^what (?:did|have) (?:i|we) (?:last )?(?:talk(?:ed)?|been talking|discuss(?:ed)?|ask(?:ed)?)(?: to| with| about)* (?:project )?well-?being(?: about)?(?: (?:last time|lately|recently|this week))?$"#)
    private static let parts: [(NSRegularExpression, [String], String)] = [
        (rx(#"^what are my (?:life goals|goals in life|dreams|aspirations)$|^what do i want (?:in|from|out of) (?:my )?life$|^where do i want to be in (?:\w+ )years$"#), ["goals", "aspirations"], "what you want in life"),
        (rx(#"^what (?:are my (?:core )?values|is (?:most )?important to me|matters(?: most)? to me|do i (?:value|care about)(?: most)?)$"#), ["values", "philosophy"], "what matters to you"),
        (rx(#"^what (?:am i struggling with|are my (?:current |biggest |main )?(?:challenges|struggles|worries|problems)|is (?:hard|difficult) for me)(?: right now| at the moment| these days)?$"#), ["current-challenges"], "what is hard for you now"),
        (rx(#"^what are my career (?:goals|plans|ambitions)$|^where do i want my career to go$|^what do i want (?:from|in|out of) my career$"#), ["career"], "your career"),
        (rx(#"^what are my (?:money|financial) (?:goals|plans|worries|commitments)$|^how are my finances$"#), ["finances"], "your money"),
        (rx(#"^how (?:are|is) my (?:relationships?|marriage|love life)$|^who (?:is|are) (?:most )?important (?:to me|in my life)$|^who matters(?: most)? to me$"#), ["relationships", "family"], "your relationships"),
        (rx(#"^(?:what am i like|what kind of person am i|what are my strengths(?: and weaknesses)?|describe me)$"#), ["about-me", "personality"], "you"),
        (rx(#"^how do i (?:like to )?(?:usually )?(?:make|take) decisions$|^what are my decision (?:rules|principles)$"#), ["decision-principles"], "how you decide"),
        (rx(#"^what am i (?:learning|trying to learn|studying)$"#), ["learning"], "what you are learning"),
    ]
    private static let slugs = ["relationship": ["relationships"], "family": ["family"], "career": ["career"], "finance": ["finances"], "habit": ["habits"], "value": ["values"], "personality": ["personality"], "goal": ["goals"], "life": ["goals", "aspirations"], "aspiration": ["aspirations"], "challenge": ["current-challenges"]]
    private static let fact = rx(#"^(?:where|what|when|who|which \w+|how old)(?:'s| is| are| was| does| do| did)? (?:the name of )?my (?:\w+ )?(?:partner|spouse|wife|husband|girlfriend|boyfriend|parents?|mother|father|mom|mum|dad|brothers?|sisters?|sons?|daughters?|kids?|children|cousins?|uncle|aunt|grand\w+|best friend|friends?|mentor|therapist|boss|manager|co-?founder)(?:'s)?\b(?!.*\b(?:should|say|tell|today|tomorrow|tonight|buy|get|meeting|appointment|flight|birthday)\b).*$"#)

    public static func parse(_ raw: String) -> RecordAsk? {
        guard raw.count <= 200 else { return nil }
        let t = raw.replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        let named = t.range(of: #"\bmomentum\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        if groups(talksRx, t) != nil { return .talks }
        if let g = groups(knows, t) { return life(g[1]) }
        var s = lead.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        s = place.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "").lowercased()
        if groups(goalsRx, s) != nil { return .goals }
        if groups(projectsRx, s) != nil { return .projects }
        if groups(habitsRx, s) != nil { return .habits }
        if let g = groups(slippedRx, s) { return .slipped(last: !g[1].isEmpty) }
        if groups(somedayRx, s) != nil { return .someday }
        if named, groups(waitingRx, s) != nil { return .waiting }
        if groups(work, s) != nil { return .about("energy") }
        if let g = groups(aboutRx, s) { return .about(g[1].hasPrefix("ambition") ? "ambitions" : g[1].hasSuffix("s") && !g[1].contains("routine") ? g[1] : "routines") }
        if let g = groups(plannedRx, s) { return .planned(day(g[1])) }
        for (r, slugs, words) in parts where groups(r, s) != nil { return .life(slugs, words) }
        if let g = groups(youKnow, s) { return life(g[1]) }
        if let g = groups(tellAbout, t.lowercased()) { return life("my " + g[1]) }
        if groups(fact, s) != nil { return .life([], s) }
        if let g = groups(thingRx, s), let x = g.dropFirst().first(where: { !$0.isEmpty }) { return .thing(x) }
        return nil
    }
    private static func life(_ about: String) -> RecordAsk {
        let a = about.lowercased()
        if a.isEmpty || a == "me" || a == "myself" { return .life([], "") }
        let one = a.replacingOccurrences(of: #"^my |s$| goals$"#, with: "", options: .regularExpression)
        return slugs[one].map { .life($0, "your " + a.replacingOccurrences(of: "my ", with: "")) } ?? .life([], a)
    }
    private static func day(_ w: String) -> Day {
        if w.hasSuffix("now") { return .now }; if w == "tomorrow" { return .offset(1) }; if w.hasSuffix("week") { return .week }
        let names = ["sun", "mon", "tues", "wednes", "thurs", "fri", "satur"]
        return names.firstIndex { w.contains($0 + "day") }.map { .weekday($0 + 1) } ?? .offset(0)
    }
}

extension LocalServices {
    public func recordsMomentum() async throws -> MomentumRecords {
        _ = try await health(.momentum)
        let o = try await door.json(.momentum, "GET", "/jarvis/v1/records", limit: 10)
        guard let r = try? JSONDecoder().decode(MomentumRecords.self, from: JSONSerialization.data(withJSONObject: o)) else { throw ServiceFailure.noAnswer }
        return r
    }
    public func recordsWellbeing() async throws -> WellbeingRecords {
        _ = try await health(.wellbeing)
        async let kept = door.json(.wellbeing, "GET", "/api/memories?status=active&limit=1000", limit: 10, most: LocalDoor.maxBytes * 8)
        async let written = door.json(.wellbeing, "GET", "/api/context", limit: 10, most: LocalDoor.maxBytes * 8)
        async let talked = door.json(.wellbeing, "GET", "/api/conversations?limit=10", limit: 10)
        func list(_ o: [String: Any], _ key: String) throws -> [[String: Any]] { guard let l = o[key] as? [[String: Any]] else { throw ServiceFailure.noAnswer }; return l }
        return try await WellbeingRecords(
            memories: list(kept, "memories").compactMap { m in (m["content"] as? String).map { .init($0, domain: m["domain"] as? String ?? "") } },
            pages: list(written, "docs").compactMap { d in
                guard let s = d["slug"] as? String, let t = (d["content"] as? String).map(WellbeingRecords.plain), !t.isEmpty else { return nil }
                return .init(slug: s, title: d["title"] as? String ?? s, text: t)
            },
            talks: list(talked, "conversations").compactMap { $0["title"] as? String })
    }
}
