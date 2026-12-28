import Foundation
import KitAdvice

public struct BalanceItem: Equatable, Sendable {
    public var label: String
    public var done: Int?
    public var target: Int?
    public var category: String
    public var available: Bool
    public init(label: String, done: Int?, target: Int?, category: String, available: Bool = true) {
        self.label = label; self.done = done; self.target = target; self.category = category; self.available = available
    }
}

/// A ritual prompt as the digest sees it (text, priority, category, id). `priority` nil = not a whole number (sorts last).
public struct RitualItem: Equatable, Sendable {
    public var text: String
    public var priority: Int?
    public var category: String
    public var id: String
    public init(text: String, priority: Int?, category: String, id: String = "") { self.text = text; self.priority = priority; self.category = category; self.id = id }
}

public struct DigestSources: Sendable {
    public var tz: TimeZone
    public var tasks: [JSON]?
    public var reminders: [JSON]?
    public var blocks: [JSON]?
    public var balance: [BalanceItem]?
    public var pipeline: [String]?
    public var rituals: [RitualItem]?
    public var finishedYesterday: Int?
    public var carryOver: String?
    /// label -> count, in the order the labels should be listed
    public var heldLabels: [(String, Int)]?
    public var speakPrivate: Bool
    public var skipped: [String: String]
    /// The user's safety region for the crisis card a screened digest becomes (`AdviceCrisis.unsetRegion`: India AND US lines).
    public var safetyRegion: String = AdviceCrisis.unsetRegion

    public init(tz: TimeZone, tasks: [JSON]? = nil, reminders: [JSON]? = nil, blocks: [JSON]? = nil, balance: [BalanceItem]? = nil,
                pipeline: [String]? = nil, rituals: [RitualItem]? = nil, finishedYesterday: Int? = nil, carryOver: String? = nil, heldLabels: [(String, Int)]? = nil,
                speakPrivate: Bool = false, skipped: [String: String] = [:]) {
        self.tz = tz; self.tasks = tasks; self.reminders = reminders; self.blocks = blocks; self.balance = balance; self.pipeline = pipeline
        self.rituals = rituals; self.finishedYesterday = finishedYesterday; self.carryOver = carryOver; self.heldLabels = heldLabels; self.speakPrivate = speakPrivate
        self.skipped = skipped
    }
}

public struct DigestSection: Equatable, Sendable {
    public var name: String
    public var body: String
}

public struct Digest: Equatable, Sendable {
    public var day: String
    public var text: String
    public var genericText: String
    public var sections: [DigestSection]
    public var empty: Bool
    public var hasPrivate: Bool
    public var hasNames: Bool
    public var wordCount: Int
    public var skipped: [DigestSection]  // (section, reason word), sorted by section
    public var ritualIds: [String] = []
    public var guardKind: String? = nil
    public var guardFamily: String? = nil
    public var guardScript: String? = nil
}

public enum DigestBuilder {
    typealias T = ProactiveData.Templates
    static let D = ProactiveData.Digest.self

    static func join(_ items: [String]) -> String {
        if items.count <= 1 { return items.joined() }
        return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }

    static func listed(_ items: [String]) -> String {
        var shown = Array(items.prefix(D.MAX_LISTED))
        let extra = items.count - D.MAX_LISTED
        if extra > 0 {
            shown.append(PText.fill(T.MORE, ["n": String(extra)]))
            return shown.count > 1 ? shown.dropLast().joined(separator: ", ") + ", " + shown[shown.count - 1] : shown[0]
        }
        return join(shown)
    }

    static func clock(_ h: Int, _ m: Int) -> String {
        let h12 = h % 12 == 0 ? 12 : h % 12
        let ap = h < 12 ? "am" : "pm"
        return m == 0 ? "\(h12) \(ap)" : "\(h12):\(String(format: "%02d", m)) \(ap)"
    }

    static func title(_ row: JSON) -> String {
        let v = row["title"]
        let s = (v?.truthy ?? false) ? v!.pyStr : ""
        return PText.speakable(s, D.TITLE_WORDS)
    }

    static func num(_ v: JSON?, _ dflt: Int = 99) -> Int { v?.int ?? dflt }

    static func rows(_ v: [JSON]?) -> [JSON] { (v ?? []).filter { $0.isObject } }

    static func tasks(_ s: DigestSources) -> [String] {
        let sorted = Py.stableSorted(rows(s.tasks)) { num($0["priority"]) < num($1["priority"]) }
        return Array(sorted.map(title).filter { !$0.isEmpty }.prefix(D.MAX_TASKS))
    }

    static func reminders(_ s: DigestSources, today: LocalTime.Parts) -> [String] {
        var out: [(Double, String)] = []
        for r in rows(s.reminders) {
            let t = title(r)
            var due: Double?
            switch r["due_utc"] {
            case .some(.int(let i)): due = Double(i)
            case .some(.double(let d)): due = d
            case .some(.bool(let b)): due = b ? 1 : 0  // Python: bool is an int
            default: due = nil
            }
            guard !t.isEmpty, let d = due, d.isFinite, abs(d) < 1e11 else { continue }
            let p = LocalTime.parts(d, s.tz)
            if (p.year, p.month, p.day) == (today.year, today.month, today.day) {
                out.append((d, PText.fill(T.AT, ["title": t, "time": clock(p.hour, p.minute)])))
            }
        }
        return out.sorted { $0.0 != $1.0 ? $0.0 < $1.0 : Py.less($0.1, $1.1) }.map { $0.1 }
    }

    static func blocks(_ s: DigestSources) -> [String] {
        var out: [String] = []
        for r in rows(s.blocks) {
            let t = title(r)
            if t.isEmpty { continue }
            let v = r["start_local"]
            let raw = (v?.truthy ?? false) ? v!.pyStr : ""
            if let m = RxCache.get(D.TIME).search(raw), let h = Py.int(m.group(1) ?? ""), let mi = Py.int(m.group(2) ?? "") {
                out.append(PText.fill(T.AT, ["title": t, "time": clock(h % 24, mi)]))
            } else {
                out.append(t)
            }
        }
        return out
    }

    /// `_generic_ritual`: a private prompt that may not be spoken is still delivered as a line that names no one: its own generic
    /// wording when it has one, else the per-category line.
    static func genericRitual(_ p: RitualItem) -> String {
        if isGenericText(p.text) { return p.text }
        return D.PRIVATE_GENERIC.first(where: { $0.0 == p.category })?.1 ?? D.PRIVATE_GENERIC_DEFAULT
    }

    static func isGenericText(_ text: String) -> Bool { D.GENERIC_FIXED.contains(text) || RxCache.get(D.GENERIC_RE).match(text) != nil }

    static func rituals(_ s: DigestSources) -> (lines: [String], hasPrivate: Bool, ids: [String]) {
        var rows: [(Int, String, Bool, String)] = []
        for p in s.rituals ?? [] {
            let priv = D.PRIVATE_CATEGORIES.contains(p.category)
            let shownPrivate = priv && s.speakPrivate
            let src = (shownPrivate || !priv) ? p.text : genericRitual(p)
            let raw = PText.speakable(src, D.RITUAL_WORDS)
            if !raw.isEmpty && Wording.isCalm(raw) { rows.append((p.priority ?? 99, raw, shownPrivate, p.id)) }
        }
        rows = Array(Py.stableSorted(rows) { $0.0 < $1.0 }.prefix(D.MAX_RITUALS))
        return (rows.map { $0.1 }, rows.contains { $0.2 }, rows.map { $0.3 }.filter { !$0.isEmpty })
    }

    static func balance(_ s: DigestSources) -> (line: String, isPrivate: Bool) {
        let ok = (s.balance ?? []).filter {
            $0.available && $0.done != nil && $0.target != nil && (s.speakPrivate || !D.PRIVATE_CATEGORIES.contains($0.category))
        }
        guard var best = ok.first else { return ("", false) }
        func key(_ b: BalanceItem) -> (Bool, Bool) { (D.PRIVATE_CATEGORIES.contains(b.category), (b.done ?? 0) >= (b.target ?? 0)) }
        for b in ok.dropFirst() {
            let k = key(b), kb = key(best)
            if (!k.0 && kb.0) || (k.0 == kb.0 && !k.1 && kb.1) { best = b }
        }
        let label = Py.slice(best.label, 0, 1).lowercased() + Py.slice(best.label, 1)
        return ("\(label) \(best.done!) of \(best.target!)", D.PRIVATE_CATEGORIES.contains(best.category))
    }

    static func changes(_ s: DigestSources) -> String {
        var parts: [String] = []
        if let f = s.finishedYesterday, f != 0 {
            parts.append(PText.fill(T.FINISHED, ["count": PText.plural(f, "task")]))
        }
        let held = (s.heldLabels ?? []).filter { $0.1 > 0 }.map { PText.plural($0.1, $0.0) }
        if !held.isEmpty { parts.append(PText.fill(T.HELD, ["items": listed(held)])) }
        return parts.joined(separator: " ")
    }

    static func wc(_ s: String) -> Int { Py.split(s).count }

    /// Every owner-sourced string the digest may draw on, uncut (titles are shortened when spoken): `_raw_texts`.
    static func rawTexts(_ s: DigestSources) -> [String] {
        func str(_ r: JSON) -> String { let v = r["title"]; return (v?.truthy ?? false) ? v!.pyStr : "" }
        var out = (rows(s.tasks) + rows(s.reminders) + rows(s.blocks)).map(str)
        out += (s.rituals ?? []).map { $0.text }
        out += (s.pipeline ?? []).filter { !$0.isEmpty }
        out += (s.balance ?? []).map { $0.label }
        var seen = Set<String>()
        for (k, _) in s.heldLabels ?? [] where seen.insert(k).inserted { out.append(k) }  // dict keys: first position wins
        if let c = s.carryOver, !c.isEmpty { out.append(c) }
        return out.filter { !Py.strip($0).isEmpty }
    }

    public static func build(now: Double, _ s: DigestSources) -> Digest {
        let d = compose(now: now, s)
        if let hit = TextGuard.crisisHit(rawTexts(s) + [d.text, d.genericText]) {
            let card = TextGuard.cardText(region: s.safetyRegion)
            return Digest(day: d.day, text: card, genericText: card, sections: [DigestSection(name: "crisis", body: card)], empty: false,
                          hasPrivate: false, hasNames: false, wordCount: wc(card), skipped: d.skipped, ritualIds: [],
                          guardKind: "crisis", guardFamily: hit.family, guardScript: hit.script)
        }
        if !d.empty, let lint = TextGuard.lintHit(d.text) {
            var c = d
            c.text = d.genericText; c.sections = [DigestSection(name: "counts", body: d.genericText)]; c.hasPrivate = false; c.hasNames = false
            c.wordCount = wc(d.genericText); c.ritualIds = []; c.guardKind = "lint"; c.guardFamily = lint.family
            return c
        }
        return d
    }

    static func compose(now: Double, _ s: DigestSources) -> Digest {
        let local = LocalTime.parts(now, s.tz)
        let morning = local.hour < 12
        var sections: [DigestSection] = []
        var priv = false
        let skipped = s.skipped.sorted { Py.less($0.key, $1.key) }.map { DigestSection(name: $0.key, body: $0.value) }

        let tk = tasks(s)
        if !tk.isEmpty {
            let body = tk.count == 1 ? PText.fill(T.TASKS_ONE, ["items": tk[0]])
                : PText.fill(T.TASKS_MANY, ["n": String(tk.count), "items": join(tk)])
            sections.append(DigestSection(name: "tasks", body: body))
        }
        let rem = reminders(s, today: local)
        if !rem.isEmpty { sections.append(DigestSection(name: "reminders", body: PText.fill(T.REMINDERS, ["items": listed(rem)]))) }
        let blk = blocks(s)
        if !blk.isEmpty { sections.append(DigestSection(name: "calendar", body: PText.fill(T.CALENDAR, ["items": listed(blk)]))) }
        let rit = rituals(s)
        if !rit.lines.isEmpty {
            sections.append(DigestSection(name: "rituals", body: PText.fill(T.RITUALS, ["items": join(rit.lines)])))
            priv = priv || rit.hasPrivate
        }
        let carry = PText.speakable(s.carryOver ?? "", D.CARRY_WORDS)
        if !carry.isEmpty && Wording.isCalm(carry) { sections.append(DigestSection(name: "carry_over", body: PText.fill(T.CARRY_OVER, ["text": carry]))) }
        let bal = balance(s)
        if !bal.line.isEmpty {
            sections.append(DigestSection(name: "balance", body: PText.fill(T.BALANCE, ["items": bal.line])))
            priv = priv || bal.isPrivate
        }
        if let line = (s.pipeline ?? []).first(where: { !$0.isEmpty && Wording.isCalm($0) }) {
            sections.append(DigestSection(name: "pipeline", body: PText.fill(T.PIPELINE, ["item": PText.speakable(line, D.PIPELINE_WORDS)])))
        }
        let chg = changes(s)
        if !chg.isEmpty { sections.append(DigestSection(name: "changes", body: chg)) }

        let day = String(format: "%04d-%02d-%02d", local.year, local.month, local.day)
        if sections.isEmpty {
            let line = morning ? T.EMPTY_MORNING : T.EMPTY_OTHER
            return Digest(day: day, text: line, genericText: line, sections: [], empty: true, hasPrivate: false, hasNames: false,
                          wordCount: wc(line), skipped: skipped)
        }
        let greeting = morning ? T.GREETING_MORNING : T.GREETING_OTHER
        var kept: [DigestSection] = []
        var words = wc(greeting)
        for sec in sections {  // priority order; a section that would push past the cap is skipped, a shorter later one may fit
            let n = wc(sec.body)
            if words + n <= D.MAX_WORDS { kept.append(sec); words += n }
        }
        let final = ([greeting] + kept.map { $0.body }).joined(separator: " ")
        var counts: [String] = []
        if !tk.isEmpty { counts.append(PText.plural(tk.count, "task")) }
        if !rem.isEmpty { counts.append(PText.plural(rem.count, "reminder")) }
        if !blk.isEmpty { counts.append(PText.plural(blk.count, "calendar block")) }
        if !rit.lines.isEmpty { counts.append(PText.plural(rit.lines.count, "ritual")) }
        let generic = counts.isEmpty ? greeting : greeting + " " + PText.fill(T.GENERIC_HAVE, ["items": join(counts)])
        let names = !tk.isEmpty || !rem.isEmpty || !blk.isEmpty || !rit.lines.isEmpty || kept.contains { $0.name == "carry_over" }
        return Digest(day: day, text: final, genericText: generic, sections: kept, empty: false,
                      hasPrivate: priv && kept.contains { $0.name == "balance" || $0.name == "rituals" }, hasNames: names,
                      wordCount: wc(final), skipped: skipped, ritualIds: kept.contains { $0.name == "rituals" } ? rit.ids : [])
    }
}

public enum DigestGuard {
    public typealias Hit = TextGuard.Hit
    public static let unsetRegion = AdviceCrisis.unsetRegion
    public static func cardText(region: String) -> String { TextGuard.cardText(region: region) }
    public static func isCard(_ text: String) -> Bool { TextGuard.isCard(text) }
    public static func crisisHit(_ texts: [String]) -> Hit? { TextGuard.crisisHit(texts) }
    public static func lintHit(_ text: String) -> Hit? { TextGuard.lintHit(text) }
    public static func screen(_ texts: [String], composed: String? = nil) -> Hit? { TextGuard.screen(texts, composed: composed) }
}
