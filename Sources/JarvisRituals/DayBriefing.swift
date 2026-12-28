import Foundation
import JarvisCore

extension DaySummary {
    /// The day in two or three sentences: how much is open, what is late, what comes next. All words from code; no model.
    /// A title about health or a person close to the user is not read out.
    public func briefing(timeZone: TimeZone) -> String {
        func name(_ i: DayItem) -> String { let t = DigestComposer.title(i.title, speakPrivate: false); return t == DigestComposer.privateTitle ? t : "\"\(t)\"" }
        var parts = [spokenLine]
        if let first = overdue.first { parts.append((overdue.count == 1 ? "Late: " : "Longest late: ") + name(first) + ".") }
        if let next = today.first, let due = next.due { parts.append("Next: " + name(next) + ", " + Voice.describe(due, now: now, timeZone: timeZone) + ".") }
        else if overdue.isEmpty, openCount > 0 { parts.append("Nothing else is timed for today.") }
        return parts.joined(separator: " ")
    }
}
