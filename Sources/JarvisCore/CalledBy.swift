import Foundation

/// What the user called the reminder that is to be deleted, ticked off, moved or renamed, held against the one a model picked. A model asked to
/// "delete the call mom reminder" takes the only one there is, and "Delete Pay rent?" needs one careless yes. Rules only.
public struct CalledBy: Sendable {
    /// What the sentence calls the things to be changed. Empty: it names none, or points ("that one", "the second one").
    public let names: [String]
    /// No rule read a name; these are the words of the whole sentence.
    public let loose: Bool
    private let zone: TimeZone

    /// `ops`: the kind of change; a name that belongs to another part of the sentence is not looked at. `new`: words that are the new name or time.
    public init(_ raw: String, ops: Set<IntentOp>, new: String = "", now: Date, zone: TimeZone, isName: Bool = false) {
        self.zone = zone
        let resolver = TimeResolver(timeZone: zone)
        // The name alone, already cut out of the sentence.
        if isName { names = Self.words(raw, resolver).isEmpty && Self.hour(raw) == nil ? [] : [raw]; loose = false; return }
        let parser = FallbackParser(resolver: resolver)
        var found: [String] = [], points = false
        // "Tick off the flights and delete the vendor contract": two orders, each with its own name.
        for part in Self.orders(raw) {
            let all = parser.parse(part, now: now)
            if ops.contains(.delete), let q = RemovalRequest.parse(part), all.allSatisfy({ $0.op == .delete }) {
                for p in q.picks { switch p { case .name(let n), .about(let n): found.append(n); default: points = true } }
                if !q.except.isEmpty { points = true }
            } else if ops.contains(.reschedule), let o = TitleCheck.order(part) { found.append(o.which) } else {
                for i in all where ops.contains(i.op) { if let q = i.targetQuote, !Self.words(q, resolver).isEmpty { found.append(q) } else { points = true } }
            }
        }
        found = found.filter { !Self.words($0, resolver).isEmpty || Self.hour($0) != nil }
        if points || !found.isEmpty { names = points ? [] : found; loose = false; return }
        // Nobody read a name. "The call mom one is not needed" still has one in it, unless it points at something.
        let left = Self.words(raw, resolver).subtracting(TaskMatcher.tokens(new))
        names = left.isEmpty || FallbackParser.hit(Self.pointing, raw) ? [] : [raw]; loose = true
    }

    /// The first name, when none of them can be this reminder. nil: it may be the one.
    public func stranger(to t: TaskItem) -> String? {
        guard !names.isEmpty, !names.contains(where: { fits($0, t) }) else { return nil }
        return loose ? "" : names[0]
    }
    public func fits(_ name: String, _ t: TaskItem) -> Bool {
        let resolver = TimeResolver(timeZone: zone), title = Set(Self.english(TaskMatcher.tokens(t.title))), said = Set(Self.english(TaskMatcher.tokens(name)))
        // A word of the title counts, also when it is a day or an hour ("Friday's demo").
        let shared = said.filter { w in title.contains { Self.close(w, $0) } }
        let want = Self.words(name, resolver)
        if loose { return !shared.isEmpty }
        if want.isEmpty { guard let h = Self.hour(name), let due = t.due else { return true }; return !shared.isEmpty || h == Self.hour(of: due, zone) }
        // A timer is called by its kind, whatever its title is.
        if want.isSubset(of: Self.kinds), t.kind == .alarm || !title.isDisjoint(with: Self.kinds) { return true }
        let missing = want.filter { w in !title.contains { Self.close(w, $0) } }
        if missing.isEmpty { return true }
        // "The plumber call" is "Phone the plumber": what is done with a thing does not tell two things apart, unless there is nothing else.
        let core = missing.subtracting(Self.deeds), own = title.subtracting(Self.deeds).filter { w in !want.contains { Self.close(w, $0) } }
        let hits = shared.subtracting(Self.deeds)
        if hits.isEmpty { return !shared.isEmpty && core.isEmpty && title.isSubset(of: Self.deeds) }
        // One says more than the other ("the bank about the loan", "the bank"). When each has a word of its own they are two things: the Globex
        // invoice and the Acme invoice.
        return core.isEmpty || own.isEmpty
    }

    /// Every word that tells it apart stands in the title. "The workshop outline" fits "Send the outline" and is not covered by it: there may be another.
    public func covers(_ t: TaskItem) -> Bool {
        let resolver = TimeResolver(timeZone: zone), title = Set(Self.english(TaskMatcher.tokens(t.title)))
        return names.contains { name in
            let want = Self.words(name, resolver), found = want.filter { w in title.contains { Self.close(w, $0) } }
            return !found.isEmpty && want.subtracting(found).isSubset(of: Self.deeds)
        }
    }

    /// The name has a word of its own that this title has not. A name that is only an hour or a kind of reminder has none.
    public func lacks(_ t: TaskItem) -> Bool {
        guard !loose, let name = names.first, !covers(t) else { return false }
        let resolver = TimeResolver(timeZone: zone), title = Set(Self.english(TaskMatcher.tokens(t.title)))
        return !Self.words(name, resolver).subtracting(Self.deeds).subtracting(Self.kinds).filter { w in !title.contains { Self.close(w, $0) } }.isEmpty
    }

    /// "The plants, make that Friday": it points, and it names one. Words that only say what is done name nothing.
    public static func names(_ t: TaskItem, in raw: String) -> Bool {
        let title = Set(english(TaskMatcher.tokens(t.title))).subtracting(deeds).subtracting(filler)
        return english(TaskMatcher.tokens(raw)).contains { w in title.contains { close(w, $0) } }
    }

    /// Those on the list that come near to what was said, for the answer. Never a question.
    public func near(_ open: [TaskItem]) -> [TaskItem] {
        guard let n = names.first else { return [] }
        let said = Self.words(n, TimeResolver(timeZone: zone))
        // Another call or another invoice is not near, it only is of the same kind: naming it would sound like an offer.
        let own = said.subtracting(Self.deeds).subtracting(Self.papers)
        return Array(open.filter { t in Self.english(TaskMatcher.tokens(t.title)).contains { h in own.contains { Self.close($0, h) } } }.prefix(3))
    }
    /// "I cannot find "the team dinner" on your list. The nearest is "Prepare the team standup". Nothing was deleted."
    public func notThere(_ name: String, _ open: [TaskItem], done: String) -> String {
        let n = name.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;")), near = near(open)
        return "I cannot find \(n.isEmpty || n.count > 60 ? "that" : "\"\(n)\"") on your list. "
            + (near.isEmpty ? "" : "The nearest \(near.count == 1 ? "is" : "are") \(Pipeline.names(near)). ") + "Nothing was \(done)."
    }

    private static let nextOrder = #"(?:,|,? (?:and|then|aur)) (?:(?:and|then|also|please) )*(?=(?:delete|remove|cancel|erase|move|push|reschedule|postpone|snooze|tick|mark|check off|cross|complete|finish|rename)\b)"#
    static func orders(_ s: String) -> [String] {
        s.replacingOccurrences(of: nextOrder, with: "\u{1}", options: [.regularExpression, .caseInsensitive]).split(separator: "\u{1}").map(String.init)
    }
    private static func words(_ s: String, _ r: TimeResolver) -> Set<String> {
        let rest = r.extract(from: FallbackParser.english(s)).rest
        return Set(english(Pipeline.identifying(rest).filter { !filler.contains($0) }))
    }
    /// "Bijli ka bill" is "Pay electricity bill". Only everyday things with one meaning.
    private static func english(_ w: [String]) -> [String] { w.map { hindi[$0] ?? $0 } }
    private static let hindi: [String: String] = Dictionary(["bijli": "electricity", "kiraya": "rent", "doodh": "milk", "paani": "water", "pani": "water", "dawai": "medicine", "dawa": "medicine", "gaadi": "car", "gadi": "car", "sabzi": "vegetables", "sabji": "vegetables",
        "paudhe": "plants", "kapde": "clothes", "kapda": "clothes", "khana": "food", "ghar": "home", "dukaan": "shop", "kitaab": "book", "kitab": "book", "chaabi": "key", "chabi": "key", "khata": "account", "maa": "mom", "mummy": "mom", "mum": "mom", "mother": "mom", "papa": "dad", "father": "dad"].map { (TaskMatcher.stem($0.key), TaskMatcher.stem($0.value)) }, uniquingKeysWith: { a, _ in a })
    /// Misheard or mistyped. A first letter is hardly ever lost: "light" is not "flight".
    private static func close(_ a: String, _ b: String) -> Bool { a == b || a.first == b.first && a.count >= 4 && b.count >= 4 && Pipeline.distance(a, b) <= (a.count >= 7 ? 2 : 1) }
    private static func hour(_ s: String) -> [Int]? {
        let n = s as NSString
        guard let m = Pipeline.hourRx.firstMatch(in: s, range: NSRange(location: 0, length: n.length)), let h = Int(n.substring(with: m.range(at: 1))), (1...12).contains(h) else { return nil }
        return [h % 12 + (n.substring(with: m.range(at: 3)).lowercased() == "p" ? 12 : 0), m.range(at: 2).location == NSNotFound ? 0 : Int(n.substring(with: m.range(at: 2))) ?? 0]
    }
    private static func hour(of d: Date, _ zone: TimeZone) -> [Int] { let c = Calendar.current.dateComponents(in: zone, from: d); return [c.hour ?? 0, c.minute ?? 0] }

    private static func stems(_ s: String) -> Set<String> { Set(s.split(separator: " ").flatMap { TaskMatcher.tokens(String($0)) }) }
    private static let kinds = stems("timer alarm countdown wake up alert notification")
    /// What is done with a thing, or what kind of thing it is. Two reminders may share it and nothing else.
    private static let deeds = stems("call phone ring dial text message ping talk speak meet meeting appointment visit session email mail write reply submit file filing pay payment transfer buy purchase order pick collect fetch bring take drop return give book reserve make prepare draft finish start review read check look clean wash fix repair renew update go event trip ticket karna karo jana jaana lena dena milna")
    private static let papers = stems("invoice bill receipt report document paper form contract letter quote list note file")
    /// Words around a name that are no part of it, in English and in Hindi written in Latin letters.
    private static let filler = stems("""
        i you he she we they him her them us your his their our mine who what when which where whom there here not no yes yeah ok okay hey so but or if then than now just really actually sorry oops wait oh well also too very already finally \
        be been being am do does did will would shall should can could may might must want need like let lets go going gone take took taken make made put keep give be by from into over all every each both either another other others next last first second third fourth fifth final \
        move moved push shift postpone reschedule change rename named name title delay prepone later earlier sooner forward back instead cancel erase clear wipe trash bin scratch strike cross tick off mark close longer bother stop no more \
        add added set made create created mention mentioned said told ask asked thing stuff item entry list plate day time today tomorrow morning afternoon evening night week month hour minute oclock baje \
        happen happened sorted sort over done through complete finish wrapped taken care long short old new recent current pending open upcoming overdue late \
        wala wali wale ko ka ki ke se pe par mein me hai hain tha thi ho gaya gayi gaye kar karo kardo kiya diya do de dena dijiye hata hatao hatado nikal nikalo mita mitao mera meri mere mujhe maine woh wo yeh ye isko usko ise use bhai yaar zara please aur bhi abhi kal aaj parso subah shaam raat dopahar nahi nahin haan arre bhar bhara bheja number one two three four five six seven eight nine ten
        """)
    private static let pointing = FallbackParser.rx(#"\b(?:it|that|this|them|those|these|both|first|second|third|fourth|fifth|last|other|others|all|every|everything|overdue|rest|next|isko|usko|ise|use|woh|yeh)\b|(?<=^|the )\b(?:one|ones)\b"#)
}
