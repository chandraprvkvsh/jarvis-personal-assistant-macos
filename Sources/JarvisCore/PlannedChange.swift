import Foundation

/// One change that several requests in one sentence led to, and how to take exactly that change back later.
public struct PlannedChange: Sendable {
    public var outcome: Outcome
    public var takeBack: TakeBack?
    public struct TakeBack: Sendable {
        let undo: Pipeline.Undo
        /// Reminders the change made; their notifications go with them.
        public var created: [UUID] { undo.deleteCreated }
    }
}

extension Pipeline {
    public enum Planned: Sendable {
        case add(title: String, due: Date?, dueText: String?, kind: DeadlineKind)
        case move(UUID, to: Date, dueText: String)
        case complete(UUID)
    }

    /// Like `run`, but the undo is handed out instead of being kept, so a later "undo" of a single change never finds half of a plan.
    public func planned(_ change: Planned, words: String) async -> PlannedChange {
        guard let prefs = try? await store.preferences() else { return PlannedChange(outcome: Self.unreadable.outcomes[0]) }
        let now = clock.now()
        undo = nil; pendings = [:]
        defer { undo = nil }
        func settled() -> PlannedChange { PlannedChange(outcome: Outcome(kind: .notFound, task: nil, line: "That one is already settled, \(prefs.userAddress).")) }
        do {
            let o: Outcome
            switch change {
            case .move(let id, let to, let text):
                guard let t = try await store.task(id: id), t.status == .open else { return settled() }
                o = try await move(t, to: to, dueText: text, now: now, prefs: prefs)
            case .complete(let id):
                guard let t = try await store.task(id: id), t.status == .open else { return settled() }
                o = try await doComplete(t, evidence: words, now: now, prefs: prefs)
            case .add(let title, let due, let text, let kind):
                if MemoryPolicy.statesSecret(title) { return PlannedChange(outcome: Outcome(kind: .refused, task: nil, line: MemoryPolicy.secretRefusal)) }
                if let d = due, d <= now { return PlannedChange(outcome: Outcome(kind: .clarify, task: nil, line: "That time is already behind us, \(prefs.userAddress).")) }
                if let same = try await store.openTasks().first(where: { t in
                    min(TaskMatcher.score(query: title, title: t.title), TaskMatcher.score(query: t.title, title: title)) >= 0.9 && (t.due == due || (t.due != nil && due != nil && abs(t.due!.timeIntervalSince(due!)) < 60))
                }) { return PlannedChange(outcome: Outcome(kind: .duplicate, task: same, line: "\"\(same.title)\" is already on the list.")) }
                let kind: DeadlineKind = due != nil && Self.rings(title, in: words) ? .alarm : kind
                let task = TaskItem(title: title, due: due, dueText: text, kind: kind, createdAt: now)
                try await store.commit([StoreChange(task: task, state: ReminderState(taskId: task.id, nextFireAt: firstFire(due: due, kind: kind, now: now, prefs: prefs)),
                                                    event: EventRecord(ts: now, kind: "created", taskId: task.id, payload: json(["title": title, "utterance": MemoryPolicy.forLog(words)])))])
                recordUndo(created: [task.id], now: now)
                o = Outcome(kind: .added, task: task, line: "Added \"\(title)\", \(due.map { Voice.describe($0, now: now, timeZone: tz) } ?? "no deadline").")
            }
            return PlannedChange(outcome: o, takeBack: undo.map { PlannedChange.TakeBack(undo: $0) })
        } catch { return PlannedChange(outcome: Outcome(kind: .refused, task: nil, line: "Something went wrong saving that, \(prefs.userAddress). Please try again.")) }
    }

    /// The caller has made sure that nothing changed since.
    public func takeBack(_ t: PlannedChange.TakeBack) async -> Bool {
        guard let prefs = try? await store.preferences() else { return false }
        let now = clock.now()
        var u = t.undo; u.expires = .distantFuture
        undo = u; defer { undo = nil }
        return (try? await doUndo(now: now, prefs: prefs))?.kind == .undone
    }
}
