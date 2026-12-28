import Foundation

public struct DateRecord: Equatable, Sendable {
    public var id: Int, name: String, kind: String, label: String, month: Int, day: Int
    public init(id: Int, name: String, kind: String, label: String, month: Int, day: Int) { self.id = id; self.name = name; self.kind = kind; self.label = label; self.month = month; self.day = day }
}
public struct IfThenRecord: Equatable, Sendable {
    public var id: Int, name: String?, cue: String, action: String, cadenceDays: Int, fadeAfter: Int, successes: Int, lastSurfaced: String?, enabled: Bool
    public init(id: Int, name: String?, cue: String, action: String, cadenceDays: Int, fadeAfter: Int, successes: Int, lastSurfaced: String?, enabled: Bool) {
        self.id = id; self.name = name; self.cue = cue; self.action = action; self.cadenceDays = cadenceDays; self.fadeAfter = fadeAfter
        self.successes = successes; self.lastSurfaced = lastSurfaced; self.enabled = enabled
    }
}
public struct DueDate: Equatable { public var key: String, name: String, kind: String, label: String, days: Int }

public enum Relationships {
    typealias C = RitualsData.Relationships

    /// Days between reminders: the full schedule until `fadeAfter` successes, then doubled after each further block (at most x8).
    public static func fadeGap(cadenceDays: Int, successes: Int, fadeAfter: Int) -> Int {
        let stage = min(max(successes, 0) / max(fadeAfter, 1), C.MAX_STAGE)
        return cadenceDays * (1 << stage)
    }

    /// The next date on or after `today` for a month/day; Feb 29 in a common year (or any impossible month/day) falls on Feb 28.
    public static func nextOccurrence(month: Int, day: Int, today: CivilDate) throws -> CivilDate {
        for year in today.year..<(today.year + 9) {
            guard let cand = CivilDate(year, month, day) ?? CivilDate(year, 2, 28) else { continue }
            if cand >= today { return cand }
        }
        throw RitualError("no upcoming date")
    }

    /// Dates inside the lead window that have not been sent yet; rows in id order.
    public static func dueDates(_ rows: [DateRecord], today: CivilDate, lead: Int, sent: (String) -> Bool) -> [DueDate] {
        var out: [DueDate] = []
        for r in rows.sorted(by: { $0.id < $1.id }) {
            guard let occ = try? nextOccurrence(month: r.month, day: r.day, today: today) else { continue }
            let delta = occ - today
            if delta > lead { continue }
            let key = "date:\(r.id):\(occ.iso):\(delta == 0 ? "0" : "lead")"
            if !sent(key) { out.append(DueDate(key: key, name: r.name, kind: r.kind, label: r.label, days: delta)) }
        }
        return out
    }

    public static func dueIfThens(_ rows: [IfThenRecord], today: CivilDate) -> [IfThenRecord] {
        rows.filter { $0.enabled }.sorted { $0.id < $1.id }.filter { r in
            let gap = fadeGap(cadenceDays: r.cadenceDays, successes: r.successes, fadeAfter: r.fadeAfter)
            guard let last = r.lastSurfaced else { return true }
            guard let d = CivilDate.fromISO(last) else { return false }
            return today - d >= gap
        }
    }

    // MARK: validation (the checks the store methods run before they write)

    static func optionalName(_ name: JSON?) throws -> String? {
        guard let n = name, !n.isNull, !Py.strip(n.pyStr).isEmpty else { return nil }
        return try Ritual.cleanText(n, 60, "name")
    }

    public struct DateEntry: Equatable { public var name: String, kind: String, label: String; public var month: Int, day: Int; public var year: Int? }

    public static func validateDate(name: JSON?, kind: JSON?, month: JSON?, day: JSON?, year: JSON?, label: JSON?) throws -> DateEntry {
        guard let k = kind?.string, C.DATE_KINDS.contains(k) else { throw RitualError("kind must be one of: " + C.DATE_KINDS.joined(separator: ", ")) }
        guard let m = month?.int, let d = day?.int else { throw RitualError("month and day must be whole numbers") }
        guard CivilDate(2000, m, d) != nil else { throw RitualError("that is not a real calendar day") }  // 2000 is a leap year
        var y: Int?
        if let yy = year, !yy.isNull {
            guard let i = yy.int, (1900...2100).contains(i) else { throw RitualError("year must be between 1900 and 2100") }
            y = i
        }
        var lab = ""
        if let l = label, l.truthy, !Py.strip(l.pyStr).isEmpty { lab = try Ritual.cleanText(l, 80, "label") }
        return DateEntry(name: try Ritual.cleanText(name, 60, "name"), kind: k, label: lab, month: m, day: d, year: y)
    }

    public static func validatePref(name: JSON?, kind: JSON?, text: JSON?) throws -> (name: String, kind: String, text: String) {
        guard let k = kind?.string, C.PREF_KINDS.contains(k) else { throw RitualError("kind must be 'likes' or 'dislikes'") }
        let body = try Ritual.cleanText(text, 200, "text")
        return (try Ritual.cleanText(name, 60, "name"), k, body)
    }

    /// Appreciation (limit 500) and moment (limit 300) share one shape: a text and an optional person.
    public static func validateNote(text: JSON?, name: JSON?, limit: Int) throws -> (text: String, name: String?) {
        let body = try Ritual.cleanText(text, limit, "text")
        return (body, try optionalName(name))
    }

    public static func validateIfThen(cue: JSON?, action: JSON?, name: JSON?, cadenceDays: JSON?, fadeAfter: JSON?) throws
        -> (cue: String, action: String, name: String?, cadenceDays: Int, fadeAfter: Int) {
        let c = try Ritual.cleanText(cue, 120, "cue"), a = try Ritual.cleanText(action, 200, "action")
        func whole(_ v: JSON?, _ dflt: Int, _ lo: Int, _ hi: Int, _ field: String) throws -> Int {
            guard let j = v else { return dflt }
            guard let i = j.int, (lo...hi).contains(i) else { throw RitualError("\(field) must be a whole number from \(lo) to \(hi)") }
            return i
        }
        let cad = try whole(cadenceDays, 7, 1, 60, "cadence_days"), fade = try whole(fadeAfter, 3, 1, 20, "fade_after")
        return (c, a, try optionalName(name), cad, fade)
    }

    /// `_fold`: NFKC, then NFKD with accents removed from Latin/Greek/Cyrillic letters (Indic vowel signs and Hebrew/Arabic marks
    /// stay: they change the word), NFC, then `str.casefold()` (full case folding, from the generated table).
    public static func fold(_ text: String) -> String {
        let t = text.unicodeScalars.split(separator: "\u{A7F1}", omittingEmptySubsequences: false)
            .map { String($0).precomposedStringWithCompatibilityMapping.decomposedStringWithCompatibilityMapping }
            .joined(separator: "\u{A7F1}")
        var out: [Unicode.Scalar] = []
        for ch in t.unicodeScalars {
            if ch.properties.canonicalCombiningClass.rawValue != 0, let last = out.last, last.value < 0x0590 { continue }
            out.append(ch)
        }
        let nfc = Py.string(out).precomposedStringWithCanonicalMapping
        var res = String.UnicodeScalarView()
        for c in nfc.unicodeScalars { if let m = casefoldTable[c.value] { res.append(contentsOf: m) } else { res.append(c) } }
        return String(res)
    }

    static let casefoldTable: [UInt32: [Unicode.Scalar]] = {
        var d: [UInt32: [Unicode.Scalar]] = [:]
        for entry in RitualsData.Fold.CASEFOLD.split(separator: ";") {
            let kv = entry.split(separator: ":")
            guard kv.count == 2, let k = UInt32(kv[0], radix: 16) else { continue }
            d[k] = kv[1].split(separator: "+").compactMap { UInt32($0, radix: 16).flatMap(Unicode.Scalar.init) }
        }
        return d
    }()

    /// forget_person: does `text` name `name` as a whole word? Both sides are folded first ("ASHA", "\u{C1}sha", fullwidth);
    /// word characters are letters, numbers and `_`. `name` must already be cleaned (see `forgetTarget`).
    public static func mentions(name: String, in text: String) -> Bool { mentionsFolded(target: fold(name), in: text) }

    static func mentionsFolded(target: String, in text: String) -> Bool {
        let n = Array(target.unicodeScalars), t = Array(fold(text).unicodeScalars)
        guard !n.isEmpty, t.count >= n.count else { return false }
        for i in 0...(t.count - n.count) {
            if i > 0 && isWord(t[i - 1]) { continue }
            if !(0..<n.count).allSatisfy({ t[i + $0] == n[$0] }) { continue }
            let end = i + n.count
            if end < t.count && isWord(t[end]) { continue }
            return true
        }
        return false
    }

    /// The folded name to look for: cleaned like any name (60 characters), refused when nothing is left after folding.
    public static func forgetTarget(_ name: JSON?) throws -> String {
        let n = try Ritual.cleanText(name, 60, "name")
        let target = fold(n)
        if Py.strip(target).isEmpty { throw RitualError("name must contain letters") }
        return target
    }

    public struct ForgetSnapshot: Equatable {
        public var people: [String] = []
        public var dates: [(person: String, label: String)] = []
        public var prefs: [(person: String, text: String)] = []
        public var appreciations: [(person: String?, text: String)] = []
        public var moments: [(person: String?, text: String)] = []
        public var ifthens: [(person: String?, cue: String, action: String)] = []
        public var memories: [String] = []
        public var evenings: [(day: String, question: String, text: String, category: String)] = []
        public init() {}
        public static func == (a: ForgetSnapshot, b: ForgetSnapshot) -> Bool { a.people == b.people && a.memories == b.memories }
    }

    public static func forgetCounts(target: String, _ s: ForgetSnapshot) -> [(String, Int)] {
        func names(_ v: String?) -> Bool { v.map { mentionsFolded(target: target, in: $0) } ?? false }
        let gone = Set(s.people.filter { names($0) })
        var people = 0, dates = 0, prefs = 0, apps = 0, moms = 0, ifs = 0, mem = 0
        people = gone.count
        // rows linked to a deleted person go with the person (ON DELETE CASCADE), the rest are matched on their own text
        for r in s.dates { if gone.contains(r.person) || names(r.label) { dates += 1 } }
        for r in s.prefs { if gone.contains(r.person) || names(r.text) { prefs += 1 } }
        for r in s.appreciations { if (r.person.map { gone.contains($0) } ?? false) || names(r.text) { apps += 1 } }
        for r in s.moments { if (r.person.map { gone.contains($0) } ?? false) || names(r.text) { moms += 1 } }
        for r in s.ifthens { if (r.person.map { gone.contains($0) } ?? false) || names(r.cue) || names(r.action) { ifs += 1 } }
        for m in s.memories where names(m) { mem += 1 }
        let eve = s.evenings.filter { names($0.text) }.count
        return [("people", people), ("dates", dates), ("prefs", prefs), ("appreciations", apps), ("moments", moms), ("ifthen", ifs),
                ("evenings", eve), ("memories", mem), ("message_context", 0), ("memories_sealed_unchecked", 0)]
    }

    public static func eveningsNaming(target: String, _ rows: [(day: String, question: String, text: String, category: String)])
        -> [(day: String, question: String, text: String, category: String)] {
        if Py.strip(target).isEmpty { return [] }
        return rows.sorted { ($0.day, $0.question) < ($1.day, $1.question) }.filter { mentionsFolded(target: target, in: $0.text) }
    }

    /// Deletes the evening answers that name the person from the store; returns how many.
    @discardableResult
    public static func forgetEvenings(target: String, in store: inout EveningStore) -> Int {
        let gone = eveningsNaming(target: target, store.allRows)
        for r in gone { store.rows[r.day]?[r.question] = nil; if store.rows[r.day]?.isEmpty == true { store.rows[r.day] = nil } }
        return gone.count
    }

    /// `not_covered`: the plain list of what forgetting cannot reach.
    public static func notCovered(sealedUnchecked: Int) -> String {
        var parts = ["Not covered: chat history (conversations that mention the name are not searched; delete them from the history page), backups or exports you made earlier (they still contain it until you delete them), and anything kept in other apps."]
        if sealedUnchecked != 0 {
            parts.append("\(sealedUnchecked) encrypted saved note\(sealedUnchecked != 1 ? "s" : "") could not be checked because the vault key is not set; set it and run this again.")
        }
        return parts.joined(separator: " ")
    }

    static func isWord(_ c: Unicode.Scalar) -> Bool {
        if c == "_" { return true }
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }
}
