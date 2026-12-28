import Foundation
import CryptoKit
import JarvisCore
import JarvisCrm
import JarvisScheduler
import JarvisAdvisor

/// Runs the changes the user asks for while talking about advice, through the same pipeline and stores as any other request.
public struct AdviceActions: Sendable {
    let runtime: Runtime
    public init(runtime: Runtime) { self.runtime = runtime }

    /// What happened, in code-built words, then whatever the advisor adds ("Next is ..."). Approval is the caller's job.
    func run(_ action: AdviceAction, words: String, advisor: Advising) async -> AdviceAnswer {
        let (line, ok) = await perform(action, words: words)
        let done = AdviceAnswer(kind: .rulesOnly, spoken: [line], screen: line)
        guard let more = await advisor.afterAction(action, succeeded: ok) else { return done }
        return done.followed(by: more)
    }

    private func perform(_ action: AdviceAction, words: String) async -> (String, Bool) {
        let change: TaskChange
        switch action {
        case .completeTask(let id, _): change = .complete(id)
        case .rescheduleTask(let id, _, let to): change = .reschedule(id, to: to)
        case .rescheduleTasksByOneDay(let ids): change = .postponeOneDay(ids)
        case .deleteTask(let id, _): change = .delete(id)
        case .createTask(let title, let due): change = .create(title: title, due: due)
        case .logContact(let id, let name): return logContact(id, name)
        }
        let r = await runtime.pipeline.run(change, words: words)
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        TurnReport.current?.keepBrief(of: r)
        let changed: Set<Outcome.Kind> = [.completed, .rescheduled, .deleted, .added]
        return (r.lines.joined(separator: " "), !r.outcomes.isEmpty && r.outcomes.allSatisfy { changed.contains($0.kind) })
    }

    private func logContact(_ id: String, _ name: String) -> (String, Bool) {
        let path = (runtime.options.dataDir as NSString).appendingPathComponent("crm.sqlite")
        guard FileManager.default.fileExists(atPath: path), let store = try? CrmStore(path: path), let c = try? store.contacts().first(where: { $0.id == id }),
              (try? store.log(kind: "contact", with: c, at: runtime.clock.now())) != nil else { return ("I could not log that. Nothing was changed.", false) }
        return ("Logged that you were in touch with \(c.name).", true)
    }
}

extension AdviceAnswer {
    /// This answer, then `next`. Either part being private or model-written marks the whole.
    func followed(by next: AdviceAnswer) -> AdviceAnswer {
        var a = self
        a.spoken += next.spoken
        a.screen = [screen, next.screen].filter { !$0.isEmpty }.joined(separator: "\n")
        a.citations += next.citations; a.uses += next.uses; a.replayLines += next.replayLines; a.flags += next.flags
        a.modelCalls += next.modelCalls; a.isPrivate = isPrivate || next.isPrivate
        if next.kind == .model { a.kind = .model }
        return a
    }
}

extension AdviceAction {
    /// The policy name for a deletion asked for by voice that only moves something to the trash: like ticking it off, it can be taken back,
    /// so a yes after the read-back is enough (class A). Never use it for anything that destroys.
    static let recoverable = "crm_hub.complete_task"
    /// The name the approval policy knows. A name it does not list (delete) can be approved on screen only.
    var tool: String {
        switch self {
        case .completeTask: return "momentum.mark_done"
        case .rescheduleTask, .rescheduleTasksByOneDay: return "momentum.snooze_reminder"
        case .deleteTask: return "momentum.delete_task"
        case .createTask: return "momentum.add_task"
        case .logContact: return "crm_hub.log_interaction"
        }
    }
    var preview: String {
        switch self {
        case .completeTask(_, let t): return "mark \"\(t)\" done"
        case .rescheduleTask(_, let t, _): return "move \"\(t)\""
        case .rescheduleTasksByOneDay(let ids): return "move \(ids.count) task\(ids.count == 1 ? "" : "s") by one day"
        case .deleteTask(_, let t): return "delete \"\(t)\""
        case .createTask(let t, _): return "add \"\(t)\""
        case .logContact(_, let n): return "log contact with \(n)"
        }
    }
    /// Binds an approval to exactly this change.
    var digest: String {
        let parts: [String]
        switch self {
        case .completeTask(let id, let t): parts = ["complete", id.uuidString, t]
        case .rescheduleTask(let id, let t, let to): parts = ["move", id.uuidString, t, String(to.timeIntervalSince1970)]
        case .rescheduleTasksByOneDay(let ids): parts = ["postpone"] + ids.map(\.uuidString)
        case .deleteTask(let id, let t): parts = ["delete", id.uuidString, t]
        case .createTask(let t, let due): parts = ["create", t, due.map { String($0.timeIntervalSince1970) } ?? ""]
        case .logContact(let id, let n): parts = ["log", id, n]
        }
        return Self.digest(parts)
    }
    static func digest(_ parts: [String]) -> String {
        SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
