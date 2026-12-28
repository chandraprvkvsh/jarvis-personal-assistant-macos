import Foundation

/// Changes the model asked for, after code has checked them. Same storage, words and "undo" as a spoken request; nothing is interpreted here.
extension Pipeline {
    private func once(_ body: (Date, Preferences) async throws -> Outcome) async -> Reply {
        guard let prefs = try? await store.preferences() else { return Self.unreadable }
        let now = clock.now()
        undo = nil; pendings = [:]
        let o = (try? await body(now, prefs)) ?? Outcome(kind: .refused, line: "Something went wrong saving that, \(prefs.userAddress). Nothing was changed. Please try again.")
        return Reply(outcomes: [o], source: .fallback)
    }

    /// `repeats`: daily, weekdays, weekly or monthly, on the day of `due`.
    public func addTask(_ title: String, due first: Date?, dueText: String?, by: Bool, repeats: String?, words: String) async -> Reply {
        await once { now, prefs in
            let cal = resolver.calendar
            var due = first, rec: Recurrence?
            // "Wake me up at 6 tomorrow" is six in the morning. The time words alone do not say so; the sentence does.
            if let t = dueText, let d = first, resolver.resolve(t, now: now)?.date == d, let r = resolver.resolve(t, now: now, in: Self.clause(of: words, with: t)) { due = r.date }
            // "Every weekday at half past nine", said at ten, begins tomorrow morning and not tonight.
            if repeats != nil, let d = due, let t = dueText, (19..<22).contains(cal.component(.hour, from: d)), cal.isDate(d, inSameDayAs: now),
               t.range(of: #"[ap]\.?m\b|evening|night|tonight|shaam|raat|\b(?:19|2[01]):"#, options: [.regularExpression, .caseInsensitive]) == nil, d.addingTimeInterval(-43200) <= now {
                due = cal.date(byAdding: .day, value: 1, to: d.addingTimeInterval(-43200))
            }
            if let repeats {
                var d = due ?? defaultNineAM(after: now)
                switch repeats {
                case let s where s.hasPrefix("every:"):
                    rec = Recurrence(spec: s)
                    if due == nil, case .every(let m)? = rec { d = now.addingTimeInterval(Double(m) * 60) }
                case "daily": rec = .daily
                case "weekdays": rec = .weekdays
                case "weekly": rec = .weekly([isoWeekday(d, cal)])
                default: rec = .monthly(cal.component(.day, from: d))
                }
                due = rec?.firstOccurrence(onOrAfter: d, calendar: cal) ?? d
            }
            if MemoryPolicy.statesSecret(title) { return Outcome(kind: .refused, line: MemoryPolicy.secretRefusal) }
            if let due, due <= now { return Outcome(kind: .clarify, line: "That time is already behind us, \(prefs.userAddress). Give me a time in the future.") }
            if let same = try await store.openTasks().first(where: { t in
                min(TaskMatcher.score(query: title, title: t.title), TaskMatcher.score(query: t.title, title: title)) >= 0.9 && (t.due == due || (t.due != nil && due != nil && abs(t.due!.timeIntervalSince(due!)) < 60))
            }) { return Outcome(kind: .duplicate, task: same, line: "\"\(same.title)\" is already on the list, \(prefs.userAddress). I am nothing if not thorough.") }
            let kind: DeadlineKind = due != nil && Self.rings(title, in: words) ? .alarm : by ? .by : .at
            let task = TaskItem(title: title, due: due, dueText: dueText, kind: kind, priority: 1, recurrence: rec, createdAt: now)
            try await store.commit([StoreChange(task: task, state: ReminderState(taskId: task.id, nextFireAt: firstFire(due: due, kind: kind, now: now, prefs: prefs)),
                                                event: EventRecord(ts: now, kind: "created", taskId: task.id, payload: json(["title": title, "utterance": MemoryPolicy.forLog(words)])))])
            recordUndo(created: [task.id], now: now)
            let vars = ["addr": prefs.userAddress, "title": title, "when": due.map { Voice.describe($0, now: now, timeZone: tz) } ?? "no deadline"]
            var line = Voice.fill(Voice.pick(due == nil ? Voice.addedUndated : Voice.added, next()), vars)
            if case .every(let m)? = rec { line += " It repeats \(Recurrence.words(minutes: m)) after you tick it off." }
            else if let repeats { line += " It repeats \(repeats == "weekdays" ? "on weekdays" : repeats)." }
            return Outcome(kind: .added, task: task, line: line)
        }
    }
    public func snooze(_ id: UUID, minutes: Int) async -> Reply {
        await once { now, prefs in
            guard let t = try await store.task(id: id) else { return Outcome(kind: .notFound, line: "That one is already settled, \(prefs.userAddress).") }
            return try await doSnooze(t, Intent(op: .snooze, durationMin: minutes), now: now, prefs: prefs)
        }
    }
    /// `said`: the user's own sentences. The rules for what may be remembered are the same as for "remember that ...".
    public func remember(_ fact: String, said: String) async -> Reply {
        await once { now, prefs in try await doRemember(Intent(op: .remember, fact: fact), utterance: said, now: now, prefs: prefs) }
    }
    /// Reads the fact back and waits for a yes, as "forget that ..." does.
    public func askToForget(_ words: String, utterance: String) async -> Reply {
        await once { now, prefs in
            let all = try await store.memories().map { TaskItem(id: $0.id, title: $0.text, createdAt: $0.createdAt) }
            switch TaskMatcher.decide(TaskMatcher.rank(query: words, tasks: all), confidence: 1) {
            case .none: return Outcome(kind: .notFound, line: "I have no memory like that, \(prefs.userAddress).")
            case .unique(let t, _): return askToRemove(.forget, t, Intent(op: .forgetFact, fact: words), utterance: utterance, now: now, prefs: prefs)
            case .ambiguous(let c):
                pending = Pending(kind: .forget, candidates: Array(c.prefix(3)), intent: Intent(op: .forgetFact, fact: words), utterance: utterance, expires: now.addingTimeInterval(pendingWindow))
                return Outcome(kind: .askWhich, line: question(for: .forget, Array(c.prefix(3)), addr: prefs.userAddress))
            }
        }
    }
}
