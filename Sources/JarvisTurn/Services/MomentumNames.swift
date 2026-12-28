import Foundation
import JarvisCore
import JarvisScheduler
import JarvisServices
import JarvisSuite

/// "Push the workshop outline to Monday", when that is a task in Momentum. Momentum lets Jarvis read its tasks and not change them, so the user
/// hears where it is, and the reminder that shares a word with it stays as it is.
extension ServicesRouter {
    static let onlyReminders = "Momentum is not running, so I can only look in your reminders."

    /// nil: it is no order about one named thing, a reminder has all of that name, or Momentum does not have it either.
    func inMomentum(_ raw: String, _ services: any PersonalServices) async -> RoutedReply? {
        let now = runtime.clock.now(), zone = runtime.options.timeZone
        guard raw.count <= 300, allowed, !Self.medical(raw), let order = Self.order(raw, now: now, zone: zone) else { return nil }
        let named = CalledBy(order.name, ops: [order.op], now: now, zone: zone, isName: true)
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true, let open = try? await runtime.store.openTasks(), !open.contains(where: named.covers) else { return nil }
        guard let m = await Self.within(2, { try await services.dayMomentum() }) else {
            _ = onDown(.momentum)
            // No reminder comes near it. The model, asked to move what is not there, set a new one.
            if open.allSatisfy({ named.stranger(to: $0) != nil }) { return RoutedReply(lines: [Self.onlyReminders, named.notThere(order.name, open, done: "changed")], privateInput: true) }
            await tellDown(Self.onlyReminders)
            return nil
        }
        let words = WorkWords(m: m, now: now, zone: zone)
        let hits = m.allOpen.filter { named.covers(TaskItem(title: $0.title, due: nil, createdAt: now)) }
        guard let first = hits.first else { return nil }
        let act = order.op == .complete ? "tick it off" : order.op == .delete ? "delete it" : "move it"
        func quoted(_ t: MomentumDay.Open) -> String { ["\"\(t.title)\"", words.when(t.due)].filter { !$0.isEmpty }.joined(separator: ", ") }
        let line = hits.count == 1 ? "\(quoted(first))\(words.when(first.due).isEmpty ? "" : ",") is in Momentum, and I cannot \(act) from here. Please do it there."
            : "Momentum has \(hits.count) that fit: \(WorkWords.some(hits.map(quoted))). I cannot change tasks there from here."
        return RoutedReply(lines: [line, "Nothing was changed."], privateInput: true)
    }

    /// One order about one thing with a name. Several at once, "it" and "the second one" are for others.
    static func order(_ raw: String, now: Date, zone: TimeZone) -> (op: IntentOp, name: String)? {
        let all = FallbackParser(resolver: TimeResolver(timeZone: zone)).parse(raw, now: now)
        guard all.count == 1, let i = all.first, [.complete, .delete, .reschedule, .snooze].contains(i.op), let name = i.targetQuote,
              points.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) == nil, !TaskMatcher.tokens(name).isEmpty else { return nil }
        return (i.op, name)
    }
    private static let points = try! NSRegularExpression(pattern: #"^(?:it|that|this|them|those|these|both|all|everything)\b|\b(?:first|second|third|fourth|fifth|last|other|others|overdue|rest|next|every|all) (?:ones?|tasks?|reminders?|things?)\b|\b(?:timers?|alarms?)\b"#, options: [.caseInsensitive])
}
