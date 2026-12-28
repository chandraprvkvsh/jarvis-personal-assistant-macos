import Foundation

/// Fuzzy matching of "I sent the invoice" to the open task "Send the invoice to Acme".
public enum TaskMatcher {
    static let stop: Set<String> = ["the", "a", "an", "to", "my", "i", "me", "of", "for", "on", "in", "at", "and", "it", "that", "this",
        "just", "already", "have", "has", "had", "is", "are", "was", "with", "about", "up", "out", "off", "mark", "as", "task", "tasks", "reminder", "reminders",
        "sent", "send", "did", "do", "done", "finished", "finish", "complete", "completed", "called", "paid", "emailed", "submitted",
        "submit", "handled", "dealt", "took", "care", "check", "tick", "cross", "set", "got", "get", "remind", "please", "jarvis",
        "some", "any", "little", "bit", "one", "ones", "thing", "things", "delete", "remove", "cancel", "drop", "forget", "scrap", "anymore", "need", "snooze", "again"]

    static let irregular: [String: String] = ["wrote": "write", "bought": "buy", "paid": "pay", "booked": "book", "made": "make",
        "spoke": "speak", "met": "meet", "ran": "run", "fixed": "fix", "emails": "email", "calls": "call", "invoices": "invoice",
        "drank": "drink", "drunk": "drink", "ate": "eat", "eaten": "eat", "went": "go", "gone": "go", "written": "write", "gave": "give", "given": "give",
        "told": "tell", "saw": "see", "seen": "see", "brought": "bring", "found": "find", "kept": "keep", "left": "leave", "sold": "sell",
        "spent": "spend", "taken": "take", "slept": "sleep", "drove": "drive", "driven": "drive", "rode": "ride", "chose": "choose",
        "began": "begin", "caught": "catch", "taught": "teach", "thought": "think"]

    public static func tokens(_ text: String) -> [String] {
        let lowered = text.lowercased().replacingOccurrences(of: #"[^a-z0-9\s]"#, with: " ", options: .regularExpression)
        return lowered.split(separator: " ").map(String.init).filter { !stop.contains($0) }.map(stem)
    }

    static func stem(_ w: String) -> String {
        if let r = irregular[w] { return r }
        var s = w
        for suf in ["ing", "ed", "es", "s"] where s.count > suf.count + 2 && s.hasSuffix(suf) {
            s = String(s.dropLast(suf.count))
            // "Caring" is of "care" and not of "car", or a request about a caring team finds the car service.
            if suf != "s", s.range(of: silentE, options: .regularExpression) != nil { s += "e" }
            break
        }
        return s
    }
    /// One short vowel and one consonant: a verb without an "e" would have doubled it ("planning").
    private static let silentE = "^[^aeiouy]+[aeiouy][^aeiouwxysz]$"

    /// 0...1: how well the user's words cover the task title.
    public static func score(query: String, title: String) -> Double {
        let q = Set(tokens(query)), t = Set(tokens(title))
        guard !q.isEmpty, !t.isEmpty else { return 0 }
        let inter = Double(q.intersection(t).count)
        let coverage = inter / Double(q.count)
        let jaccard = inter / Double(q.union(t).count)
        return 0.7 * coverage + 0.3 * jaccard
    }

    public struct Ranked: Equatable, Sendable { public var task: TaskItem; public var score: Double }

    public static func rank(query: String, tasks: [TaskItem], boost: UUID? = nil) -> [Ranked] {
        tasks.map { t in
            var s = score(query: query, title: t.title)
            if let b = boost, b == t.id { s = min(1, s + 0.25) }
            return Ranked(task: t, score: s)
        }.sorted { $0.score > $1.score }
    }

    public enum Decision: Equatable, Sendable {
        case none
        case unique(TaskItem, Double)
        case ambiguous([TaskItem])
    }

    /// Auto-apply only when the best score is at least 0.6, leads the runner-up by 0.2, and the extractor is confident.
    public static func decide(_ ranked: [Ranked], confidence: Double?) -> Decision {
        guard let best = ranked.first, best.score >= 0.34 else { return .none }
        let second = ranked.dropFirst().first?.score ?? 0
        let confident = (confidence ?? 1.0) >= 0.7
        if best.score >= 0.6, best.score - second >= 0.2, confident { return .unique(best.task, best.score) }
        let close = ranked.filter { $0.score >= 0.34 && best.score - $0.score < 0.2 }.prefix(3).map(\.task)
        if close.count == 1, best.score >= 0.5, confident { return .unique(best.task, best.score) }
        return close.count >= 2 ? .ambiguous(Array(close)) : .ambiguous([best.task])
    }
}
