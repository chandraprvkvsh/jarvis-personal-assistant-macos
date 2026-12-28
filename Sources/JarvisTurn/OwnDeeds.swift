import Foundation
import JarvisCore
import JarvisScheduler
import JarvisSuite

final class OwnDeeds: UtteranceRouter, @unchecked Sendable {
    static let noYes = "I have no yes from you on record, so nothing was done on a yes.", private_ = "That was about something private, so I do not repeat it."
    static let unanswered = "To nothing. No question was open when you said yes, so nothing was changed."
    /// "Already": nothing is written in the turn that reports it, and `SuccessProof` asks for a write behind every other report.
    static let before = "The last change I already made: "
    static let none = "I have no record of changing anything on your list."
    private static let changes: Set<Outcome.Kind> = [.added, .completed, .snoozed, .rescheduled, .deleted, .undone, .prefSet, .remembered, .forgotten]

    private struct Approved { let question: String, line: String, isPrivate: Bool, at: Date, after: Int }
    private let runtime: Runtime, door: PlanDoor, lock = NSLock()
    private var approved: Approved?
    init(runtime: Runtime, door: PlanDoor) { self.runtime = runtime; self.door = door }
    /// A change that waited for a yes at the door has run. That is no turn of the runtime, so its history does not have it.
    func ran(_ question: String, _ line: String, isPrivate: Bool) { let a = Approved(question: question, line: line, isPrivate: isPrivate, at: runtime.clock.now(), after: runtime.turns); lock.withLock { approved = a } }

    private static let lead = #"^(?:(?:hey|ok|okay|so|and|but|wait|hmm|sorry|jarvis|tell me)[, ]+)*"#
    private static let yesTo = Rx(lead + #"what (?:did|have|was it) i (?:just |actually |even )*(?:sa(?:y|id) (?:yes|ok|okay|haan) to|agreed? to|approved?|confirm(?:ed)?)(?: just now| there)?$|^(?:maine|main ?ne) (?:abhi )?(?:kis(?: baat| cheez)?|kya) (?:ko|pe|par|ke liye) (?:haan|yes|ok)\b.*$"#)
    private static let whatDone = Rx(lead + #"what (?:did|have) you (?:just |actually )*(?:do|done|change[d]?|delete[d]?|remove[d]?|move[d]?|add(?:ed)?)(?: just now| there| for me)?$|^(?:tumne|aapne|tune) (?:abhi )?kya (?:kiya|badla|delete kiya|hataya)$"#)
    private static let did = Rx(lead + #"(?:did|have) you (?:just |already |really |actually )*(delete[d]?|remove[d]?|cancel(?:l?ed)?|move[d]?|reschedule[d]?|push(?:ed)?|change[d]?|add(?:ed)?|set)(?: (.+?))?(?: (?:yet|already|just now|now|then))?$"#)
    private static let itself = Rx(#"^(?:it|that|this|them|anything|something|that one|this one|the (?:reminder|task|timer|alarm))$"#)

    private static func kind(_ verb: String) -> Set<Outcome.Kind> {
        let v = verb.lowercased()
        return v.hasPrefix("del") || v.hasPrefix("rem") || v.hasPrefix("can") ? [.deleted] : v.hasPrefix("add") || v.hasPrefix("set") ? [.added] : [.rescheduled, .snoozed]
    }
    private static func isYes(_ e: ReplyEvent, _ zone: TimeZone) -> Bool { FallbackParser(resolver: TimeResolver(timeZone: zone)).parse(e.utterance, now: e.at).first?.op == .confirm }
    private static func short(_ line: String) -> String { Rx(#" (?:Say|You can say) "undo".*$"#).removing(from: line) }
    private func lines(_ e: ReplyEvent, _ kinds: Set<Outcome.Kind> = OwnDeeds.changes) -> String? {
        let l = e.reply.outcomes.filter { kinds.contains($0.kind) }.map { Self.short($0.line) }; return l.isEmpty ? nil : l.joined(separator: " ")
    }
    /// The newest change on record.
    private func newest(_ kinds: Set<Outcome.Kind> = OwnDeeds.changes) -> (line: String, isPrivate: Bool)? {
        let e = runtime.replyHistory().last { lines($0, kinds) != nil }, a = lock.withLock { approved }
        if let a, kinds == Self.changes || kinds == [.deleted], a.at >= e?.at ?? .distantPast { return (Self.short(a.line), a.isPrivate) }
        return e.map { (lines($0, kinds) ?? "", $0.reply.privateInput) }
    }

    func route(_ raw: String) async -> RoutedReply? {
        let t = SpokenForms.plain(raw).text.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        let yes = Self.yesTo.matches(t), what = Self.whatDone.matches(t), g = Self.did.groups(t)
        guard yes || what || g != nil else { return nil }
        let state = await door.state()
        guard TurnChannel.current == .typed || state.locked != true else { return nil }
        if yes { return answer(lastYes()) }
        if what { return answer(newest().map { $0.isPrivate ? Self.private_ : Self.before + $0.line } ?? Self.none) }
        guard let g, let verb = g[1] else { return nil }
        let kinds = Self.kind(verb), name = g[2] ?? "it", word = kinds == [.deleted] ? "deleted" : kinds == [.added] ? "added" : "moved"
        let last = newest().map { $0.isPrivate ? Self.private_ : Self.before + $0.line } ?? Self.none
        if Self.itself.matches(name) {
            // "It" is what was talked about last. Only the newest change can be that, and only when nothing was asked in between.
            if let e = runtime.replyHistory().last, !e.reply.privateInput, let l = lines(e, kinds) { return answer("Yes, already done: " + l) }
            return answer("No, not just now. " + last)
        }
        // A name: the list itself says whether it is still there.
        let want = Set(TaskMatcher.tokens(name)); guard !want.isEmpty, let open = try? await runtime.store.openTasks() else { return nil }
        if let e = runtime.replyHistory().last(where: { e in !e.reply.privateInput && e.reply.outcomes.contains { o in kinds.contains(o.kind) && o.task.map { !want.isDisjoint(with: TaskMatcher.tokens($0.title)) } == true } }), let l = lines(e, kinds) {
            // Taken back since, it is on the list again.
            let title = e.reply.outcomes.first { kinds.contains($0.kind) && $0.task.map { !want.isDisjoint(with: TaskMatcher.tokens($0.title)) } == true }?.task?.title
            if (kinds == [.deleted]) != open.contains(where: { $0.title == title }) { return answer("Yes, already done: " + l) }
        }
        let there = open.filter { want.isSubset(of: TaskMatcher.tokens($0.title)) }
        guard let task = there.first, there.count == 1, kinds != [.added] else { return kinds == [.added] ? nil : answer("I have no record that I \(word) \"\(name)\". " + last) }
        let due = task.due.map { ", " + Voice.describe($0, now: runtime.clock.now(), timeZone: runtime.options.timeZone) } ?? ", without a time"
        return answer("No. \"\(task.title)\" is on your list\(due), and I have no record that I \(word) it.")
    }
    /// For whatever else would report a change.
    static func last(_ runtime: Runtime) -> String { TurnWiring.deeds(on: runtime)?.newest().map { $0.isPrivate ? private_ : before + $0.line } ?? none }
    /// Marked private only when it names something private: "undo" behind a private answer refuses to touch the list.
    private func answer(_ s: String) -> RoutedReply { RoutedReply(lines: [s], privateInput: s == Self.private_ || !(runtime.mayRead?(s) ?? false)) }

    private func lastYes() -> String {
        let all = runtime.replyHistory(), zone = runtime.options.timeZone, i = all.lastIndex { Self.isYes($0, zone) }
        if let a = lock.withLock({ approved }), a.at >= i.map({ all[$0].at }) ?? .distantPast { return a.isPrivate ? Self.private_ : "To this: \"\(a.question)\" It is already done: \(Self.short(a.line))" }
        guard let i else { return Self.noYes }
        let e = all[i], said = e.reply.answerLines.joined(separator: " ")
        if said.hasPrefix(Pipeline.confirmWhat) { return Self.unanswered }
        guard !e.reply.privateInput, i > 0, !all[i - 1].reply.privateInput else { return Self.private_ }
        guard let q = all[i - 1].reply.lines.last, q.hasSuffix("?") else { return Self.unanswered }
        return "To this: \"\(q)\" " + (lines(e).map { "It is already done: " + $0 } ?? "What came of it: " + Self.short(said))
    }
}

extension TurnWiring {
    static func deeds(on runtime: Runtime) -> OwnDeeds? { runtime.routers.lazy.compactMap { $0 as? OwnDeeds }.first }
}
