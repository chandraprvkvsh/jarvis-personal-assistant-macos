import Foundation
import JarvisCore
import JarvisCommands
import JarvisPlan
import JarvisScheduler

/// Does the steps of a plan through the code that does the same things one at a time.
struct PlanHands: PlanExecutor {
    let runtime: Runtime, log: LogRouter, words: String, commands: [any Command], host: (any CommandHost)?, trigger: CommandTrigger
    private static let changed = "it was changed since."

    func obstacle(_ a: PlanAction) async -> String? {
        let now = runtime.clock.now()
        func same(_ t: PlanTask) async -> Bool {
            guard let x = try? await runtime.store.task(id: t.id) else { return false }
            return x.status == .open && x.title == t.title && x.due == t.due
        }
        func late(_ d: Date?) -> Bool { d.map { $0 <= now } ?? false }
        switch a {
        case .addTask(_, let d, _, _): return late(d) ? "that time has passed." : nil
        case .moveTask(let t, let d, _): return await same(t) ? (late(d) ? "that time has passed." : nil) : Self.changed
        case .completeTask(let t): return await same(t) ? nil : Self.changed
        case .followUp(let p, _, let d, _): return await log.contacts().contains(p) ? (late(d) ? "that time has passed." : nil) : Self.changed
        case .command(let id, let w): return command(id, w) == nil ? "I cannot do that here." : nil
        case .note, .expense, .readList, .brief: return nil
        }
    }

    func run(_ s: ValidStep) async -> StepResult {
        switch s.action {
        case .addTask(let title, let due, let text, let by): return await task(.add(title: title, due: due, dueText: text, kind: by ? .by : .at), .added)
        case .moveTask(let t, let to, let text): return await task(.move(t.id, to: to, dueText: text), .rescheduled)
        case .completeTask(let t): return await task(.complete(t.id), .completed)
        case .note(let t): return await log.planned(.note(t), words: words)
        case .expense(let a, let c, let w, let day): return await log.planned(.expense(amount: a, currency: c, what: w), at: day, words: words)
        case .followUp(let p, let about, let due, let text): return await log.planned(.followUp(PersonRef(id: p.id, name: p.name), about: about, due: due, dueText: text), words: words)
        case .readList(let l): return StepResult(done: true, line: await list(l))
        case .brief:
            // The same words as "brief me" on its own. Nothing it says is read as a request.
            for r in runtime.routers { if let x = await r.route("brief me") { return StepResult(done: true, line: x.lines.joined(separator: " ")) } }
            return StepResult(done: false, line: "I could not put the day together.")
        case .command(let id, let w):
            guard let host, let c = command(id, w) else { return StepResult(done: false, line: "I cannot do that here.") }
            let r = await c.run(host)
            guard case .restore(let back)? = r.undo else { return StepResult(done: true, line: r.spoken) }
            let after = await settings(host)
            return StepResult(done: true, line: r.spoken) { guard await settings(host) == after else { return false }; _ = await back(host); return true }
        }
    }

    private func task(_ c: Pipeline.Planned, _ good: Outcome.Kind) async -> StepResult {
        let r = await runtime.pipeline.planned(c, words: words)
        for id in Reply(outcomes: [r.outcome], source: .fallback).clearedTaskIds { await runtime.sink.clear(taskId: id) }
        guard r.outcome.kind == good, let back = r.takeBack else { return StepResult(done: false, line: r.outcome.line) }
        return StepResult(done: true, line: r.outcome.line) {
            for id in back.created { await runtime.sink.clear(taskId: id) }
            return await runtime.pipeline.takeBack(back)
        }
    }

    /// The plan of the single command, if it is still that command and still one a plan may hold.
    private func command(_ id: String, _ words: String) -> CommandPlan? {
        guard host != nil, let e = Catalog.entry(id), Catalog.isPlannable(e), e.availability == .command, e.tier <= .L else { return nil }
        let t = CommandText.plain(words), c = commands.lazy.compactMap { $0.match(t, context: CommandContext(trigger: trigger)) }.first
        return c?.id == id ? c : nil
    }
    private func settings(_ h: any CommandHost) async -> String { "\(await h.speaksReplies())|\(await h.pace())|\(String(describing: await h.quietHours()))|\(await h.listensOnBattery())|\(await h.needsHeyFirst())" }

    private func list(_ l: PlanList) async -> String {
        let d = await runtime.daySummary(), tz = runtime.options.timeZone
        func say(_ i: DayItem) -> String { i.title + (i.due.map { ", \(Voice.describe($0, now: d.now, timeZone: tz))" } ?? "") }
        func lines(_ name: String, _ items: [DayItem], _ none: String) -> String {
            guard !items.isEmpty else { return none }
            return "\(name): " + items.prefix(3).map(say).joined(separator: "; ") + (items.count > 3 ? "; and \(items.count - 3) more." : ".")
        }
        switch l {
        case .overdue: return lines("Overdue", d.overdue, "Nothing is overdue.")
        case .today: return (d.overdue.isEmpty ? "" : lines("Overdue", d.overdue, "") + " ") + lines("Today", d.today, "Nothing more is due today.")
        case .later: return lines("Later", d.later, "Nothing is planned for later.")
        case .noTime: return lines("Without a date", d.noTime, "Everything has a date.")
        case .done: return d.doneToday.isEmpty ? "Nothing is done yet today." : "Done today: " + d.doneToday.prefix(3).map(\.title).joined(separator: "; ") + (d.doneToday.count > 3 ? "; and \(d.doneToday.count - 3) more." : ".")
        case .all:
            let parts = [("Overdue", d.overdue), ("Today", d.today), ("Later", d.later), ("Without a date", d.noTime)].filter { !$0.1.isEmpty }.map { lines($0.0, $0.1, "") }
            return parts.isEmpty ? "Your list is empty." : parts.joined(separator: " ")
        }
    }
}
