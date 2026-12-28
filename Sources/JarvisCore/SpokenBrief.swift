import Foundation

/// What is read out of a reply about many things: that it was done and how to take it back, or how many there are and the first names. The screen
/// always has the whole reply. A single thing is named as ever.
public enum SpokenBrief {
    /// So many names are read out before a yes; behind them their number is.
    static let mostNames = 4, namesOfMany = 3

    public static func deleted(_ n: Int) -> String { "Deleted \(n) tasks. Say undo to restore." }

    /// The names for a question about all of them, or nil when they are few enough to read them all. The question always says how many there are.
    public static func names(_ t: [TaskItem]) -> String? {
        guard t.count > mostNames else { return nil }
        return t.prefix(namesOfMany).map { "\"\($0.title)\"" }.joined(separator: ", ") + " and \(t.count - namesOfMany) more on screen"
    }

    /// One sentence for changes of one kind that follow each other. nil: they are said one by one.
    static func many(_ kind: Outcome.Kind, _ n: Int) -> String? {
        switch kind {
        case .deleted where n > 1: return deleted(n)
        case .completed where n > 2: return "Marked \(n) tasks as done. Say undo to take it back."
        case .rescheduled where n > 2, .snoozed where n > 2: return "Moved \(n) tasks. The new times are on screen."
        default: return nil
        }
    }

    static func aloud(_ all: [Outcome]) -> [String] {
        var out: [String] = [], rest = all[...]
        while let first = rest.first {
            // Only plain changes of one task each. Whatever failed has another kind and is said in full.
            let run = rest.prefix { $0.kind == first.kind && $0.brief == nil && $0.others.isEmpty && $0.task != nil }
            if let line = many(first.kind, run.count) { out.append(line); rest = rest.dropFirst(run.count) } else { out.append(first.brief ?? first.line); rest = rest.dropFirst() }
        }
        return out
    }
}

public extension Reply {
    /// What is read out. `lines` is what is shown.
    var aloud: [String] { SpokenBrief.aloud(outcomes) }
}
