import Foundation

/// "What's next?" is one thing: the next one ahead, and how many are late.
public enum NextUp {
    /// Only the bare question. "What's next week" and "what's next after that" ask for something else.
    public static func asks(_ words: String) -> Bool {
        words.range(of: #"^(?:(?:ok|okay|so|and|hey|jarvis)[,. ]+)*what(?:['\u{2019}]s| is) next(?: for me| on my (?:list|plate|agenda))?[?.! ]*$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    /// The next one ahead; with nothing ahead the one that is late the longest. nil when nothing is open.
    public static func pick(_ open: [TaskItem], now: Date, zone: TimeZone) -> (task: TaskItem, line: String)? {
        let inOrder = open.sorted { ($0.effectiveDue ?? .distantFuture, $0.createdAt) < ($1.effectiveDue ?? .distantFuture, $1.createdAt) }
        func late(_ t: TaskItem) -> Bool { t.effectiveDue.map { $0 < now } ?? false }
        guard let t = inOrder.first(where: { $0.effectiveDue.map { $0 >= now } ?? false }) ?? inOrder.first else { return nil }
        let overdue = inOrder.filter(late).count
        return (t, "Next: " + t.title + (t.effectiveDue.map { ", " + Voice.describe($0, now: now, timeZone: zone) } ?? "") + "." + (overdue > 0 ? " \(overdue) overdue." : ""))
    }
}
