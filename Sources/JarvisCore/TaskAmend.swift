import Foundation

extension Pipeline {
    /// Puts right what was just said about an open task: its words, its time, or both. Unlike a reschedule this is not a postponement,
    /// so it does not count as a slip. Same storage and undo as any other change.
    public func amend(_ id: UUID, title: String? = nil, due: Date? = nil, repeats: String? = nil) async -> Reply {
        guard let prefs = try? await store.preferences() else { return Self.unreadable }
        let now = clock.now()
        func reply(_ kind: Outcome.Kind, _ t: TaskItem?, _ line: String) -> Reply { Reply(outcomes: [Outcome(kind: kind, task: t, line: line)], source: .fallback) }
        do {
            guard let old = try await store.task(id: id), old.status == .open else { return reply(.notFound, nil, "That one is already settled, \(prefs.userAddress).") }
            if let due, due <= now { return reply(.clarify, old, "That time is already behind us, \(prefs.userAddress). Give me a time in the future.") }
            if let title, MemoryPolicy.statesSecret(title) { return reply(.refused, old, MemoryPolicy.secretRefusal) }
            let before = try await store.state(for: id)
            var t = old
            if let title = title?.trimmed, !title.isEmpty { t.title = String((title.prefix(1).uppercased() + title.dropFirst()).prefix(120)) }
            var state = before, due = due
            // "Every day actually": it keeps its hour and comes again from then on.
            if let repeats {
                let cal = resolver.calendar, d = due ?? t.due ?? defaultNineAM(after: now), rec = Self.recurrence(repeats, on: d, cal)
                t.recurrence = rec
                if t.due == nil || due != nil || rec?.firstOccurrence(onOrAfter: d, calendar: cal) != t.due { due = rec?.firstOccurrence(onOrAfter: d, calendar: cal) ?? d }
            }
            if let due { t.due = due; t.dueText = nil; t.snoozedUntil = nil; state = ReminderState(taskId: id, nextFireAt: firstFire(due: due, kind: t.kind, now: now, prefs: prefs)) }
            undo = nil; pending = nil
            try await store.commit([StoreChange(task: t, state: state, event: EventRecord(ts: now, kind: "corrected", taskId: id, payload: json(["title": t.title])))])
            recordUndo(tasks: [old], states: before.map { [$0] } ?? [], now: now)
            let when = t.due.map { ", " + Voice.describe($0, now: now, timeZone: tz) } ?? ", no deadline"
            var r = reply(.rescheduled, t, "Changed: \"\(t.title)\"\(when)." + (repeats == nil ? "" : " It repeats \(Recurrence.said(repeats!)).")); r.outcomes[0].renamed = t.title != old.title; return r
        } catch { return reply(.refused, nil, "Something went wrong saving that, \(prefs.userAddress). Nothing was changed. Please try again.") }
    }
    static func recurrence(_ s: String, on d: Date, _ cal: Calendar) -> Recurrence? {
        switch s {
        case let s where s.hasPrefix("every:"): return Recurrence(spec: s)
        case let s where s.hasPrefix("weekly:"): return .weekly(s.dropFirst(7).split(separator: ",").compactMap { Int($0) })
        case "daily": return .daily
        case "weekdays": return .weekdays
        case "weekly": return .weekly([isoWeekday(d, cal)])
        default: return .monthly(cal.component(.day, from: d))
        }
    }
    /// Takes back the last change, without asking anybody what the word "undo" means.
    public func undoLast() async -> Reply {
        guard let prefs = try? await store.preferences() else { return Self.unreadable }
        let out = (try? await doUndo(now: clock.now(), prefs: prefs)) ?? Outcome(kind: .refused, line: "I could not undo that, \(prefs.userAddress). Nothing was changed. Please try again.")
        return Reply(outcomes: [out], source: .fallback)
    }
    /// Removes a task that was made as part of a larger request which is being taken back. False when it is no longer open.
    public func withdraw(_ id: UUID) async -> Bool {
        guard var t = try? await store.task(id: id), t.status == .open else { return false }
        t.status = .deleted; undo = nil; pending = nil
        return (try? await store.commit([StoreChange(task: t, removeState: id, event: EventRecord(ts: clock.now(), kind: "undone", taskId: id))])) != nil
    }
    /// Forgets a waiting question, because the user moved on to something else.
    public func dropQuestion() { pending = nil }
    /// Somebody else has answered, about something else: a yes, a time or a length from now on is not for a question of before.
    public func movedOn() {
        pending = nil
        if timeAsked?.channel == TurnChannel.current { timeAsked = nil }
        if timerAsked?.channel == TurnChannel.current { timerAsked = nil }
    }
}
