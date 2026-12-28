import Foundation
import JarvisCore
import JarvisScheduler
import JarvisSuite

struct Reader: UtteranceRouter {
    let lead: BrainRouter
    /// Fixed phrases, no model.
    let fixed: [@Sendable (String) async -> RoutedReply?]

    func route(_ raw: String) async -> RoutedReply? {
        guard await lead.canRead(raw) else { return nil }
        for f in fixed { if let r = await f(raw) { return r } }
        return await lead.route(raw)
    }
}

/// "Undo" while something waits for a yes takes back the question. Before this, the question stayed open and a later "yes" still did it.
final class WaitingUndo: UtteranceRouter, @unchecked Sendable {
    private let runtime: Runtime, lead: BrainRouter, plans: PlanRouter, lock = NSLock()
    private var answered: Date?, drop: (@Sendable () -> Void)?
    init(runtime: Runtime, lead: BrainRouter, plans: PlanRouter) { self.runtime = runtime; self.lead = lead; self.plans = plans }
    /// The door ran the change its last reply asked about. "Undo" now means that change.
    func approved() { let at = runtime.replyHistory().last?.at; lock.withLock { answered = at } }
    /// How the door forgets the changes it holds for a yes.
    func onUndo(_ f: @escaping @Sendable () -> Void) { lock.withLock { drop = f } }

    func route(_ raw: String) async -> RoutedReply? {
        guard raw == SafeWords.undo, let last = runtime.replyHistory().last, runtime.clock.now().timeIntervalSince(last.at) < PlanRouter.window, lock.withLock({ answered != last.at }) else { return nil }
        // The life log ends its own open question, and what it proposed with it.
        let held = lead.dropHeld(), plan = plans.dropQuestion(), desk = lead.talk.dropQuestion()
        let asked = last.reply.outcomes.last?.kind == .askWhich || last.reply.outcomes.last?.kind == .needsApproval || last.reply.lines.last.map { $0.hasSuffix("?") && !$0.hasPrefix(Pipeline.confirmWhat) } == true
        guard held || plan || desk || asked, !last.reply.privateInput else { return nil }
        await runtime.pipeline.dropQuestion(); lock.withLock { drop }?()
        // A part of that sentence was done already: "undo" takes that back too.
        if lead.takePartlyDone() { return nil }
        return RoutedReply(lines: [DialogueDesk.gone])
    }
}
