import Foundation
import JarvisCore

/// Every part of a sentence is done, or the user hears that it was not. Whoever answered may know only one kind of request and drop the rest
/// without a word; this looks at the finished answer. Rules only, and it changes nothing.
enum LeftOut {
    private static let done: Set<Outcome.Kind> = [.added, .duplicate, .completed, .snoozed, .rescheduled, .deleted, .needsApproval, .remembered, .undone, .forgotten]
    private static let wrote = Rx(#"^(?:noted: |logged |decision recorded|saved: |added )"#)
    /// It already says that something is open, or a longer way of doing several things has answered.
    private static let said = Rx(#"\b(?:not done|did not do|other part|left out|leave out|vitalis|health entry|nothing was|nothing is set|on its own|waits? for your)\b|^(?:not )?done: "#)
    private static let tells = Rx(#"\b(?:paid|spent|log|logged|finished|completed|done|bought)\b|\bin(?:to)? (?:the |my )?notes?\b"#)
    /// An order about something Jarvis keeps. A note, a fact or a reminder that only repeats its words has not done it.
    private static let alters = Rx(#"^(?:(?:and|then|also|please|plus) )*(?:delete|remove|cancel|drop|clear|move|push|delay|shift|postpone|reschedule|mark|tick|rename)\b.*\b(?:reminders?|tasks?|notes?|alarms?|timers?)\b"#)
    private static let reminds = Rx(#"^(?:(?:and|then|also|please|plus) )*remind me\b(?! of\b)"#)
    static func unnamed(_ i: Int, of n: Int) -> String { "The \(i == 0 ? "first" : i == n - 1 ? "last" : "middle") part of that is not done. Please say it again on its own." }
    static func line(_ part: String) -> String { "This part is not done: \"\(part)\". Please say it again on its own." }

    /// `mayQuote`: the sentence may be repeated; otherwise its words stay out of the answer.
    static func check(_ raw: String, _ reply: Reply, previews: [String], mayQuote: Bool) -> String? {
        let lines = reply.lines
        guard !reply.privateInput, !lines.contains(where: said.matches) else { return nil }
        let changes = reply.outcomes.filter { done.contains($0.kind) || wrote.matches($0.line) }.reduce(0) { $0 + 1 + $1.others.count } + previews.count
        let parts = Asked.requests(in: TakenBack.times(in: raw))
        guard changes > 0, changes < parts.count else { return nil }
        func stems(besides echo: (Outcome) -> Bool) -> Set<String> {
            let echoes = Set(reply.outcomes.filter(echo).map(\.line))
            return OwnerWords.stems((lines.filter { !echoes.contains($0) } + previews + reply.outcomes.filter { !echo($0) }.compactMap { $0.task?.title }).joined(separator: " "))
        }
        func kept(_ o: Outcome) -> Bool { o.kind == .remembered || wrote.matches(o.line) && !o.line.hasPrefix("Added \"") }        // Added "...": a reminder
        let have = stems { _ in false }, unkept = stems(besides: kept), old = stems { kept($0) || $0.kind == .added }
        let open = parts.indices.filter { i in let p = parts[i]
            let own = OwnerWords.stems(Asked.content(p))
            return !own.isEmpty && own.isDisjoint(with: alters.matches(p) ? old : reminds.matches(p) ? unkept : have) && (Asked.plainly(p) || Asked.toKeep(p) || tells.matches(p))
        }
        guard let i = open.first else { return nil }
        if open.count > 1 { return mayQuote ? "These parts are not done: " + open.map { "\"\(parts[$0])\"" }.joined(separator: ", ") + ". Please say them again, one at a time." : "\(open.count) parts of that are not done. Please say them again, one at a time." }
        return mayQuote ? line(parts[i]) : unnamed(i, of: parts.count)
    }
}
