import Foundation
import JarvisCore

/// Notes, expenses and decisions, matched on the whole sentence by rules. No model, so nothing here can be talked into anything.
public final class JournalRouter: UtteranceRouter, @unchecked Sendable {
    let store: JournalStore; let now: @Sendable () -> Date; let tz: TimeZone
    /// Whether a note is about something private. Unless told otherwise every note may be, and only the exact phrase finds it.
    let isPrivate: @Sendable (String) -> Bool
    public init(store: JournalStore, timeZone: TimeZone, now: @escaping @Sendable () -> Date = { Date() }, isPrivate: @escaping @Sendable (String) -> Bool = { _ in true }) { self.isPrivate = isPrivate; self.store = store; self.tz = timeZone; self.now = now }

    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    static func g(_ r: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)).trimmingCharacters(in: .whitespaces) }
    }
    static let note = rx(#"^(?:note(?: to self)?|jot down|write down|make a note)\s*(?:that|:|-)?\s+(.+)$"#)
    static let spent = rx(#"^(?:i\s+)?(?:spent|paid)\s+(?:about\s+|around\s+)?([$€£₹]|rs\.?\s*|inr\s*|usd\s*|eur\s*|gbp\s*)?(\d(?:[\d,]*\d)?(?:\.\d{1,2})?)\s*(dollars|bucks|euros|pounds|rupees|usd|eur|gbp|inr)?\s*(?:on|for)\s+(.+)$"#)
    static let expenseCmd = rx(#"^expense\s+([$€£₹])?(\d(?:[\d,]*\d)?(?:\.\d{1,2})?)(?![\w.,])"# + "(?!" + unit + #")\s*(.*)$"#)
    /// Behind a number: it is more than the digits say.
    private static let unit = #"\s*(?:and a half |and a quarter )?(?:k|hundred|thousand|lakhs?|lacs?|million|billion|grand|crores?|cr|hazaa?r|hajaa?r|sau|paise)\b"#
    private static let unitAhead = rx(#"^expense\s+[$€£₹]?\s*\d[\d.,]*"# + unit)
    /// "Expense 2 crore office": meant for the journal, and not to be passed on as something else.
    public static func unreadExpense(_ t: String) -> Bool { g(unitAhead, t) != nil }
    private static let unread = rx(#"(?:\d|\b(?:an?|one|two|three|four|five|six|seven|eight|nine|ten|twenty|fifty|hundred|half|ek|do|teen|chaa?r|paanch))\s*(?:(?:k|thousand|lakhs?|lacs?|million)\s+)?(?:crores?|cr|hazaa?r|hajaa?r|paise|billion)\b"#)
    public static let unreadAmount = "I cannot read one of the amounts, so nothing was saved. Please say it in digits."
    /// An expense whose name holds a second amount that the rules cannot read: saved, that part would be lost without a word.
    static func holdsUnread(_ what: String) -> Bool { g(unread, what) != nil }
    static let decided = rx(#"^(?:i\s+)?(?:decided|decide)\s+(?!(?:what|whether|if|which|who|when|where|how|between|on\s+(?:what|whether|which))\b)(?:to\s+)?(.+?)(?:(?=[,;]|\s+i(?:'m| am)\b|\s+\d{1,2}\s*%\s*(?:sure|confident|certain))[,;]?\s+(?:i(?:'m| am)\s+)?(\d{1,2})\s*%\s*(?:sure|confident|certain)?)?$"#)
    static let decisionCmd = rx(#"^decision\s*(?::|-)\s*(.+?)(?:(?=[,;]|\s+\d{1,2}\s*%\s*(?:sure|confident|certain))[,;]?\s+(\d{1,2})\s*%\s*(?:sure|confident|certain)?)?$"#)
    static let resolved = rx(#"^(?:the\s+)?decision\s+(?:to\s+)?(.+?)\s+(?:was|turned out)\s+(?:a\s+)?(right|good|correct|wrong|bad|a mistake|mistake)(?:\s+call)?$"#)
    static let food = rx(#"\b(?:food|lunch|dinner|breakfast|brunch|snacks?|coffee|chai|tea|groceries|restaurant|cafe|swiggy|zomato|meals?|pizza|biryani)\b"#)
    static let notesQ = rx(#"^(?:what|show(?: me)?)\s+(?:(?:are|were)\s+)?(?:my\s+)?(?:recent\s+)?notes(?:\s+do i have)?(?:\s+(?:about|on)\s+(.+))?$"#)
    static let calibQ = rx(#"^how\s+(?:well[- ]|good is my\s+)?calibrated\s*(?:am i|is my judgement|is my judgment)?$|^(?:my\s+)?(?:decision\s+)?calibration$|^how are my decisions(?: going)?$"#)
    static let openDecQ = rx(#"^(?:what|which)\s+decisions?\s+(?:are\s+)?(?:still\s+)?(?:open|pending|undecided|unresolved)$|^(?:my\s+)?open decisions$"#)

    /// What became of a decision, the open ones and the calibration, in the words the docs give. The model has no tool for them.
    public static func isFixed(_ raw: String) -> Bool { let t = normalise(raw); return [resolved, calibQ, openDecQ].contains { g($0, t) != nil } }

    static func normalise(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,\t\n")).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"^(?:(?:hey |hi |ok |okay )?jarvis,? ?)+"#, with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"^(?:please |can you |could you )+"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        return t
    }

    public func route(_ raw: String) async -> RoutedReply? {
        let t = Self.normalise(raw)
        guard !t.isEmpty, t.count < 400 else { return nil }
        do { if let l = try handle(t, raw: raw) { return RoutedReply(lines: [l]) } }
        catch JournalError.noDecision(let q) { return RoutedReply(lines: ["I have no open decision about \"\(q)\"."]) }
        catch JournalError.manyDecisions(let m) { return RoutedReply(lines: ["Which decision: " + m.joined(separator: "; ") + "? Say it with more of the words."]) }
        catch JournalError.badConfidence { return RoutedReply(lines: ["Confidence should be between 1 and 99 percent."]) }
        catch JournalError.badAmount { return RoutedReply(lines: ["That amount does not look right."]) }
        catch { return RoutedReply(lines: ["The journal failed: \(error)."]) }
        return nil
    }

    /// "1,200" and "1,00,000" are grouped digits; "12,50" has a decimal comma.
    static func number(_ s: String) -> Double? {
        let decimal = s.range(of: #"^\d+,\d{1,2}$"#, options: .regularExpression) != nil
        return Double(s.replacingOccurrences(of: ",", with: decimal ? "." : ""))
    }
    static func currency(symbol: String?, word: String?) -> String {
        let s = (symbol ?? word ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        switch s { case "$", "usd", "dollars", "bucks": return "USD"; case "€", "eur", "euros": return "EUR"; case "£", "gbp", "pounds": return "GBP"
                   case "₹", "rs", "inr", "rupees": return "INR"; default: return "" }
    }
    func money(_ amount: Double, _ cur: String) -> String { (amount.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(amount)) : String(format: "%.2f", amount)) + (cur.isEmpty ? "" : " " + cur) }

    func handle(_ t: String, raw: String) throws -> String? {
        let n = now()
        if let g = Self.g(Self.note, t), let text = g[1] { _ = try store.addNote(text, now: n); return "Noted." }
        if let g = Self.g(Self.spent, t), let amt = g[2].flatMap(Self.number), let what = g[4] {
            if Self.holdsUnread(what) { return Self.unreadAmount }
            let cur = Self.currency(symbol: g[1], word: g[3])
            _ = try store.addExpense(amount: amt, currency: cur, what: what, now: n); return "Logged \(money(amt, cur)) on \(what)."
        }
        if let g = Self.g(Self.expenseCmd, t), let amt = g[2].flatMap(Self.number) {
            let cur = Self.currency(symbol: g[1], word: nil); let what = (g[3] ?? "").isEmpty ? "unspecified" : g[3]!
            if Self.holdsUnread(what) { return Self.unreadAmount }
            _ = try store.addExpense(amount: amt, currency: cur, what: what, now: n); return "Logged \(money(amt, cur)) on \(what)."
        }
        if Self.unreadExpense(t) { return Self.unreadAmount }
        for rx in [Self.decisionCmd, Self.decided] {
            if let g = Self.g(rx, t), let text = g[1] {
                let conf = g[2].flatMap { Int($0) }
                _ = try store.addDecision(text, confidence: conf, now: n)
                return "Decision recorded\(conf.map { " at \($0) percent" } ?? "")." + (conf == nil ? " Add how sure you are next time, and I can check your calibration." : "")
            }
        }
        if let g = Self.g(Self.resolved, t), let q = g[1], let verdict = g[2]?.lowercased() {
            let right = ["right", "good", "correct"].contains(verdict)
            let d = try store.resolve(matching: q, rightCall: right, now: n)
            let c = try store.calibration()
            return "Marked \"\(d.text)\" as a \(right ? "right" : "wrong") call." + (c.enough ? " \(calibrationLine(c))" : " \(c.resolved) of 5 resolved before I can say how calibrated you are.")
        }
        if Self.g(Self.calibQ, t) != nil { let c = try store.calibration(); return c.enough ? calibrationLine(c) : "Only \(c.resolved) resolved decision\(c.resolved == 1 ? "" : "s"). I need 5 before I say anything about your judgement." }
        if Self.g(Self.openDecQ, t) != nil {
            let d = try store.decisions(openOnly: true)
            return d.isEmpty ? "No open decisions." : "\(d.count) open: " + d.prefix(4).map { $0.text }.joined(separator: "; ") + "."
        }
        if let ask = SpendingAsk.parse(t, now: n, timeZone: tz) { 
            let line = try ask.answer(store, now: n, timeZone: tz)
            // "How much was the ticket?" may be about something in the world: only what is found is answered here.
            return ask.isGuess && line.hasPrefix("Nothing is logged") ? nil : line
        }
        if let g = Self.g(Self.notesQ, t) {
            // The exact phrase first, then by words: "about the office" finds "office opens in March". Words find no private note.
            let want = Set(TaskMatcher.tokens(g[1] ?? ""))
            var notes = try store.notes(matching: g[1], limit: 4)
            if !want.isEmpty, notes.count < 4 {
                let found = Set(notes.map(\.id))
                notes += try store.notes(limit: 500).lazy.filter { !found.contains($0.id) && want.isSubset(of: TaskMatcher.tokens($0.text)) && !self.isPrivate($0.text) }.prefix(4 - notes.count)
            }
            return notes.isEmpty ? "No notes\(g[1].map { " about \($0)" } ?? "")." : notes.map { $0.text }.joined(separator: "; ") + "."
        }
        return nil
    }

    func calibrationLine(_ c: Calibration) -> String {
        let hit = Double(c.hits) / Double(max(c.resolved, 1)) * 100
        var s = "\(c.hits) of \(c.resolved) decisions were right (\(Int(hit.rounded())) percent)."
        if let a = c.avgConfidence { let gap = a - hit; s += " You said you were \(Int(a.rounded())) percent sure on average" + (abs(gap) < 10 ? ": well calibrated." : gap > 0 ? ": overconfident." : ": underconfident.") }
        return s
    }

    public func weekLine(_ since: Date) -> String? {
        guard let c = try? store.weekCounts(since: since), c.notes + c.decisions + c.expenses > 0 else { return nil }
        let counted = [(c.notes, "note"), (c.decisions, "decision"), (c.expenses, "expense")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
        return counted.joined(separator: ", ") + " logged."
    }
}
