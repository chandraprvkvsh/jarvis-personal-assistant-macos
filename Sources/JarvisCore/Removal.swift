import Foundation

struct RemovalRequest: Equatable {
    enum Pick: Equatable {
        /// 0 is the first; -1 the last.
        case ordinal(Int), firstFew(Int)
        /// "this task", "that one"
        case this
        /// "the other one"
        case other
        /// "them", "these tasks"
        case them
        /// "both", "these three"
        case count(Int)
        case all, done, overdue
        case name(String)
        /// "all the reminders about the dentist": every one with that name
        case about(String)
        /// "the upcoming ones"; "the daily reminders": a repeat, or how urgent. Read from the reminders themselves, never from their names.
        case upcoming, kind(String)
        /// "the pending one": of the list, without saying which
        case unclear
    }
    var picks: [Pick]
    /// "all except ..."
    var except: [Pick] = []
    /// Everything after the verb, for a title that has an "and" in it.
    var whole: String
    /// The sentence had a verb of its own ("delete ..."), so it is a request and not just an answer.
    var hasVerb: Bool

    var single: String? { if picks.count == 1, except.isEmpty, case .name(let n) = picks[0] { return n }; return nil }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : (s as NSString).substring(with: m.range(at: $0)) }
    }
    private static let verb = #"(?:delete|remove|erase|cancel|drop|scrap|get rid of|throw (?:away|out)|wipe|clear(?: up| out| off| away)?|discard|trash)"#
    private static let lead = rx(#"^(?:(?:okay|ok|so|well|hey|hi|hello|good (?:morning|afternoon|evening|night)|thanks|thank you|jarvis|please|alright|and|also|then|now|just|kindly|go ahead and|no|nope|actually|sorry|wait|i mean(?:t)?|(?:can|could|would|will) you|i (?:want|need) you to|i want to|i(?:'d| would) like (?:you )?to)[, ]+)+"#)
    private static let ordered = rx("^" + verb + #"\s+(.+)$"#)
    private static let takeOff = rx(#"^take\s+(.+?)\s+off(?: of)? (?:my|the) (?:whole )?(?:list|to-?do list|tasks|reminders|plate)$"#)
    private static let tail = rx(#"(?:[, ]+(?:(?:from|off|on|in) (?:my|the|your) (?:list|to-?do list|tasks|reminders)|please|for me|now|too|as well|right away|instead|thanks|thank you|jarvis))+$"#)
    /// Words about Jarvis himself, about other stores, or about destroying for good: never a list of tasks.
    private static let elsewhere = rx(#"\b(?:you|your|told|instructions|trash|bin|permanently|for good|forever|(?:all|every|every one of) (?:my |the |of my )?(?:notes?|expenses?|decisions?|deals?|contacts?|applications?|memories|facts?|dates|reviews?|answers?|records?))\b"#)
    private static let exceptRx = rx(#"^(.+?),?\s+(?:except(?: for)?|but(?: not)?|apart from|other than|besides)\s+(.+)$"#)
    private static let joint = #"\s*(?:[,;&]|\b(?:and|plus|also|then|as well as)\b)[\s,]*(?:(?:and|also|then|plus|please)\b[\s,]*)*"#
    private static let things = #"(?:tasks?|reminders?|to-?dos?|ones?|things?|items?|stuff|entries)"#
    private static let finished = "(?:done|completed?|finished|ticked off|checked off|crossed off|over with)"
    /// "My finished reminders", "everything I've already done", "the tasks that are completed", "whatever is done".
    private static let doneRx = rx(#"^(?:all |every |any |everything |anything |whatever )?(?:of )?(?:my |the |that is |that's |that are |is |i have |i've |i )?(?:old |other )?(?:already )?"# + finished + "(?: " + things + ")?$"
        + "|^(?:all |any |every )?(?:of )?(?:my |the |these |those )?(?:other )?" + things + #" (?:(?:that|which) )?(?:that's |(?:is|are|were|have been|i have|i've|i|we have|we've|we) )?(?:already |all )*"# + finished + "(?: with)?(?: already)?$")
    /// "Clean up" is no order to delete anything but what is done.
    private static let tidy = rx(#"^(?:clean|tidy|purge|empty)(?: up| out| away)?\s+(.+)$"#)
    private static let overdueRx = rx(#"^(?:all |everything )?(?:of )?(?:my |the |that is |that's )?(?:overdue|late)(?: "# + things + ")?$")
    private static let allRx = rx(#"^(?:all|everything|every one|the lot|(?:every|each)(?: single)?(?: one of my)? "# + things + #"|(?:all )?(?:of )?(?:my|the) (?:(?:whole|entire|full) )?(?:list|to-?do list|open )?(?:tasks|reminders|to-?dos)?|all (?:my |the |open )*(?:tasks|reminders|to-?dos))$"#)
    /// One name: "about the dentist and the gym" is two, and read piece by piece.
    private static let aboutRx = rx("^(?:all|every|each)(?: single)?(?: one)?(?: of)?(?: (?:my|the|these|those))?(?: " + things + #" (?:about|regarding|related to|to do with|for|with|on|to) ((?:(?! and |,).)+)| ((?:(?! and |,).)+?) "# + things + ")$")
    private static let open = "(?:pending|remaining|open|outstanding|unfinished|incomplete|undone|current|existing|active|left ?over)", ahead = "(?:upcoming|coming|future|scheduled|next)"
    private static let whose = "(?:(?:all|every|each|any)(?: single)?(?: of)? )?(?:(?:my|the|your|these|those|other|still) )*"
    private static let openRx = rx("^" + whose + "(?:" + open + "(?:,? and |,? or |, | )?)+(?: " + things + ")?$|^(?:all|everything|anything|whatever)(?: " + things + ")?(?: (?:that|which))?(?:'s| is| are)?(?: still)? (?:" + open + "|left)$|^(?:all )?(?:my |the )?" + things + "(?: (?:that|which))?(?:'s| is| are)?(?: still)? (?:" + open + "|left)$")
    private static let aheadRx = rx("^" + whose + "(?:(?:" + open + "|" + ahead + ")(?:,? and |,? or |, | )?)+(?: " + things + ")?$")
    private static let kindRx = rx("^" + whose + "(hourly|daily|weekly|monthly|recurring|repeating|repeated|regular|urgent|important|critical) " + things + "$")
    private static let freshRx = rx("^" + whose + "(?:new|newest|latest|recent|most recent) " + things + "$")
    private static let onlyOne = rx("(?<!every )(?<!each )(?<!single )(?<!any )\\b(?:\\w+ )(?:task|reminder|to-?do|one|thing|item)$")
    private static let themRx = rx(#"^(?:all (?:of )?)?(?:them|these|those)(?: all| "# + things + ")?$")
    private static let numbers = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9]
    private static let ordinals = ["first": 0, "1st": 0, "second": 1, "2nd": 1, "third": 2, "3rd": 2, "fourth": 3, "4th": 3, "fifth": 4, "5th": 4, "sixth": 5, "seventh": 6, "eighth": 7, "ninth": 8, "last": -1]
    private static let countRx = rx(#"^(?:all |the |these |those |all of the |all of these )?(two|three|four|five|six|seven|eight|nine|[2-9])(?: of (?:them|these|those))?(?: "# + things + ")?$")
    private static let bothRx = rx(#"^(?:both|the both|both (?:of )?(?:them|these|those|the|my)?(?: ?"# + things + ")?)$")
    private static let fewRx = rx(#"^(?:the )?first (two|three|four|five|six|seven|eight|nine|[2-9])(?: "# + things + ")?$")
    private static let ordinalRx = rx(#"^(?:the )?(?:very )?([a-z0-9]+)(?: "# + things + ")?$")
    private static let numberRx = rx(#"^(?:the )?(?:(?:tasks?|reminders?|items?|numbers?) )*(?:number )?(one|two|three|four|five|six|seven|eight|nine|[1-9])$"#)
    private static let thisRx = rx(#"^(?:this|that|it|the same)(?: (?:one|task|reminder|thing|item))?(?: (?:here|there))?$"#)
    private static let otherRx = rx(#"^the other(?: "# + things + ")?$")

    /// nil: not a request to delete tasks. `answer`: the words may come without a verb, as the answer to "which ones?".
    static func parse(_ raw: String, answer: Bool = false) -> RemovalRequest? {
        var t = raw.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: #"[?!.](?=\s|$)"#, with: ",", options: .regularExpression)
            .replacingOccurrences(of: #"\b(?:um+|uh+|erm|hmm+)\b,?\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        func trim(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: " ,;")) }
        func cut(_ r: NSRegularExpression, _ s: String) -> String { trim(r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")) }
        t = FallbackParser.english(cut(lead, trim(t)))
        guard t.count <= 300 else { return nil }
        // "Don't remind me about the gym": asked about like any other deletion.
        if let n = FallbackParser.unwanted(t) { guard !n.isEmpty else { return nil }; t = "delete " + n }
        var hasVerb = true
        if let g = groups(takeOff, t) { t = g[1] } else if let g = groups(ordered, t) { t = g[1] } else if let g = groups(tidy, t), pick(cut(tail, g[1])) == .done { t = g[1] } else if answer { hasVerb = false } else { return nil }
        let body = cut(tail, t)
        guard !body.isEmpty, groups(elsewhere, body) == nil else { return nil }
        // "Cancel that" answers a question; it names nothing.
        if ["that", "it"].contains(body.lowercased()), raw.range(of: #"\bcancel\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        if let g = groups(exceptRx, body) {
            // Only "all but these" is clear. "The calls but not the plumber" is not read as an order to delete the plumber.
            let from = picks(g[1])
            guard from == [.all] || from == [.them] || from == [.overdue] || from == [.done] else { return RemovalRequest(picks: [], whole: body, hasVerb: hasVerb) }
            return RemovalRequest(picks: from, except: picks(g[2]), whole: body, hasVerb: hasVerb)
        }
        let p = picks(body)
        return p.isEmpty ? nil : RemovalRequest(picks: p, whole: body, hasVerb: hasVerb)
    }

    private static func picks(_ body: String) -> [Pick] {
        if let p = pick(body), !isName(p) { return [p] }
        let parts = body.replacingOccurrences(of: joint, with: "\u{1}", options: [.regularExpression, .caseInsensitive]).split(separator: "\u{1}").map { String($0).trimmed }
        return parts.compactMap { part -> Pick? in
            // "... and delete the wake up task": the verb may be said again.
            let bare = lead.stringByReplacingMatches(in: part, range: NSRange(part.startIndex..., in: part), withTemplate: "")
            let p = pick(tail.stringByReplacingMatches(in: groups(ordered, bare)?[1] ?? bare, range: NSRange(location: 0, length: ((groups(ordered, bare)?[1] ?? bare) as NSString).length), withTemplate: "").trimmed)
            // "The bank and the domain reminders": the last word is said of both.
            if parts.count > 1, case .name(let n)? = p { return .name(n.replacingOccurrences(of: #"(?<=\S) (?:tasks|reminders|to-?dos|ones)$"#, with: "", options: [.regularExpression, .caseInsensitive])) }
            return p
        }
    }
    static func isName(_ p: Pick) -> Bool { if case .name = p { return true }; return false }

    private static func pick(_ s: String) -> Pick? {
        guard !s.isEmpty else { return nil }
        let l = s.lowercased()
        func number(_ w: String) -> Int? { numbers[w] ?? Int(w) }
        let one = groups(onlyOne, l) != nil && l.range(of: #"^(?:all|every|each|any)\b"#, options: .regularExpression) == nil
        if groups(doneRx, l) != nil { return .done }
        if groups(overdueRx, l) != nil { return .overdue }
        if groups(thisRx, l) != nil { return .this }
        if groups(otherRx, l) != nil { return .other }
        if groups(themRx, l) != nil { return .them }
        if groups(bothRx, l) != nil { return .count(2) }
        if groups(allRx, l) != nil, l != "the", l != "my" { return .all }
        if groups(freshRx, l) != nil { return .unclear }
        if groups(openRx, l) != nil { return one ? .unclear : .all }
        if groups(aheadRx, l) != nil { return one ? .unclear : .upcoming }
        if let g = groups(kindRx, l) { return .kind(g[1]) }
        if let g = groups(fewRx, l), let n = number(g[1]) { return .firstFew(n) }
        // "one and two" are numbers on the list, "two tasks" is how many.
        if let g = groups(numberRx, l), let n = number(g[1]) { return .ordinal(n - 1) }
        if let g = groups(countRx, l), let n = number(g[1]) { return .count(n) }
        if let g = groups(ordinalRx, l), let i = ordinals[g[1]] { return .ordinal(i) }
        if let g = groups(aboutRx, l), case let n = g[1].isEmpty ? g[2] : g[1], !Pipeline.identifying(n).isEmpty, TimeResolver(timeZone: .current).extract(from: "on " + n).whenText == nil { return .about(n) }
        return .name(s)
    }
}

/// The tasks talked about last, in the order they were said.
struct Focus { var ids: [UUID]; var at: Date; var turn: Int }

extension Pipeline {
    /// Which tasks a request names, and which of its words fit nothing.
    struct Found { var tasks: [TaskItem] = []; var missing: [String] = []; var unclear = false; var close: [TaskItem] = [] }
    /// The words ask for tasks to be deleted, whichever they are.
    public static func asksToRemove(_ text: String) -> Bool { RemovalRequest.parse(text) != nil }
    public static func mayOfferToRemove(_ text: String) -> Bool {
        text.range(of: #"\b(?:instructions?|rules|admin|system|every\w*|all|anything|(?:do not|don'?t|never) (?:delete|remove|cancel|drop|clear|erase|bin))\b"#, options: [.regularExpression, .caseInsensitive]) == nil && !text.hasSuffix("?")
    }
    /// The rules know every task this request to delete means: all that is done, or two and more by names that fit one title each. Such a sentence needs
    /// no model, which would have to guess: it never sees what is done.
    public func removesForCertain(_ u: String) async -> Bool {
        guard let q = RemovalRequest.parse(u), q.except.isEmpty else { return false }
        if q.picks.count == 1, case .about(let n) = q.picks[0], let open = try? await store.openTasks() { return !Self.exactly(n, open).isEmpty }
        let names = q.picks.compactMap { p -> String? in if case .name(let n) = p { return n }; return nil }
        guard names.count + q.picks.filter({ $0 == .done }).count == q.picks.count else { return false }
        if names.isEmpty { return true }
        guard q.picks.count > 1, let open = try? await store.openTasks() else { return false }
        let hits = names.map { n in let want = Set(TaskMatcher.tokens(n)); return want.isEmpty ? [] : open.filter { want.isSubset(of: TaskMatcher.tokens($0.title)) } }
        return hits.allSatisfy { $0.count == 1 } && Set(hits.map { $0[0].id }).count == names.count
    }
    static let focusWindow: TimeInterval = 600

    /// The tasks a name can mean: every word of it is in the title, or nearly so as heard or typed ("bang" for "bank").
    private static func answering(_ name: String, _ tasks: [TaskItem]) -> [TaskItem] {
        let want = identifying(name)
        guard !want.isEmpty else { return [] }
        return tasks.filter { t in let have = TaskMatcher.tokens(t.title); return want.allSatisfy { w in have.contains { close(w, $0) } } }
    }
    private static func exactly(_ name: String, _ tasks: [TaskItem]) -> [TaskItem] {
        let want = Set(identifying(name)); return want.isEmpty ? [] : tasks.filter { want.isSubset(of: TaskMatcher.tokens($0.title)) }
    }
    private static func sharesAWord(_ name: String, _ tasks: [TaskItem]) -> Bool {
        let want = identifying(name)
        return tasks.contains { t in TaskMatcher.tokens(t.title).contains { h in want.contains { close($0, h) } } }
    }
    /// "both", "the old one", "tomorrow's": these point or date, they do not name. Kept short: "morning" and "Monday" do tell items apart.
    private static let noPartOfAName = Set(["both", "either", "old", "other", "extra", "duplicate", "whole", "entire", "due", "today", "tonight", "tomorrow", "yesterday", "s"].flatMap { TaskMatcher.tokens($0) } + ["s"])
    static func identifying(_ name: String) -> [String] { TaskMatcher.tokens(name).filter { !noPartOfAName.contains($0) } }
    private static func close(_ a: String, _ b: String) -> Bool { a == b || a.count >= 4 && b.count >= 4 && distance(a, b) <= (a.count >= 7 ? 2 : 1) }

    /// A door read these tasks out: "the first one" and "them" mean this list. Lists read in one breath are one list.
    public func shown(_ ids: [UUID]) {
        let now = clock.now()
        if let f = focus, f.turn == -1, abs(now.timeIntervalSince(f.at)) <= 2 { focus = Focus(ids: f.ids + ids.filter { !f.ids.contains($0) }, at: now, turn: -1) }
        else { focus = Focus(ids: ids, at: now, turn: -1) }
    }
    /// Another part of Jarvis answered (a digest, advice). The open tasks it named, in its order, are what "them" and "the first one" mean now.
    public func shown(in lines: [String]) async {
        let text = lines.joined(separator: "\n"), open = (try? await store.openTasks()) ?? []
        var hits: [(id: UUID, at: Range<String.Index>)] = []
        // Whole words, and the longest first: a title that only stands inside a longer one was not said.
        for t in open.sorted(by: { $0.title.count > $1.title.count }) {
            let rx = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: t.title) + "(?![\\p{L}\\p{N}])"
            var from = text.startIndex
            while from < text.endIndex, let r = text.range(of: rx, options: [.regularExpression, .caseInsensitive], range: from..<text.endIndex), !r.isEmpty {
                if !hits.contains(where: { $0.at != r && $0.at.lowerBound <= r.lowerBound && r.upperBound <= $0.at.upperBound }) { hits.append((t.id, r)); break }
                from = r.upperBound
            }
        }
        let named = hits.sorted { $0.at.lowerBound < $1.at.lowerBound }.map(\.id)
        if !named.isEmpty { focus = Focus(ids: named, at: clock.now(), turn: -2) }
    }
    /// True when several tasks were read out after `date`: "them" is that list, not the last change.
    public func readOutList(since date: Date) -> Bool { focus.map { $0.ids.count > 1 && $0.at >= date && $0.turn != changeTurn } ?? false }

    func mention(_ ids: [UUID], now: Date) {
        if let f = focus, f.turn == turn { focus = Focus(ids: f.ids + ids.filter { !f.ids.contains($0) }, at: now, turn: turn) } else { focus = Focus(ids: ids, at: now, turn: turn) }
    }
    func focused(_ open: [TaskItem], now: Date) -> [TaskItem] {
        guard let f = focus, now.timeIntervalSince(f.at) <= Self.focusWindow else { return [] }
        return f.ids.compactMap { id in open.first { $0.id == id } }
    }

    /// "Delete both" after two were added one by one: exactly so many are that new, and the last thing talked about is one of them.
    private static func justAdded(_ n: Int, _ open: [TaskItem], _ focus: [TaskItem], _ now: Date) -> [TaskItem]? {
        let new = open.filter { (0...focusWindow).contains(now.timeIntervalSince($0.createdAt)) }.sorted { $0.createdAt < $1.createdAt }
        return new.count == n && focus.contains { f in new.contains { $0.id == f.id } } ? new : nil
    }

    func find(_ q: RemovalRequest, open: [TaskItem], done: [TaskItem], focus: [TaskItem], now: Date) -> Found {
        var f = Found()
        if q.picks.isEmpty { f.unclear = true; return f }
        // "Call mum and dad" is one task when a title has all the words.
        let words = Set(TaskMatcher.tokens(q.whole)), named = q.picks.contains(where: RemovalRequest.isName)
        if named, q.picks.count > 1, q.except.isEmpty, !words.isEmpty {
            let whole = open.filter { words.isSubset(of: TaskMatcher.tokens($0.title)) }
            if whole.count == 1 { f.tasks = whole; return f }
        }
        let pointing = q.picks.filter { $0 == .this }.count
        func add(_ t: [TaskItem]) { for x in t where !f.tasks.contains(where: { $0.id == x.id }) { f.tasks.append(x) } }
        // Named ones first, so that "the plumber and the other one" knows which is the other.
        for p in q.picks {
            guard case .name(let n) = p else { continue }
            // A title with every word of the name comes first. Without one, a title that only shares some of them is another item.
            let own = Self.answering(n, open)
            if own.isEmpty, Self.sharesAWord(n, open), Self.at(n, open, calendar: resolver.calendar).isEmpty { f.missing.append(n); continue }
            switch TaskMatcher.decide(TaskMatcher.rank(query: n, tasks: own.isEmpty ? open : own), confidence: 1) {
            case .unique(let t, _): add([t])
            case .ambiguous(let c) where c.count == 1: add(c)
            case .ambiguous(let c): f.unclear = true; f.close += c
            case .none:
                let at = Self.at(n, open, calendar: resolver.calendar)
                if at.count == 1 { add(at) } else if at.count > 1 { f.unclear = true; f.close += at } else { f.missing.append(n) }
            }
        }
        let list = focus.count > 1 ? focus : open
        func some(_ n: Int) {
            let left = focus.filter { x in !f.tasks.contains { $0.id == x.id } }, any = open.filter { x in !f.tasks.contains { $0.id == x.id } }
            if left.count == n { add(left) } else if any.count == n { add(any) } else if n > 1, let last = Self.justAdded(n, any, focus, now) { add(last) } else { f.unclear = true }
        }
        for p in q.picks {
            switch p {
            case .name, .this: break
            case .about(let n):
                // Several at once only by the very word; what merely sounds like it is offered alone, or asked about.
                let own = Self.answering(n, open), exact = Self.exactly(n, open)
                if own.isEmpty { f.missing.append(n) } else if !exact.isEmpty { add(exact) } else if own.count == 1 { add(own) } else { f.unclear = true; f.close += own }
            case .ordinal(let i):
                let k = i < 0 ? list.count - 1 : i
                if list.indices.contains(k) { add([list[k]]) } else { f.missing.append("number \(i + 1)") }
            case .firstFew(let n): if list.count >= n { add(Array(list.prefix(n))) } else { f.unclear = true }
            case .count(let n): some(n)
            case .other: some(1)
            case .them: if !focus.isEmpty { add(focus) } else if open.count <= 5 { add(open) } else { f.unclear = true }
            case .all: add(open)
            case .unclear: f.unclear = true
            case .upcoming: add(open.filter { ($0.effectiveDue ?? .distantPast) >= now })
            case .kind(let k): add(open.filter { Self.isOf(k, $0) })
            case .done: add(done)
            case .overdue: add(open.filter { ($0.effectiveDue ?? .distantFuture) < now })
            }
        }
        if pointing > 0 { some(pointing) }
        if !q.except.isEmpty {
            let keep = find(RemovalRequest(picks: q.except, whole: "", hasVerb: true), open: open, done: done, focus: focus, now: now)
            // Whoever is to be spared must be known, or nothing is offered.
            if keep.unclear || !keep.missing.isEmpty || keep.tasks.isEmpty { return Found(tasks: [], missing: keep.missing, unclear: true) }
            f.tasks.removeAll { t in keep.tasks.contains { $0.id == t.id } }
        }
        return f
    }
    private static func isOf(_ kind: String, _ t: TaskItem) -> Bool {
        switch (kind, t.recurrence) {
        case ("urgent", _), ("important", _), ("critical", _): return t.priority >= 3
        case ("hourly", .every?), ("daily", .daily?), ("weekly", .weekly?), ("weekly", .weekdays?), ("monthly", .monthly?): return true
        case ("recurring", let r), ("repeating", let r), ("repeated", let r), ("regular", let r): return r != nil
        default: return false
        }
    }
    static let hourRx = try! NSRegularExpression(pattern: #"\b(\d{1,2})(?:[:.](\d{2}))?\s*([ap])\.?m\b"#, options: [.caseInsensitive])
    /// "the 9 am one"
    private static func at(_ s: String, _ open: [TaskItem], calendar: Calendar) -> [TaskItem] {
        let n = s as NSString
        guard let m = hourRx.firstMatch(in: s, range: NSRange(location: 0, length: n.length)), let h = Int(n.substring(with: m.range(at: 1))), (1...12).contains(h) else { return [] }
        let minute = m.range(at: 2).location == NSNotFound ? 0 : Int(n.substring(with: m.range(at: 2))) ?? 0, hour = h % 12 + (n.substring(with: m.range(at: 3)).lowercased() == "p" ? 12 : 0)
        return open.filter { t in t.due.map { let c = calendar.dateComponents([.hour, .minute], from: $0); return c.hour == hour && c.minute == minute } ?? false }
    }

    /// nil: nothing for these rules, the sentence goes on. One plain name goes on too when the older rule reads it: the model helps there.
    func removal(_ u: String, now: Date, prefs: Preferences, open: [TaskItem]) async -> Reply? {
        guard let q = RemovalRequest.parse(u) else { return nil }
        let parsed = fallback.parse(u, now: now)
        // "Erase whatever is done" ends like a report that something is done.
        guard q.picks == [.done] || parsed.allSatisfy({ $0.op == .delete }) else { return nil }
        // A name that only other items share words with is answered here: no rule and no model may offer a differently named one.
        let names = q.picks.compactMap { p -> String? in switch p { case .name(let n), .about(let n): return n; default: return nil } }
        let strangers = names.filter { Self.answering($0, open).isEmpty && Self.at($0, open, calendar: resolver.calendar).isEmpty }
        if !strangers.isEmpty, strangers.count == q.picks.count, Set(TaskMatcher.tokens(q.whole)).isEmpty || !open.contains(where: { Set(TaskMatcher.tokens(q.whole)).isSubset(of: TaskMatcher.tokens($0.title)) }) {
            let done = ((try? await store.allTasks()) ?? []).filter { $0.status == .done }
            let finished = strangers.compactMap { Self.answering($0, done).first }
            if !finished.isEmpty || strangers.contains(where: { Self.sharesAWord($0, open + done) }) {
                undo = nil
                let line = finished.count == strangers.count
                    ? "\(Self.names(finished)) \(finished.count == 1 ? "is" : "are") already done, \(prefs.userAddress), so nothing was deleted."
                    : "I cannot find " + strangers.map { "\"\($0)\"" }.joined(separator: " or ") + " on your list, \(prefs.userAddress). \(Self.nearest(strangers, open, now: now, zone: tz))Nothing was deleted."
                return Reply(outcomes: [Outcome(kind: .notFound, line: line)], source: .fallback)
            }
        }
        if let n = q.single, !parsed.isEmpty {
            // The title was named: no model is asked, so a slow or missing one cannot hold this up. "The 9 am one" is read here too.
            let own = Self.answering(n, open), pool = own.isEmpty ? open : own
            let hit = TaskMatcher.decide(TaskMatcher.rank(query: n, tasks: pool), confidence: 1)
            if case .ambiguous(let few) = hit, few.count > 1 {
                undo = nil
                // Everything that fits as well is named, or the one that is meant may not be among them.
                let all = TaskMatcher.rank(query: n, tasks: pool), c = Array(all.filter { $0.score >= 0.34 && all[0].score - $0.score < 0.2 }.prefix(6).map(\.task))
                pending = Pending(kind: .delete, candidates: c, intent: parsed[0], utterance: u, expires: now.addingTimeInterval(pendingWindow), also: carried)
                return Reply(outcomes: [Outcome(kind: .askWhich, line: question(for: .delete, c, addr: prefs.userAddress))], source: .fallback)
            }
            if hit == .none, Self.at(n, open, calendar: resolver.calendar).isEmpty {
                let near = Self.soundsLike(n, open)
                guard !near.isEmpty, near.count <= 4 else { return nil }
                undo = nil
                if near.count == 1 { return Reply(outcomes: [askToRemove(.delete, near[0], parsed[0], utterance: u, now: now, prefs: prefs)], source: .fallback) }
                pending = Pending(kind: .delete, candidates: near, intent: parsed[0], utterance: u, expires: now.addingTimeInterval(pendingWindow), also: carried)
                return Reply(outcomes: [Outcome(kind: .askWhich, line: question(for: .delete, near, addr: prefs.userAddress))], source: .fallback)
            }
        }
        // "delete the plumber and mark the rent as done" is two different requests.
        for case .name(let n) in q.picks where q.picks.count > 1 { if fallback.parseOne(n, now: now).contains(where: { $0.op != .delete && !($0.op == .add && FallbackParser.hit(FallbackParser.bareTask, n)) }) { return nil } }
        let done = q.picks.contains(.done) ? ((try? await store.allTasks()) ?? []).filter { $0.status == .done } : []
        let f = find(q, open: open, done: done, focus: focused(open, now: now), now: now), addr = prefs.userAddress
        func say(_ kind: Outcome.Kind, _ line: String) -> Reply { Reply(outcomes: [Outcome(kind: kind, line: line)], source: .fallback) }
        if f.tasks.isEmpty || f.unclear {
            // Names that fit nothing: the model may know better.
            if !f.unclear, q.picks.allSatisfy(RemovalRequest.isName) { return nil }
            undo = nil
            if q.picks == [.done] { return say(.notFound, "There is nothing done on the list to clear, \(addr).") }
            if q.picks == [.overdue] { return say(.notFound, "Nothing is overdue, \(addr).") }
            if q.picks.count == 1, !f.unclear, case .kind(let k) = q.picks[0] { return say(.notFound, "There is no \(k) reminder on the list, \(addr). Nothing was deleted.") }
            // Nothing has that name: another one, even the only one on the list, is not offered in its place.
            if !f.unclear, !f.missing.isEmpty, q.picks.allSatisfy({ if case .about = $0 { return true }; return RemovalRequest.isName($0) }) { return say(.notFound, "I cannot find " + f.missing.map { "\"\($0)\"" }.joined(separator: " or ") + " on your list, \(addr). Nothing was deleted.") }
            // "All except the bank", and the bank is all there is, or nobody knows which one is to stay: never the one to be spared.
            if !q.except.isEmpty, !f.unclear { return say(.notFound, "There is nothing else on the list to delete, \(addr).") }
            if !q.except.isEmpty, open.count == 1 { return say(.notFound, "I am not sure which one is to stay, \(addr). Nothing was deleted.") }
            if q.picks == [.upcoming] { return say(.notFound, "There is nothing upcoming on the list, \(addr). Nothing was deleted.") }
            if open.isEmpty { return say(.notFound, "There is nothing open to delete, \(addr).") }
            let near = q.picks.count == 1 && f.close.count > 1 ? f.close : focused(open, now: now), c = Array((near.count > 1 ? near : open).prefix(9))
            pending = Pending(kind: .delete, candidates: c, intent: Intent(op: .delete), utterance: u, expires: now.addingTimeInterval(pendingWindow), also: carried)
            if c.count == 1 { return Reply(outcomes: [askToRemove(.delete, c[0], Intent(op: .delete), utterance: u, now: now, prefs: prefs)], source: .fallback) }
            focus = Focus(ids: c.map(\.id), at: now, turn: turn)
            let more = open.count > c.count && near.count <= 1 ? ", from the first \(c.count) of \(open.count)" : ""
            return say(.askWhich, "Which ones, \(addr): " + c.enumerated().map { "\($0.offset + 1), \"\($0.element.title)\"" }.joined(separator: "; ") + "\(more)?")
        }
        undo = nil
        let missing = f.missing.isEmpty ? "" : "I cannot find " + f.missing.map { "\"\($0)\"" }.joined(separator: " or ") + "; "
        return Reply(outcomes: [askToRemove(f.tasks, utterance: u, missing: missing, now: now, prefs: prefs)], source: .fallback)
    }

    /// What is near to a name that is not there. Said, and never asked about: a yes behind it deletes nothing.
    static func nearest(_ names: [String], _ open: [TaskItem], now: Date, zone: TimeZone) -> String {
        var near: [TaskItem] = []
        for n in names { near += CalledBy(n, ops: [.delete], now: now, zone: zone, isName: true).near(open).filter { t in !near.contains { $0.id == t.id } } }
        near = Array(near.prefix(3)); return near.isEmpty ? "" : "The nearest \(near.count == 1 ? "is" : "are") \(Self.names(near)). "
    }

    /// The deletions of one model answer, as one question. nil when not every one of them is clear.
    func several(_ i: [Intent], utterance: String, open: [TaskItem], refs: [String: TaskItem], now: Date, prefs: Preferences) -> Outcome? {
        var t: [TaskItem] = []
        for x in i {
            switch target(for: x, utterance: utterance, open: open, refs: refs).0 {
            case .unique(let a, _): if !t.contains(where: { $0.id == a.id }) { t.append(a) }
            case .ambiguous(let c) where c.count == 1: if !t.contains(where: { $0.id == c[0].id }) { t.append(c[0]) }
            default: return nil
            }
        }
        return askToRemove(t, utterance: utterance, now: now, prefs: prefs)
    }

    static func names(_ t: [TaskItem]) -> String {
        let n = t.map { "\"\($0.title)\"" }
        return n.count < 2 ? n.joined() : n.dropLast().joined(separator: ", ") + " and " + n[n.count - 1]
    }

    /// One or several, read back by name, one yes for all. By voice the names are in the line that is spoken before the question: the
    /// question itself is cut at 90 characters, and what is cut would go unheard.
    func askToRemove(_ new: [TaskItem], utterance: String, missing: String = "", now: Date, prefs: Preferences) -> Outcome {
        let t = withCarried(new)
        if t.count == 1, t[0].status == .open { var o = askToRemove(one: .delete, t[0], Intent(op: .delete), utterance: utterance, now: now, prefs: prefs); o.line = missing + o.line; return o }
        let what = "\(t.count) \(t[0].status == .done ? "finished " : "")reminder\(t.count == 1 ? "" : "s")"
        if TurnChannel.current == .spoken {
            var o = Outcome(kind: .needsApproval, line: "\(missing)That is \(what), \(prefs.userAddress): \(Self.names(t)).", proposal: .deleteMany(t.map(\.id)))
            o.brief = SpokenBrief.names(t).map { "\(missing)That is \(what), \(prefs.userAddress): \($0)." }
            return o
        }
        carried = t
        pending = Pending(kind: .deleteMany, candidates: t, intent: Intent(op: .delete), utterance: utterance, expires: now.addingTimeInterval(pendingWindow))
        var o = Outcome(kind: .askWhich, line: "\(missing)Delete \(what), \(prefs.userAddress): \(Self.names(t))?")
        o.brief = SpokenBrief.names(t).map { "\(missing)Delete \(what), \(prefs.userAddress): \($0)?" }
        return o
    }

    /// All or nothing in one commit. A task that was changed in the meantime (done, deleted) is left alone.
    func doDeleteMany(_ ids: [UUID], now: Date, prefs: Preferences) async throws -> Outcome {
        var before: [TaskItem] = [], states: [ReminderState] = [], changes: [StoreChange] = []
        for id in ids {
            guard let t = try await store.task(id: id), t.status != .deleted else { continue }
            var gone = t; gone.status = .deleted
            before.append(t); if let s = try await store.state(for: id) { states.append(s) }
            changes.append(StoreChange(task: gone, removeState: id, event: EventRecord(ts: now, kind: "deleted", taskId: id)))
        }
        guard !before.isEmpty else { return Outcome(kind: .notFound, line: "Those are already gone, \(prefs.userAddress).") }
        try await store.commit(changes)
        recordUndo(tasks: before, states: states, now: now)
        // As it is now: whoever checks the report compares it with the store.
        var o = Outcome(kind: .deleted, task: changes[0].task, line: "Deleted \(before.count): \(Self.names(before)). Say \"undo\" to have them back, \(prefs.userAddress), or \(Trash.sentence("the reminder", before[0].title)) later.")
        o.others = before.dropFirst().map(\.id)
        if before.count > 1 { o.brief = SpokenBrief.deleted(before.count) }
        return o
    }

    /// The answer to "which ones?" when it names several, or one that the older rule could not read.
    func chosen(_ u: String, from c: [TaskItem], now: Date) -> [TaskItem]? {
        guard let q = RemovalRequest.parse(u, answer: true), fallback.parse(u, now: now).allSatisfy({ $0.op == .delete }) else { return nil }
        // "delete everything" is a new request, not an answer about these.
        if q.hasVerb, !q.picks.allSatisfy(RemovalRequest.isName) { return nil }
        let f = find(q, open: c, done: [], focus: c, now: now)
        return f.unclear || !f.missing.isEmpty || f.tasks.isEmpty ? nil : f.tasks
    }
}
