import Foundation
import JarvisCore

public struct SuccessProof: Sendable {
    public static let failed = "That did not go through: I looked, and nothing was changed. Please say it again."
    private let dir: String, before: WriteMark
    public init(dataDir: String) { dir = dataDir; before = Self.mark(dataDir) }
    private static func mark(_ dir: String) -> WriteMark { WriteMark(dataDir: dir, of: WriteMark.all(in: dir)) }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let claim = rx(#"^(?:okay[,.] |done[,.] |all right[,.] )?(?:(?:added|logged|saved|deleted|removed|moved|changed|noted|marked|renamed|cancell?ed|forgotten|decision recorded)\b(?! (?:today|yesterday|this|last|so far)\b)|done:)|\b(?:moved to|is set for|(?:is|are) (?:gone|deleted|removed|saved|logged))\b"#)
    private static let no = rx(#"\b(?:not|no|nothing|never|already|if|vitalis|wellbeing|momentum)\b|\?\s*$"#)
    /// Titles are the user's words and claim nothing.
    static func claims(_ line: String) -> Bool {
        let t = line.replacingOccurrences(of: #""[^"]*""#, with: "it", options: .regularExpression)
            .replacingOccurrences(of: #"\byou(?:['’]ve| have| had| just| recently| already)* (?:moved|changed|added|saved|removed|cancell?ed)\b"#, with: "you did", options: [.regularExpression, .caseInsensitive]), all = NSRange(t.startIndex..., in: t)
        return claim.firstMatch(in: t, range: all) != nil && no.firstMatch(in: t, range: all) == nil
    }

    public func check(_ line: String) -> String { Self.claims(line) && Self.mark(dir) == before ? Self.failed : line }

    /// "The call with Vikram is set for 3:30 PM" is true without a write when the list has it at that time.
    private static func isOnTheList(_ line: String, _ store: any TaskStore, _ zone: TimeZone, _ now: Date) async -> Bool {
        let rest = line.replacingOccurrences(of: #"\bis set for\b"#, with: "is at", options: [.regularExpression, .caseInsensitive])
        guard rest != line, !claims(rest), let open = try? await store.openTasks() else { return false }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone
        let said = Set(TaskMatcher.tokens(line)), l = line.lowercased()
        return open.contains { t in
            guard let d = t.due, !said.isDisjoint(with: TaskMatcher.tokens(t.title)) else { return false }
            // A day in the line has to be its day.
            var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
            f.dateFormat = "EEEE"; let name = f.string(from: d).lowercased(), days = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"].filter(l.contains)
            guard days.allSatisfy({ $0 == name }), !l.contains("tomorrow") || cal.isDate(d, inSameDayAs: cal.date(byAdding: .day, value: 1, to: now) ?? now), !l.contains("today") && !l.contains("tonight") || cal.isDate(d, inSameDayAs: now) else { return false }
            return ["h:mm a", "h a"].contains { f.dateFormat = $0; return l.range(of: "\\b" + f.string(from: d).lowercased() + "\\b", options: .regularExpression) != nil }
        }
    }

    public func check(_ reply: Reply, in store: any TaskStore, zone: TimeZone = .current, now: Date = Date()) async -> Reply {
        var out = reply
        let quiet = Self.mark(dir) == before
        for (i, o) in reply.outcomes.enumerated() {
            var wrong = false
            // Of two changes of one reminder in a turn, the last one is what the store shows.
            if let t = o.task, [.added, .completed, .rescheduled, .deleted].contains(o.kind), !reply.outcomes.dropFirst(i + 1).contains(where: { $0.task?.id == t.id }) {
                // A store that cannot be read is no proof of either.
                if let read = try? await store.task(id: t.id) { wrong = read.status != t.status || o.kind != .deleted && !Self.same(read.due, t.due) } else { wrong = quiet }
            } else if o.kind == .chat || o.kind == .undone { wrong = quiet && Self.claims(o.line); if wrong, await Self.isOnTheList(o.line, store, zone, now) { wrong = false } }
            if wrong { out.outcomes[i] = Outcome(kind: .refused, line: Self.failed) }
        }
        return out
    }
    /// The database keeps a time to the millisecond.
    private static func same(_ a: Date?, _ b: Date?) -> Bool { a == nil && b == nil || a.flatMap { x in b.map { abs(x.timeIntervalSince($0)) < 1 } } ?? false }
}
