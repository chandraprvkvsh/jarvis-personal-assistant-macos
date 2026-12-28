import Foundation

/// A change to known tasks, named by id, for callers that already know exactly which task the user means.
public enum TaskChange: Equatable, Sendable {
    case complete(UUID)
    case reschedule(UUID, to: Date)
    case delete(UUID)
    /// Several at once, open or done, after one yes.
    case deleteMany([UUID])
    /// A remembered fact, by its id.
    case forget(UUID)
    /// Each task moves by one calendar day and keeps its time.
    case postponeOneDay([UUID])
    case create(title: String, due: Date?)
    /// All of them, with one "undo".
    case several([TaskChange])
}

extension Pipeline {
    /// Runs a change with the same storage, wording and undo as a spoken request. No words are interpreted here, and no question is asked:
    /// the caller has the user's approval where one is needed. `words` is the user's sentence, kept as the evidence of a completion.
    public func run(_ change: TaskChange, words: String) async -> Reply {
        let now = clock.now()
        guard let prefs = try? await store.preferences() else { return Self.unreadable }
        undo = nil; pendings = [:]; turn += 1
        let out: [Outcome]
        do { out = try await apply(change, words: words, now: now, prefs: prefs) } catch { return Reply(outcomes: [Outcome(kind: .refused, task: nil, line: "Something went wrong saving that, \(prefs.userAddress). Please try again.")], source: .fallback) }
        return Reply(outcomes: out, source: .fallback)
    }

    private func apply(_ change: TaskChange, words: String, now: Date, prefs: Preferences) async throws -> [Outcome] {
        let out: [Outcome]
        switch change {
        case .several(let list):
            var all: [Outcome] = []
            for c in list { all += try await apply(c, words: words, now: now, prefs: prefs) }
            out = all
        case .complete(let id): out = [try await with(id, prefs) { try await self.doComplete($0, evidence: words, now: now, prefs: prefs) }]
        case .delete(let id): out = [try await with(id, prefs) { try await self.doDelete($0, now: now, prefs: prefs) }]
        case .deleteMany(let ids): out = [try await doDeleteMany(ids, now: now, prefs: prefs)]
        case .forget(let id): out = [try await doForget(id, now: now, prefs: prefs)]
        case .reschedule(let id, let to): out = [try await with(id, prefs) { try await self.move($0, to: to, dueText: nil, now: now, prefs: prefs) }]
        case .postponeOneDay(let ids):
            var all: [Outcome] = []
            for id in ids {
                all.append(try await with(id, prefs) { t in
                    guard let due = t.due, let d = self.resolver.calendar.date(byAdding: .day, value: 1, to: due) else {
                        return Outcome(kind: .clarify, task: t, line: "\"\(t.title)\" has no date to move, \(prefs.userAddress).")
                    }
                    return try await self.move(t, to: d, dueText: nil, now: now, prefs: prefs)
                })
            }
            out = all
        case .create(let title, let due): out = [try await create(title.trimmed, due: due, now: now, prefs: prefs)]
        }
        return out
    }

    private func with(_ id: UUID, _ prefs: Preferences, _ body: (TaskItem) async throws -> Outcome) async throws -> Outcome {
        guard let t = try await store.task(id: id), t.status == .open else { return Outcome(kind: .notFound, task: nil, line: "That one is already settled, \(prefs.userAddress).") }
        return try await body(t)
    }

    private func create(_ title: String, due: Date?, now: Date, prefs: Preferences) async throws -> Outcome {
        guard !title.isEmpty else { return Outcome(kind: .clarify, task: nil, line: "Remind you of what, \(prefs.userAddress)? I need at least a noun.") }
        if MemoryPolicy.statesSecret(title) { return Outcome(kind: .refused, task: nil, line: MemoryPolicy.secretRefusal) }
        if let d = due, d <= now { return Outcome(kind: .clarify, task: nil, line: "That time is already behind us, \(prefs.userAddress). Give me a time in the future.") }
        let task = TaskItem(title: title, due: due, dueText: nil, kind: .at, priority: 1, recurrence: nil, createdAt: now)
        try await store.commit([StoreChange(task: task, state: ReminderState(taskId: task.id, nextFireAt: firstFire(due: due, kind: .at, now: now, prefs: prefs)),
                                            event: EventRecord(ts: now, kind: "created", taskId: task.id, payload: json(["title": title])))])
        recordUndo(created: [task.id], now: now)
        let vars = ["addr": prefs.userAddress, "title": title, "when": due.map { Voice.describe($0, now: now, timeZone: tz) } ?? "no deadline"]
        return Outcome(kind: .added, task: task, line: Voice.fill(Voice.pick(due == nil ? Voice.addedUndated : Voice.added, next()), vars))
    }
}
