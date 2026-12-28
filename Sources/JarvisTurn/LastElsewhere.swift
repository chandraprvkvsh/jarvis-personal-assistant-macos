import Foundation
import JarvisCore
import JarvisScheduler
import JarvisSuite

/// "Undo" means the newest change, wherever it was made. Reminders, notes, settings and the life log keep their own way back; this remembers a
/// change in another place (Wellbeing, Momentum, Vitalis, a deleted log entry), so that "undo" after it never reaches something older instead.
final class LastElsewhere: UtteranceRouter, @unchecked Sendable {
    static let vitalis = "The last thing went to Vitalis, so drop it there. I changed nothing."
    static let momentum = "Momentum has kept that and I cannot take it back from here, so change it there. I changed nothing."
    static let deleted = "A deleted log entry cannot be brought back. Say it again to log it. I changed nothing."

    private struct Last { let at: Date, mark: WriteMark, back: @Sendable () async -> String }
    private let runtime: Runtime, lock = NSLock()
    private var last: Last?
    init(runtime: Runtime) { self.runtime = runtime }

    /// The files of the modules. The tasks' own file is written by the scheduler too, so for tasks the replies are asked.
    static func files(_ rt: Runtime) -> WriteMark { WriteMark(dataDir: rt.options.dataDir, of: ["crm.sqlite", "journal.sqlite", "rituals.sqlite"]) }
    static func changed(_ rt: Runtime, since d: Date) -> Bool {
        rt.replyHistory().contains { e in e.at >= d && !e.reply.privateInput && e.reply.outcomes.contains { [.added, .completed, .rescheduled, .deleted, .snoozed].contains($0.kind) } }
    }

    func note(_ back: @escaping @Sendable () async -> String) {
        let l = Last(at: runtime.clock.now(), mark: Self.files(runtime), back: back)
        TurnWiring.lifelog(on: runtime)?.othersActed()
        TurnWiring.dialogue(on: runtime)?.dialogue.othersActed()
        lock.withLock { last = l }
    }
    func clear() { lock.withLock { last = nil } }
    /// After every turn at every door: words that only Vitalis got are the newest thing that happened.
    func noteReply(_ r: Reply) {
        guard r.lines.contains(SuiteRouter.handedOver) || r.lines.contains(SuiteRouter.partHanded) && !r.outcomes.contains(where: { $0.task != nil }) else { return }
        note { Self.vitalis }
    }

    func route(_ raw: String) async -> RoutedReply? {
        guard LifelogCues.undoes.matches(SpokenForms.plain(raw).text), let l = lock.withLock({ last }) else { return nil }
        guard runtime.clock.now().timeIntervalSince(l.at) < 600, l.mark == Self.files(runtime), !Self.changed(runtime, since: l.at) else { clear(); return nil }
        return RoutedReply(lines: [await l.back()], privateInput: true)
    }
}
