import Foundation

public struct Outcome: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case added, duplicate, completed, snoozed, rescheduled, deleted, listed, askWhich, notFound
        case undone, prefSet, clarify, chat, refused, remembered, recalled, forgotten
        /// A spoken deletion: nothing happened yet. `proposal` runs only after the read-back and its yes, or the button. `task` carries the name.
        case needsApproval
    }
    public var kind: Kind
    public var task: TaskItem?
    /// Another line is another message: the short form of the old one must not hide it.
    public var line: String { didSet { if line != oldValue { brief = nil } } }
    /// What is read out instead of `line`, when that names many things.
    public var brief: String?
    public var proposal: TaskChange?
    /// More tasks that went the same way as `task`.
    public var others: [UUID] = []
    /// The reminders the line names one after another, in that order.
    public var listed: [TaskItem] = []
    /// There are more than the line names.
    public var listedCut = false
    /// The change gave `task` another name.
    public var renamed = false
    public init(kind: Kind, task: TaskItem? = nil, line: String, proposal: TaskChange? = nil) { self.kind = kind; self.task = task; self.line = line; self.proposal = proposal }
}

public struct Reply: Equatable, Sendable {
    public var outcomes: [Outcome]
    public var source: IntentBatch.Source
    /// True when a router marked the sentence private (health, crisis): no caller may keep it or replay it to a model.
    public var privateInput = false
    /// How many of the first lines only say what became of the health part of the sentence.
    public var notes = 0
    /// The answer without those: what the router that gave it said.
    public var answerLines: [String] { Array(lines.dropFirst(notes)) }
    public init(outcomes: [Outcome], source: IntentBatch.Source) { self.outcomes = outcomes; self.source = source }
    public var lines: [String] { outcomes.map(\.line) }
    /// Tasks whose pending banners should be removed.
    public var clearedTaskIds: [UUID] {
        outcomes.filter { [.completed, .deleted, .snoozed, .rescheduled].contains($0.kind) }.flatMap { ($0.task.map { [$0.id] } ?? []) + $0.others }
    }
}

public actor Pipeline {
    struct Pending {
        enum Kind { case complete, delete, deleteMany, snooze, reschedule, forget, restore }
        var kind: Kind
        var candidates: [TaskItem]
        var intent: Intent
        var utterance: String
        var expires: Date
        /// Tasks of an earlier delete question that was still open. They go with the one chosen here, after one yes for all.
        var also: [TaskItem] = []
    }
    struct Undo {
        var restoreTasks: [TaskItem]
        var restoreStates: [ReminderState]
        var deleteCreated: [UUID]
        var restoreMemories: [MemoryItem] = []
        var expires: Date
    }

    let store: TaskStore
    let extractor: IntentExtractor
    let persona: PersonaSource
    let clock: Clock
    let tz: TimeZone
    let resolver: TimeResolver
    let fallback: FallbackParser
    /// The open question of each channel. A spoken "yes" never answers what was typed, nor the other way round.
    var pendings: [TurnChannel: Pending] = [:]
    var pending: Pending? { get { pendings[TurnChannel.current] } set { pendings[TurnChannel.current] = newValue } }
    var undo: Undo?
    /// A timer that still needs its length.
    var timerAsked: (title: String, channel: TurnChannel, expires: Date)?
    var timeAsked: (title: String, channel: TurnChannel, expires: Date)?
    /// A clock word without its hour. "Meet at the clock tower" and "a quarter to Rahul" are not one.
    static let halfATime = FallbackParser.rx(#"[, ]+(?:(?:at|by|around|about|like|say|maybe)[, ]+)+(?:half past|quarter (?:past|to)|half|o'?clock|whenever|some time|sometime|some point)?(?:[, ]+(?:whenever|something|whatever|sometime))?$|[, ]+(?:half past|quarter past)(?:[, ]+(?:whenever|something|whatever))?$"#)
    /// Tasks that the open delete question named when the next request to delete came.
    var carried: [TaskItem] = []
    /// What "this task", "them" and "the first one" mean. Memory only.
    var focus: Focus?
    var turn = 0
    /// The turn that last changed a task.
    var changeTurn = -2
    var lastNagged: UUID? { didSet { lastNaggedAt = clock.now(); if let id = lastNagged { mention([id], now: clock.now()) } } }
    var lastNaggedAt: Date?
    static let nagAnswerWindow: TimeInterval = 3600     // "done" means the reminder that fired within the last hour
    static let snoozeWindow: TimeInterval = 5 * 3600    // the slowest repeat, without a time and at the gentlest pace, comes after four and a half hours
    static let noName: Set<String> = Set(["later", "soon", "while", "now", "moment", "sec", "second", "minute", "hour", "time", "more", "longer", "then", "until", "till", "him", "her", "them", "those", "these", "maybe", "just", "another"].flatMap { TaskMatcher.tokens($0) })
    /// "The alarm" is the one that rang, whatever it is called ("Wake up"). For a reminder that is no alarm the word names something else.
    static let alarmNames = noName.union(["alarm", "alert", "notification"].flatMap { TaskMatcher.tokens($0) })
    static let pronouns: Set<String> = ["it", "that", "this", "him", "her", "them", "one", "those", "these"]
    var counter = 0
    var ticking = false
    public var undoWindow: TimeInterval = 600
    public var pendingWindow: TimeInterval = 60

    public init(store: TaskStore, extractor: IntentExtractor, persona: PersonaSource, clock: Clock, timeZone: TimeZone) {
        self.store = store; self.extractor = extractor; self.persona = persona; self.clock = clock; self.tz = timeZone
        resolver = TimeResolver(timeZone: timeZone); fallback = FallbackParser(resolver: resolver)
    }

    func next() -> Int { counter += 1; return counter }

    // MARK: handling an utterance

    /// "Six thirty this evening" after "At what time?": the whole request. nil: nothing was asked, or this is no time.
    public func answersTime(_ raw: String) -> String? {
        let now = clock.now()
        guard let t = timeAsked, t.channel == TurnChannel.current, t.expires > now else { return nil }
        // A bare "six thirty this evening" is a clock time only behind "at".
        let words = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!,\n"))
        return ["at " + words, words].first { w in
            let x = resolver.extract(from: w)
            return TaskMatcher.tokens(x.rest).isEmpty && x.whenText.map { resolver.resolve($0, now: now) != nil } ?? false
        }.map { "remind me to \(t.title) \($0)" }
    }

    /// The settings or the list could not be read. Nothing is guessed from defaults, and an unreadable list is not called empty.
    public static let unreadableLine = "I cannot read my own data right now, so nothing was changed. Please try again in a moment."
    static var unreadable: Reply { Reply(outcomes: [Outcome(kind: .refused, task: nil, line: unreadableLine)], source: .fallback) }

    public func handle(utterance raw: String) async -> Reply {
        let now = clock.now()
        var u = raw.trimmed
        guard !u.isEmpty else { return Reply(outcomes: [], source: .fallback) }
        // "How long should the timer run?" "10 minutes."
        if let t = timerAsked {
            timerAsked = nil
            if t.channel == TurnChannel.current, t.expires > now, TimeWords.length(u.lowercased().replacingOccurrences(of: #"^for | please$|[.!]+$"#, with: "", options: .regularExpression)) != nil { u = "set a \(t.title) for \(u.replacingOccurrences(of: "^for ", with: "", options: [.regularExpression, .caseInsensitive]))" }
        }
        if let whole = answersTime(u) { u = whole }
        timeAsked = nil
        turn += 1
        guard let prefs = try? await store.preferences(), let stored = try? await store.openTasks() else { return Self.unreadable }
        let open = stored.sorted { $0.createdAt < $1.createdAt }

        carried = []
        if let p = pending {
            pending = nil
            if p.expires > now, let r = await resolvePending(p, u, now: now, prefs: prefs) { return r }
            // "Delete the plumber." "Delete the invoice." Both are asked about, unless the second corrects the first.
            if p.expires > now, p.kind == .deleteMany || p.kind == .delete, RemovalRequest.parse(u) != nil, !FallbackParser.hit(Self.corrects, u) {
                let before = p.kind == .deleteMany || p.candidates.count == 1 ? p.candidates : p.also
                carried = before.filter { b in b.status != .open || open.contains { $0.id == b.id } }
            }
        } else if TurnChannel.current == .spoken, let typed = pendings[.typed], typed.expires > now, fallback.parse(u, now: now).first?.op == .confirm {
            return Reply(outcomes: [Outcome(kind: .chat, task: nil, line: "That was asked on screen, \(prefs.userAddress), so it is answered there.")], source: .fallback)
        }
        if let r = await restore(u, now: now, prefs: prefs) { return r }
        if let r = await removal(u, now: now, prefs: prefs, open: open) { return r }

        var refs: [String: TaskItem] = [:]
        var ctxTasks: [(ref: String, title: String, due: Date?)] = []
        for (i, t) in open.enumerated().prefix(40) { refs["t\(i + 1)"] = t; ctxTasks.append(("t\(i + 1)", t.title, t.due)) }
        // Remembered facts stay out of the model's prompt: it does not need them to understand a request, and they are personal.
        let sure = fallback.parse(u, now: now)
        // "Undo", "yes" and "no" mean what they say: nobody is asked about them.
        let batch = !sure.isEmpty && sure.allSatisfy({ [.undo, .confirm, .deny].contains($0.op) }) ? IntentBatch(intents: sure, replyHint: nil, source: .fallback) : await extractor.extract(utterance: u, context: ExtractionContext(now: now, timeZone: tz, openTasks: ctxTasks, recent: focused(open, now: now).compactMap { t in refs.first { $0.value.id == t.id }?.key }))

        // An undo record lives until the next request that could change something. A question in between does not end it.
        let harmless: Set<IntentOp> = [.undo, .query, .chat, .recall, .confirm, .deny]      // a yes that comes here had nothing to answer
        if batch.intents.contains(where: { !harmless.contains($0.op) }) { undo = nil }
        let hint = batch.replyHint.flatMap { SafetyFilter.clean($0) }.map { h in
            batch.source == .model && SafetyFilter.claimsAChange(h) ? "Nothing was changed, \(prefs.userAddress); which task do you mean?" : h
        }
        var outcomes: [Outcome] = []
        var intents = batch.intents
        // A task deletion and a fact deletion in one breath is the model guessing; the fact is never touched then. One forget per request.
        if intents.contains(where: { $0.op == .delete }) { intents.removeAll { $0.op == .forgetFact } }
        if let first = intents.firstIndex(where: { $0.op == .forgetFact }) { intents = intents.enumerated().filter { $0.element.op != .forgetFact || $0.offset == first }.map(\.element) }
        // Several deletions are one question: a second question would replace the first, and its yes would do only half.
        if intents.filter({ $0.op == .delete }).count > 1, let r = several(intents.filter { $0.op == .delete }, utterance: u, open: open, refs: refs, now: now, prefs: prefs) {
            intents.removeAll { $0.op == .delete }; outcomes.append(r)
        }
        for intent in intents.prefix(8) {
            let new = await apply(intent, utterance: u, now: now, prefs: prefs, open: open, refs: refs, hint: hint)
            // The second question names what the first one asked about.
            if intent.op == .delete, new.first?.kind == .askWhich, pending?.kind == .deleteMany, let old = outcomes.lastIndex(where: { $0.kind == .askWhich && $0.line.hasPrefix("Delete ") }) { outcomes.remove(at: old) }
            outcomes += new
        }
        outcomes = await tidy(outcomes, prefs: prefs)
        if outcomes.isEmpty {
            let line = hint ?? "I did not catch a task in that, \(prefs.userAddress)."
            outcomes = [Outcome(kind: .chat, task: nil, line: line)]
        }
        return Reply(outcomes: outcomes, source: batch.source)
    }

    /// Quiet hours are two settings and one sentence, said once, from what is stored now. Nothing else is said twice in a row either.
    private func tidy(_ outcomes: [Outcome], prefs: Preferences) async -> [Outcome] {
        var out = outcomes
        if out.contains(where: { $0.kind == .prefSet && $0.line.hasPrefix(Self.quietLine) }) {
            let line = Self.quiet((try? await store.preferences()) ?? prefs)
            out = out.map { $0.kind == .prefSet && $0.line.hasPrefix(Self.quietLine) ? Outcome(kind: .prefSet, task: nil, line: line) : $0 }
        }
        return out.enumerated().filter { i, o in i == 0 || o.task != nil || o.line != out[i - 1].line }.map(\.element)
    }

    private static let quietLine = "Quiet hours"
    static func quiet(_ p: Preferences) -> String {
        func clock(_ h: Int, _ m: Int) -> String { "\(h % 12 == 0 ? 12 : h % 12)\(m == 0 ? "" : String(format: ":%02d", m)) \(h < 12 ? "AM" : "PM")" }
        if (p.quietStartHour, p.quietStartMinute) == (p.quietEndHour, p.quietEndMinute) { return "\(quietLine) are off." }
        return "\(quietLine) run from \(clock(p.quietStartHour, p.quietStartMinute)) to \(clock(p.quietEndHour, p.quietEndMinute))."
    }

    /// What was changed, in the user's words: the names of the settings are never said.
    static func settingLine(_ key: String, _ p: Preferences) -> String {
        switch key {
        case "mercy": return p.mercy ? "Mercy mode on. I will be gentle. I make no promises about my face." : "Mercy mode off. Back to full service, \(p.userAddress)."
        case "quiet_start", "quiet_end": return quiet(p)
        case "cadence": return p.cadenceMultiplier == 1 ? "I will nudge you as often as usual." : "I will nudge you \(p.cadenceMultiplier < 1 ? "more" : "less") often."
        case "address": return "I will call you \(p.userAddress) from now on."
        default: return "Done, \(p.userAddress)."
        }
    }

    /// "Done.", "Jarvis, finished": one word of the request, the name aside.
    public static func isOneWord(_ utterance: String) -> Bool {
        var words = utterance.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "'" || $0 == "’") })
        while let first = words.first, words.count > 1, ["hey", "jarvis", "ok", "okay"].contains(String(first)) { words.removeFirst() }
        return words.count == 1
    }

    /// "Done" about this task, asked before it is done. A spoken or typed yes does it.
    public func askDone(_ t: TaskItem, utterance: String, now: Date? = nil, prefs: Preferences) -> Outcome {
        let now = now ?? clock.now()
        pending = Pending(kind: .complete, candidates: [t], intent: Intent(op: .complete), utterance: utterance, expires: now.addingTimeInterval(pendingWindow))
        return Outcome(kind: .askWhich, task: nil, line: question(for: .complete, [t], addr: prefs.userAddress))
    }

    /// The same for a task known by its id. nil when it is no longer open.
    public func askDone(id: UUID, utterance: String) async -> String? {
        guard let t = try? await store.task(id: id), t.status == .open, let prefs = try? await store.preferences() else { return nil }
        return askDone(t, utterance: utterance, prefs: prefs).line
    }

    /// Whether `u` is the yes to `askDone` about this task, and to nothing else. Then the question is over, and the caller ticks the task off.
    public func takeDone(id: UUID, answer u: String) -> Bool {
        let now = clock.now()
        guard let p = pending, p.kind == .complete, p.expires > now, p.candidates.map(\.id) == [id], answer(u, now: now) == .confirm else { return false }
        pending = nil
        return true
    }
    private func answer(_ u: String, now: Date) -> IntentOp? {
        let bare = u.lowercased().replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        return FallbackParser.hit(FallbackParser.yes, bare) ? .confirm : FallbackParser.hit(FallbackParser.no, bare) ? .deny : fallback.parse(u, now: now).first?.op
    }

    /// A yes or a no with nothing to answer. It asks nothing, whatever its mark says.
    public static let confirmWhat = "Confirm what"
    /// Nothing is waiting, and nothing is asked back: "never mind" ends a talk.
    private static let drops = FallbackParser.rx(#"^\W*(?:(?:oh|ok|okay|no|jarvis)\W+)*(?:never ?mind|forget it|leave it|nothing|no thanks|no thank you)(?: (?:then|jarvis|please))?\W*$"#)
    /// "Stop" is about the voice, which has ended.
    private static let stops = FallbackParser.rx(#"^\W*(?:(?:oh|ok|okay|please|jarvis)\W+)*stop(?: it| talking| now)?(?: (?:please|jarvis))?\W*$"#)
    private static let cancels = FallbackParser.rx(#"^\W*(?:please )?cancel(?: that)?(?: please)?\W*$"#)

    func apply(_ i: Intent, utterance: String, now: Date, prefs: Preferences, open: [TaskItem],
               refs: [String: TaskItem], hint: String?) async -> [Outcome] {
        let addr = prefs.userAddress
        do {
            switch i.op {
            case .add: return [try await doAdd(i, utterance: utterance, now: now, prefs: prefs, open: open)]
            case .remember: return [try await doRemember(i, utterance: utterance, now: now, prefs: prefs)]
            case .recall: return [try await doRecall(prefs: prefs)]
            case .forgetFact: return try await doForgetFact(i, utterance: utterance, now: now, prefs: prefs, open: open, refs: refs, hint: hint)
            case .complete, .delete, .snooze, .reschedule:
                var (decision, quote) = target(for: i, utterance: utterance, open: open, refs: refs)
                // "Remind me again at 5 to call the vendor" with no such reminder on the list asks for one.
                if i.op == .snooze, let new = fallback.againAsNew(utterance), let title = new.title, !open.contains(where: { Set(TaskMatcher.tokens(title)).isSubset(of: TaskMatcher.tokens($0.title)) }) {
                    return [try await doAdd(new, utterance: utterance, now: now, prefs: prefs, open: open)]
                }
                // "I have called the plumber" is no proof that "Pay the plumber" is done.
                if i.op == .complete, case .unique(let t, _) = decision, Deeds.differ(report: utterance, title: t.title) { decision = .ambiguous([t]) }
                // One word alone may be a misheard noise or a passing remark: it ticks nothing off without a yes.
                if i.op == .complete, Self.isOneWord(utterance), case .unique(let t, _) = decision { decision = .ambiguous([t]) }
                switch decision {
                case .none:
                    // "It" is what was talked about since the reminder rang. A bare "snooze" or "done" still means the one that rang.
                    let words = utterance.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                    let since: TaskItem? = Set(words).isDisjoint(with: ["it", "that", "this"]) ? nil : pointed().flatMap { p in
                        p.id != lastNagged && p.at > lastNaggedAt ?? .distantPast ? open.first { $0.id == p.id } : nil }
                    func rang(within s: TimeInterval) -> TaskItem? { lastNaggedAt.flatMap { now.timeIntervalSince($0) <= s ? open.first { $0.id == lastNagged } : nil } }
                    // "Snooze the dentist" with no dentist on the list is not about the invoice that rang last.
                    if i.op == .snooze, let t = [since, rang(within: Self.snoozeWindow)].compactMap({ $0 }).first(where: { Set(TaskMatcher.tokens(quote)).isSubset(of: $0.kind == .alarm ? Self.alarmNames : Self.noName) }) {
                        return [try await doSnooze(t, i, now: now, prefs: prefs)]
                    }
                    // "done" / "I called him": no task is named, so the reminder that just fired is the one meant. Undo covers a wrong guess.
                    let said = quote.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                    if i.op == .complete, said.allSatisfy({ Self.pronouns.contains($0) }) {
                        if let since { return [askDone(since, utterance: utterance, now: now, prefs: prefs)] }
                        if let t = rang(within: Self.nagAnswerWindow) {
                            // "I called him" is no proof that "Pay the rent" is done.
                            if Self.isOneWord(utterance) || Deeds.differ(report: utterance, title: t.title) { return [askDone(t, utterance: utterance, now: now, prefs: prefs)] }
                            return [try await doComplete(t, evidence: utterance, now: now, prefs: prefs)]
                        }
                    }
                    // "I paid the rent today": the day is no part of the name.
                    let name = i.op == .complete ? quote.replacingOccurrences(of: #"(?<! for)(?<! of) (?:today|just now|this (?:morning|afternoon|evening))$"#, with: "", options: [.regularExpression, .caseInsensitive]) : quote
                    let q = name.isEmpty ? "that" : "\"\(name)\""
                    // What there is helps more than a joke: the next try can name it.
                    if i.op == .delete, !open.isEmpty {
                        return [Outcome(kind: .notFound, task: nil, line: "I cannot find \(q), \(addr), only \(Self.names(Array(open.prefix(3))))\(open.count > 3 ? " and \(open.count - 3) more" : "").")]
                    }
                    let near = CalledBy(name, ops: [i.op], now: now, zone: tz, isName: true).near(open)
                    return [Outcome(kind: .notFound, task: nil,
                        line: "I cannot find \(q) on your list, \(addr)" + (near.isEmpty || name.isEmpty ? "." : "; the nearest \(near.count == 1 ? "is" : "are") \(Self.names(near))."))]
                case .ambiguous(let c) where c.count == 1 && i.op == .delete:
                    return [askToRemove(.delete, c[0], i, utterance: utterance, now: now, prefs: prefs)]      // by voice too it takes the read-back
                case .ambiguous(let c):
                    let kind: Pending.Kind = i.op == .complete ? .complete : i.op == .delete ? .delete : i.op == .snooze ? .snooze : .reschedule
                    pending = Pending(kind: kind, candidates: c, intent: i, utterance: utterance, expires: now.addingTimeInterval(pendingWindow), also: kind == .delete ? carried : [])
                    return [Outcome(kind: .askWhich, task: nil, line: question(for: kind, c, addr: addr))]
                case .unique(let t, _):
                    switch i.op {
                    case .complete: return [try await doComplete(t, evidence: utterance, now: now, prefs: prefs)]
                    case .delete:
                        return [askToRemove(.delete, t, i, utterance: utterance, now: now, prefs: prefs)]
                    case .snooze: return [try await doSnooze(t, i, now: now, prefs: prefs)]
                    default: return [try await doReschedule(t, i, utterance: utterance, now: now, prefs: prefs)]
                    }
                }
            case .query: return [await doQuery(i, utterance: utterance, now: now, prefs: prefs, open: open)]
            case .setPref:
                guard let p = i.pref else { return [] }
                var pf = prefs
                var value = p.value
                if p.key == "address" { guard let a = SafetyFilter.cleanAddress(p.value) else {
                    return [Outcome(kind: .refused, task: nil, line: "I will keep calling you \(addr), \(addr).")] }; value = a }
                guard pf.set(key: p.key, value: value) else {
                    return [Outcome(kind: .refused, task: nil, line: "I do not have that setting, \(addr). I can change quiet hours, mercy mode, how often I nudge you, and what I call you.")]
                }
                try await store.setPreference(key: p.key, value: value)
                try await store.commit([StoreChange(event: EventRecord(ts: now, kind: "preference_set", payload: json(["key": p.key, "value": value])))])
                let line = Self.settingLine(p.key, pf)
                return [Outcome(kind: .prefSet, task: nil, line: line)]
            case .undo: return [try await doUndo(now: now, prefs: prefs)]
            case .confirm, .deny:
                return [Outcome(kind: .chat, task: nil, line: FallbackParser.hit(FallbackParser.polite, utterance.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))) ? "Very good, \(addr)."
                    : i.op == .deny && FallbackParser.hit(Self.drops, utterance) ? "All right, \(addr)."
                    : i.op == .deny && FallbackParser.hit(Self.cancels, utterance) ? "There is nothing to cancel just now, \(addr). Say it with the name if you mean something on the list."
                    : i.op == .deny && FallbackParser.hit(Self.stops, utterance) ? "All right, \(addr)." + (open.contains { FallbackParser.hit(FallbackParser.timerWord, $0.title) } ? " The timer keeps running. Say \"cancel the timer\" to end it." : "") : Self.confirmWhat + ", \(addr)?")]
            case .chat:
                return [Outcome(kind: .chat, task: nil, line: hint ?? "At your service, \(addr). Mostly to remind you of things.")]
            }
        } catch {
            return [Outcome(kind: .refused, task: nil, line: "I could not save that, \(addr), so nothing was changed. Please try again.")]
        }
    }

    // MARK: targets

    /// True when most of the meaningful words in `phrase` were really said in `utterance`. Used for everything the model hands back.
    static func grounded(_ phrase: String, in utterance: String) -> Bool {
        let want = Set(TaskMatcher.tokens(phrase))
        if want.isEmpty { return true }
        let hit = want.intersection(Set(TaskMatcher.tokens(utterance))).count
        return hit >= 1 && Double(hit) / Double(want.count) >= 0.5
    }

    func target(for i: Intent, utterance: String, open: [TaskItem], refs: [String: TaskItem]) -> (TaskMatcher.Decision, String) {
        var quote = (i.targetQuote ?? i.title ?? "").trimmed
        // "Tick off the flights and delete the vendor contract" ticked the contract off: the second order is no part of the first name.
        if i.op == .complete { quote = CalledBy.orders(quote).first ?? quote }
        // A quote the user never said is the model talking, not the user. Fall back to the user's own sentence.
        if !quote.isEmpty && !Self.grounded(quote, in: utterance) { quote = "" }
        // "it", "that one" carry no words to match on: the model's reference (or the last reminder) stands in for them.
        if TaskMatcher.tokens(quote).isEmpty { quote = "" }
        let ref = i.target.flatMap { refs[$0] }
        // complete and delete always have lexical evidence: the user's own sentence.
        let query = !quote.isEmpty ? quote : ((i.op == .complete || i.op == .delete) ? utterance : "")
        if query.isEmpty {
            // "That one" is what was just talked about. When that is gone or is something else, the model's idea of it is only a question.
            let near = focused(open, now: clock.now()), known = near.isEmpty && open.count == 1 && !(focus.map { clock.now().timeIntervalSince($0.at) <= Self.focusWindow } ?? false)
            if let r = ref, (i.confidence ?? 1) >= 0.7, i.op == .snooze || i.op == .reschedule { return (known || near.contains { $0.id == r.id } ? .unique(r, 1) : .ambiguous([r]), "") }
            if i.op == .reschedule, let near = near.only { return (.unique(near, 1), "") }
            return (.none, "")
        }
        let ranked = TaskMatcher.rank(query: query, tasks: open)
        var decision = TaskMatcher.decide(ranked, confidence: i.confidence)
        switch decision {
        case .ambiguous(let c):
            if let r = ref, let idx = c.firstIndex(where: { $0.id == r.id }), idx > 0 {
                var reordered = c; reordered.remove(at: idx); reordered.insert(r, at: 0); decision = .ambiguous(reordered)
            }
        case .unique(let t, _):
            if let r = ref, r.id != t.id { decision = .ambiguous([t, r])      // the two readers disagree: ask
            }
        case .none:
            // The words fit no title but the model knows which task is meant ("the pipe guy"): offered as a question, never acted on.
            // Not when the user's words name something else (below).
            if let r = ref, i.op == .delete || i.op == .complete, !quote.isEmpty, (i.confidence ?? 1) >= 0.7 { decision = .ambiguous([r]) }
        }
        // "Call the bank" shares a word with "call mom" and is another thing. Whoever picked it, it is not offered.
        let called = CalledBy(quote.isEmpty ? utterance : quote, ops: [i.op], now: clock.now(), zone: tz, isName: !quote.isEmpty)
        switch decision {
        case .unique(let t, _) where called.stranger(to: t) != nil: decision = .none
        // "The workshop outline" is perhaps not "Send the outline": moved only after a yes.
        case .unique(let t, _) where !quote.isEmpty && !called.names.isEmpty && [.reschedule, .snooze, .complete].contains(i.op) && called.lacks(t): decision = .ambiguous([t])
        case .ambiguous(let c): let own = c.filter { called.stranger(to: $0) == nil }; if own.count < c.count { decision = own.isEmpty ? .none : .ambiguous(own) }
        // "Bijli ka bill" is on the list in English: only one fits, and it is asked about.
        case .none where !quote.isEmpty && !called.names.isEmpty && (i.op == .delete || i.op == .complete):
            let own = open.filter { called.stranger(to: $0) == nil }; if own.count == 1 { decision = .ambiguous(own) }
        default: break
        }
        return (decision, quote)
    }

    func question(for kind: Pending.Kind, _ c: [TaskItem], addr: String) -> String {
        let names = c.map { "\"\($0.title)\"" }
        let verb = kind == .complete ? "finish" : kind == .delete ? "delete" : kind == .snooze ? "snooze" : kind == .forget ? "forget" : kind == .restore ? "restore" : "move"
        // "Finish it?" invited another "done", which is no yes. Without that word in it, an echo of the question cannot say it either.
        if kind == .complete, names.count == 1 { return "Shall I tick off \(names[0]), \(addr)?" }
        if names.count == 1 { return "Do you want me to \(verb) \(names[0]), \(addr)?" }
        return "Which one, \(addr): " + names.joined(separator: " or ") + "?"
    }

    static let ordinal = try! NSRegularExpression(pattern: #"^(?:the\s+)?(first|1st|one|1|second|2nd|two|2|third|3rd|three|3)(?:\s+one)?$"#, options: [.caseInsensitive])
    static let negation = try! NSRegularExpression(pattern: #"\b(not|no|nope|don'?t|other|neither|except|instead|wrong)\b"#, options: [.caseInsensitive])

    func resolvePending(_ p: Pending, _ u: String, now: Date, prefs: Preferences) async -> Reply? {
        let parsed = answer(u, now: now)
        let range = NSRange(u.startIndex..., in: u)
        if parsed == .deny { return Reply(outcomes: [Outcome(kind: .chat, task: nil, line: "Very well. Nothing changed.")], source: .fallback) }
        // "Remind me to call dad at 5" shares a word with one of them and is still a request of its own. A bare "call dad" is an answer.
        if [.complete, .snooze, .reschedule].contains(p.kind), parsed != .confirm {
            let own: IntentOp = p.kind == .complete ? .complete : p.kind == .snooze ? .snooze : .reschedule
            if let op = parsed, op != own, [.complete, .delete, .snooze, .reschedule, .query].contains(op) { return nil }
            // The whole title of one of them, said back, is the answer, also when it begins with "add" or "create".
            let title = { (s: String) in s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ") }
            let named = p.candidates.filter { title($0.title) == title(u) }.count == 1
            if u.hasSuffix("?") || RemovalRequest.parse(u) != nil || !named && FallbackParser.hit(FallbackParser.addLead, fallback.normalise(u)) { return nil }
        }
        if p.kind == .deleteMany {
            guard parsed == .confirm else { return nil }
            undo = nil
            return Reply(outcomes: [(try? await doDeleteMany(p.candidates.map(\.id), now: now, prefs: prefs)) ?? Outcome(kind: .refused, line: "I could not save that, \(prefs.userAddress), so nothing was changed. Please try again.")], source: .fallback)
        }
        var chosen: TaskItem?
        if p.kind == .delete { carried = p.also }
        if p.candidates.count == 1 {
            // A single-candidate question takes an explicit yes, nothing else. No guessing on a destructive question.
            guard parsed == .confirm else { return nil }
            chosen = p.candidates[0]
        } else {
            if parsed == .confirm {
                pending = Pending(kind: p.kind, candidates: p.candidates, intent: p.intent, utterance: p.utterance, expires: now.addingTimeInterval(pendingWindow), also: p.also)
                return Reply(outcomes: [Outcome(kind: .askWhich, task: nil, line: question(for: p.kind, p.candidates, addr: prefs.userAddress))], source: .fallback)
            }
            let negated = Self.negation.firstMatch(in: u, range: range) != nil
            if p.kind == .delete, let several = self.chosen(u, from: p.candidates, now: now) {
                if several.count > 1 { return Reply(outcomes: [askToRemove(several, utterance: p.utterance, now: now, prefs: prefs)], source: .fallback) }
                chosen = several.first
            }
            if !negated, chosen == nil {
                let ranked = TaskMatcher.rank(query: u, tasks: p.candidates)
                if let top = ranked.first, top.score >= 0.4, top.score - (ranked.dropFirst().first?.score ?? 0) >= 0.15 { chosen = top.task }
            }
            if chosen == nil, let m = Self.ordinal.firstMatch(in: u.trimmingCharacters(in: CharacterSet(charactersIn: " .!?")), range: NSRange(location: 0, length: u.trimmingCharacters(in: CharacterSet(charactersIn: " .!?")).utf16.count)) {
                let word = (u.trimmingCharacters(in: CharacterSet(charactersIn: " .!?")) as NSString).substring(with: m.range(at: 1)).lowercased()
                let idx = ["first": 0, "1st": 0, "one": 0, "1": 0, "second": 1, "2nd": 1, "two": 1, "2": 1, "third": 2, "3rd": 2, "three": 2, "3": 2][word]
                if let idx, idx < p.candidates.count { chosen = p.candidates[idx] }
            }
        }
        if p.kind == .forget, chosen == nil, p.candidates.count > 1 { return nil }
        guard let t = chosen else { return nil }
        undo = nil
        let out: Outcome?
        switch p.kind {
        case .complete: out = try? await doComplete(t, evidence: p.utterance, now: now, prefs: prefs)
        case .forget where p.candidates.count > 1:
            // Choosing which fact is not the same as confirming that it goes.
            return Reply(outcomes: [askToRemove(.forget, t, p.intent, utterance: p.utterance, now: now, prefs: prefs)], source: .fallback)
        case .delete:
            if p.candidates.count > 1 {
                // Choosing which task is not the same as confirming the deletion.
                return Reply(outcomes: [askToRemove(.delete, t, p.intent, utterance: p.utterance, now: now, prefs: prefs)], source: .fallback)
            }
            out = try? await doDelete(t, now: now, prefs: prefs)
        case .snooze: out = try? await doSnooze(t, p.intent, now: now, prefs: prefs)
        case .reschedule: out = try? await doReschedule(t, p.intent, utterance: p.utterance, now: now, prefs: prefs)
        case .forget:
            out = try? await doForget(t.id, now: now, prefs: prefs)
        case .restore: out = try? await doRestore(t, now: now, prefs: prefs)
        case .deleteMany: return nil      // answered above
        }
        return out.map { Reply(outcomes: [$0], source: .fallback) }
    }

    /// "No, delete the invoice instead": in place of what was asked, not as well.
    static let corrects = try! NSRegularExpression(pattern: #"\b(?:no|nope|not|instead|actually|sorry|wait|i meant|i mean|rather|wrong|don'?t|except|but|nahi|nahin)\b"#, options: [.caseInsensitive])
    func withCarried(_ t: [TaskItem]) -> [TaskItem] { carried + t.filter { x in !carried.contains { $0.id == x.id } } }

    /// The one place a deletion is put to the user. Typed: a question for the keyboard. Spoken: a proposal for the approval path, which
    /// reads it back and takes a yes only after that.
    func askToRemove(_ kind: Pending.Kind, _ t: TaskItem, _ i: Intent, utterance: String, now: Date, prefs: Preferences) -> Outcome {
        kind == .delete && !carried.isEmpty ? askToRemove([t], utterance: utterance, now: now, prefs: prefs) : askToRemove(one: kind, t, i, utterance: utterance, now: now, prefs: prefs)
    }
    func askToRemove(one kind: Pending.Kind, _ t: TaskItem, _ i: Intent, utterance: String, now: Date, prefs: Preferences) -> Outcome {
        let verb = kind == .forget ? "Forget" : "Delete", task = kind == .forget ? nil : t
        if TurnChannel.current == .spoken {
            return Outcome(kind: .needsApproval, task: t, line: "Let me read it back, \(prefs.userAddress).", proposal: kind == .forget ? .forget(t.id) : .delete(t.id))
        }
        if kind == .delete { carried = [t] }
        pending = Pending(kind: kind, candidates: [t], intent: i, utterance: utterance, expires: now.addingTimeInterval(pendingWindow))
        return Outcome(kind: .askWhich, task: task, line: "\(verb) \"\(t.title)\", \(prefs.userAddress)?")
    }

    // MARK: operations

    static func normTokens(_ text: String) -> Set<String> {
        var t = TimeResolver.spokenToDigits(text.lowercased())
        t = t.replacingOccurrences(of: #"(\d)([a-z])"#, with: "$1 $2", options: .regularExpression)
            .replacingOccurrences(of: #"([a-z])(\d)"#, with: "$1 $2", options: .regularExpression)
        return Set(t.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == ":") }).map(String.init))
    }

    static func clauses(of utterance: String) -> [String] {
        TimeWords.pieces(utterance, [" and ", ", ", " then "])
    }

    func spokenWhen(_ i: Intent, utterance: String) -> (text: String?, kind: DeadlineKind, invented: Bool) { let r = reading(i, utterance: utterance); return (r.text, r.kind, r.invented) }

    /// `scope`: the clause the time belongs to.
    func reading(_ i: Intent, utterance: String) -> (text: String?, kind: DeadlineKind, invented: Bool, scope: String?) {
        let heard = Self.normTokens(utterance)
        let fillers: Set<String> = ["at", "by", "on", "the", "in", "a", "an", "of", "for"]
        // The part of the sentence this task is about. One clause is the whole sentence; with several ("X at 5 and Y by Friday")
        // the clause that matches the task's own words, and never another task's.
        let clauses = Self.clauses(of: utterance)
        var scope: String? = utterance
        if clauses.count > 1 {
            let title = (i.title ?? i.targetQuote ?? "").trimmed
            if title.isEmpty { scope = utterance }
            else {
                let best = clauses.map { ($0, TaskMatcher.score(query: title, title: $0)) }.max { $0.1 < $1.1 }
                scope = (best?.1 ?? 0) > 0 ? best?.0 : nil
            }
        }
        let ex = scope.map { resolver.extract(from: $0) }
        if let w = i.when, let text = w.text {
            let modelToks = Self.normTokens(text).subtracting(fillers)
            if modelToks.isSubset(of: heard) {
                // The model may have kept only part of what was said ("tomorrow" for "tomorrow at 3"): the fuller reading wins.
                if let sc = scope, let pt = ex?.whenText, modelToks.isSubset(of: Self.normTokens(sc)) {
                    let parserToks = Self.normTokens(pt).subtracting(fillers)
                    if parserToks.count > modelToks.count && modelToks.isSubset(of: parserToks) { return (pt, ex?.kind ?? w.kind ?? .at, false, scope) }
                    // The same words: as they were said, with the "at" that the model likes to drop.
                    if parserToks == modelToks { return (pt, w.kind ?? ex?.kind ?? .at, false, scope) }
                }
                return (text, w.kind ?? ex?.kind ?? .at, false, scope)
            }
            return (ex?.whenText, ex?.kind ?? .at, true, scope)
        }
        return (ex?.whenText, ex?.kind ?? .at, false, scope)
    }

    /// First occurrence of a recurring task: the time of day is read on the day it applies to ("every monday at 9" means 09:00 Monday).
    func firstRecurring(_ rec: Recurrence, i: Intent, utterance: String, now: Date) -> Date? {
        let cal = resolver.calendar
        let sw = reading(i, utterance: utterance), text = sw.text
        var day = cal.startOfDay(for: now)
        for _ in 0..<400 {
            if rec.matches(day, calendar: cal) {
                let candidate: Date?
                // Words the resolver cannot place on this day ("every day") mean "no particular time": 09:00.
                if let t = text, let r = resolver.resolve(t, now: day.addingTimeInterval(-1), in: sw.scope) ?? resolver.resolve(t, now: day, in: sw.scope), cal.isDate(r.date, inSameDayAs: day) { candidate = r.date }
                else { candidate = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day) }
                if let c = candidate, c > now { return c }
            }
            guard let n = cal.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = n
        }
        return nil
    }

    /// The model proposes time words; they count only if the user actually said them. The model is never the clock.
    func resolveWhen(_ i: Intent, utterance: String, now: Date) -> (date: Date?, problem: Bool) {
        let sw = reading(i, utterance: utterance)
        guard let text = sw.text else { return (nil, false) }
        if let r = resolver.resolve(text, now: now, kind: sw.kind, in: sw.scope) { return (r.date, false) }
        return (nil, !sw.invented)
    }

    func firstFire(due: Date?, kind: DeadlineKind, now: Date, prefs: Preferences) -> Date {
        guard let d = due else { return now.addingTimeInterval(90 * 60 * prefs.cadenceMultiplier) }
        if kind == .by { return max(d.addingTimeInterval(-3600), now.addingTimeInterval(60)) }
        return d
    }

    func defaultNineAM(after now: Date) -> Date {
        let cal = resolver.calendar
        let today9 = cal.date(bySettingHour: 9, minute: 0, second: 0, of: cal.startOfDay(for: now))!
        return today9 > now ? today9 : cal.date(byAdding: .day, value: 1, to: today9)!
    }

    func doAdd(_ i: Intent, utterance: String, now: Date, prefs: Preferences, open: [TaskItem]) async throws -> Outcome {
        let addr = prefs.userAddress
        guard var title = i.title?.trimmed, !title.isEmpty, !TaskMatcher.tokens(title).isEmpty, Self.grounded(title, in: utterance) || title == "Wake up" && resolver.half(of: utterance) == .morning else {
            return Outcome(kind: .clarify, task: nil, line: "Remind you of what, \(addr)?")
        }
        // "Our SSL certificate, ping me on the 22nd to renew it": the name stands in front. Without one, "Renew it" would tell nobody anything later.
        if TitleCheck.isHollow(title) {
            guard let whole = TitleCheck.filled(title, from: utterance) else { return Outcome(kind: .clarify, task: nil, line: TitleCheck.question(title)) }
            title = whole
        }
        var (due, problem) = resolveWhen(i, utterance: utterance, now: now)
        let recurrence = i.recurrence.flatMap { Recurrence(spec: $0) }
        if let d = due, d <= now {
            return Outcome(kind: .clarify, task: nil, line: "\(Voice.describe(d, now: now, timeZone: tz).capitalizedFirst) is already behind us, \(addr); what time instead?")
        }
        if due == nil, !problem, title.range(of: #"^(?:\w+ )?timer\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            timerAsked = (title.lowercased(), TurnChannel.current, now.addingTimeInterval(pendingWindow))
            return Outcome(kind: .clarify, task: nil, line: "How long should the timer run, \(addr)?")
        }
        if due == nil, recurrence == nil, let cut = title.range(of: Self.halfATime.pattern, options: [.regularExpression, .caseInsensitive]) {
            let what = String(title[..<cut.lowerBound])
            timeAsked = (what, TurnChannel.current, now.addingTimeInterval(pendingWindow))
            return Outcome(kind: .clarify, task: nil, line: "At what time, \(addr)? \"\(what)\" is not on the list yet.")
        }
        // "At 27 o'clock": a time was meant. Without it nothing would ever ring, so it is asked for, and the answer completes the reminder.
        if due == nil, problem, recurrence == nil {
            timeAsked = (title, TurnChannel.current, now.addingTimeInterval(pendingWindow))
            return Outcome(kind: .clarify, task: nil, line: "I could not pin down the time, \(addr). When should that be? \"\(title)\" is not on the list yet.")
        }
        if let rec = recurrence {
            if case .every(let m) = rec { if due == nil { due = now.addingTimeInterval(Double(m) * 60) } }
            else { due = firstRecurring(rec, i: i, utterance: utterance, now: now) ?? defaultNineAM(after: now) }
            problem = false
        }
        for t in open {
            let sym = min(TaskMatcher.score(query: title, title: t.title), TaskMatcher.score(query: t.title, title: title))
            let sameDue = (t.due == nil && due == nil) || (t.due != nil && due != nil && abs(t.due!.timeIntervalSince(due!)) < 60)
            if sym >= 0.9, sameDue {
                return Outcome(kind: .duplicate, task: t, line: "\"\(t.title)\" is already on the list, \(addr). I am nothing if not thorough.")
            }
        }
        if MemoryPolicy.statesSecret(title) { return Outcome(kind: .refused, task: nil, line: MemoryPolicy.secretRefusal) }
        let spoken = spokenWhen(i, utterance: utterance)
        let kind: DeadlineKind = due != nil && Self.rings(title, in: utterance) ? .alarm : spoken.kind == .by ? .by : .at
        let task = TaskItem(title: title, due: due, dueText: spoken.text, kind: kind, priority: i.priority ?? 1,
                            recurrence: recurrence, createdAt: now)
        let state = ReminderState(taskId: task.id, nextFireAt: firstFire(due: due, kind: kind, now: now, prefs: prefs))
        try await store.commit([StoreChange(task: task, state: state,
            event: EventRecord(ts: now, kind: "created", taskId: task.id, payload: json(["title": title, "utterance": MemoryPolicy.forLog(utterance)])))])
        recordUndo(created: [task.id], now: now)
        let rung = try await clearRung(title, open: open, now: now)
        let vars = ["addr": addr, "title": title, "when": due.map { Voice.describe($0, now: now, timeZone: tz) } ?? "no deadline"]
        var line = Voice.fill(Voice.pick(due == nil ? Voice.addedUndated : Voice.added, next()), vars)
        if case .every(let m)? = recurrence { line += " It repeats \(Recurrence.words(minutes: m)) after you tick it off." }
        line += silence(state.nextFireAt, kind, now: now, prefs)
        if rung > 0 { line += " The \(title.lowercased()) that had already rung is off the list." }
        return Outcome(kind: .added, task: task, line: line)
    }

    /// A reminder set for a time at which nothing is said: when it will be. "" otherwise, and for alarms, which ring anyway.
    func silence(_ at: Date?, _ kind: DeadlineKind, now: Date, _ prefs: Preferences) -> String {
        guard kind != .alarm, let at else { return "" }
        if let p = prefs.pausedUntil, at < p { return " Reminders are paused until \(Voice.describe(p, now: now, timeZone: tz)), so I bring it up then." }
        guard prefs.inQuietHours(at, calendar: resolver.calendar), let end = resolver.calendar.nextDate(after: at, matching: DateComponents(hour: prefs.quietEndHour, minute: prefs.quietEndMinute), matchingPolicy: .nextTime) else { return "" }
        return " Quiet hours keep me silent until \(Voice.describe(end, now: now, timeZone: tz)), unless you turn them off."
    }

    /// Timers and alarms with no name of their own, once rung, only pile up: "cancel the timer" then asks which of four. A new one takes their place.
    private func clearRung(_ title: String, open: [TaskItem], now: Date) async throws -> Int {
        guard ["Timer", "Alarm", "Wake up"].contains(title) else { return 0 }
        let old = open.filter { $0.title == title && $0.recurrence == nil && ($0.due.map { $0 < now } ?? false) }
        for t in old {
            let state = try await store.state(for: t.id)
            var done = t; done.status = .done; done.completedAt = now; done.evidence = "rung"
            try await store.commit([StoreChange(task: done, removeState: t.id, event: EventRecord(ts: now, kind: "completed", taskId: t.id, payload: json(["evidence": "rung"])))])
            recordUndo(tasks: [t], states: state.map { [$0] } ?? [], now: now)
        }
        return old.count
    }

    /// The pending answer or the list we hold may be minutes old and another client may have changed the task. Always re-read.
    func freshOpen(_ t: TaskItem) async throws -> TaskItem? {
        guard let cur = try await store.task(id: t.id), cur.status == .open else { return nil }
        return cur
    }

    func recordUndo(tasks: [TaskItem] = [], states: [ReminderState] = [], created: [UUID] = [], memories: [MemoryItem] = [], now: Date) {
        var u = undo ?? Undo(restoreTasks: [], restoreStates: [], deleteCreated: [], expires: now)
        u.restoreMemories += memories
        u.restoreTasks += tasks; u.restoreStates += states; u.deleteCreated += created; u.expires = now.addingTimeInterval(undoWindow)
        undo = u
        let ids = created + tasks.map(\.id)
        if !ids.isEmpty { mention(ids, now: now); changeTurn = turn }
    }

    func doComplete(_ staleTask: TaskItem, evidence: String, now: Date, prefs: Preferences) async throws -> Outcome {
        guard let t = try await freshOpen(staleTask) else {
            return Outcome(kind: .notFound, task: nil, line: "That one is already settled, \(prefs.userAddress).")
        }
        let beforeState = try await store.state(for: t.id)
        var done = t
        done.status = .done; done.completedAt = now; done.evidence = MemoryPolicy.forLog(evidence)
        var changes = [StoreChange(task: done, removeState: t.id,
                                   event: EventRecord(ts: now, kind: "completed", taskId: t.id, payload: json(["evidence": MemoryPolicy.forLog(evidence)])))]
        var spawned: UUID?
        if let rec = t.recurrence, let due = t.due {
            var before: TaskItem?
            if springsForward(at: due) { before = try await store.allTasks().filter { $0.status == .done && $0.title == t.title && $0.recurrence == rec && ($0.due ?? due) < due }.max { ($0.due ?? due) < ($1.due ?? due) } }
            let time = timeMeant(t, before: before)
            var nextDue = rec.next(after: due, calendar: resolver.calendar, keeping: time)
            if case .every(let m) = rec { nextDue = now.addingTimeInterval(Double(m) * 60) }
            var guardCount = 0
            while let n = nextDue, n <= now, guardCount < 400 { nextDue = rec.next(after: n, calendar: resolver.calendar, keeping: time); guardCount += 1 }
            if let n = nextDue {
                let again = TaskItem(title: t.title, notes: t.notes, due: n, dueText: t.dueText, kind: t.kind, priority: t.priority, recurrence: rec, createdAt: now)
                spawned = again.id
                changes.append(StoreChange(task: again, state: ReminderState(taskId: again.id, nextFireAt: firstFire(due: n, kind: t.kind, now: now, prefs: prefs)),
                                           event: EventRecord(ts: now, kind: "created", taskId: again.id, payload: json(["recurring_from": t.id.uuidString]))))
            }
        }
        try await store.commit(changes)
        recordUndo(tasks: [t], states: beforeState.map { [$0] } ?? [], created: spawned.map { [$0] } ?? [], now: now)
        let line = Voice.fill(Voice.pick(Voice.completed, next()), ["title": t.title, "addr": prefs.userAddress])
        return Outcome(kind: .completed, task: done, line: line + (spawned != nil ? " It recurs, so I will be back." : ""))
    }

    func doDelete(_ staleTask: TaskItem, now: Date, prefs: Preferences) async throws -> Outcome {
        guard let t = try await freshOpen(staleTask) else {
            return Outcome(kind: .notFound, task: nil, line: "That one is already settled, \(prefs.userAddress).")
        }
        let beforeState = try await store.state(for: t.id)
        var gone = t; gone.status = .deleted
        try await store.commit([StoreChange(task: gone, removeState: t.id, event: EventRecord(ts: now, kind: "deleted", taskId: t.id))])
        recordUndo(tasks: [t], states: beforeState.map { [$0] } ?? [], now: now)
        return Outcome(kind: .deleted, task: gone, line: "\"\(t.title)\" deleted. Say \"undo\" if you have second thoughts, \(prefs.userAddress), or \(Trash.sentence("the reminder", t.title)) later.")
    }

    func doSnooze(_ staleTask: TaskItem, _ i: Intent, now: Date, prefs: Preferences) async throws -> Outcome {
        guard let t = try await freshOpen(staleTask) else {
            return Outcome(kind: .notFound, task: nil, line: "That one is already settled, \(prefs.userAddress).")
        }
        let beforeState = try await store.state(for: t.id)
        let mins = i.durationMin ?? 10
        let requested = now.addingTimeInterval(Double(mins) * 60)
        // Snoozing postpones; it must never make a task nag earlier than it already would.
        // One that has gone off, or is late, comes back when the user says.
        let started = (t.snoozedUntil ?? t.due).map { $0 <= now } ?? false || beforeState?.lastNagAt != nil
        // The time it has already: nothing is written, and nothing is claimed.
        if !started, let next = beforeState?.nextFireAt ?? t.due, abs(next.timeIntervalSince(requested)) < 60 {
            return Outcome(kind: .duplicate, task: t, line: "\"\(t.title)\" is already set for \(Voice.describe(next, now: now, timeZone: tz)), so nothing was changed.")
        }
        let until = started ? requested : max(requested, beforeState?.nextFireAt ?? t.snoozedUntil ?? t.due ?? requested)
        var s = t; s.snoozedUntil = until
        try await store.commit([StoreChange(task: s, state: ReminderState(taskId: t.id, level: 0, nextFireAt: until),
                                            event: EventRecord(ts: now, kind: "snoozed", taskId: t.id, payload: json(["minutes": String(mins)])))])
        recordUndo(tasks: [t], states: beforeState.map { [$0] } ?? [], now: now)
        if until > requested.addingTimeInterval(60) {
            return Outcome(kind: .snoozed, task: s, line: "\"\(t.title)\" is not due until \(Voice.describe(until, now: now, timeZone: tz)), \(prefs.userAddress), so I will leave it exactly there." + silence(until, t.kind, now: now, prefs))
        }
        let held = silence(until, t.kind, now: now, prefs)
        return Outcome(kind: .snoozed, task: s, line: "Snoozed \"\(t.title)\" \(mins >= 60 ? "until \(Voice.describe(until, now: now, timeZone: tz))" : "for \(mins) minute\(mins == 1 ? "" : "s")")." + (held.isEmpty ? " I will be back, \(prefs.userAddress). I am always back." : held))
    }

    func doReschedule(_ staleTask: TaskItem, _ i: Intent, utterance: String, now: Date, prefs: Preferences) async throws -> Outcome {
        guard let t = try await freshOpen(staleTask) else {
            return Outcome(kind: .notFound, task: nil, line: "That one is already settled, \(prefs.userAddress).")
        }
        var (due, problem) = resolveWhen(i, utterance: utterance, now: now)
        if let s = shifted(t, i, utterance: utterance, now: now) { due = s } else if let d = due { due = keepingTheRest(t, d, utterance: utterance, i, now: now) }
        guard let d = due, d > now else {
            return Outcome(kind: .clarify, task: t, line: problem ? "When do you mean, \(prefs.userAddress)?" : "To when, \(prefs.userAddress)?")
        }
        if t.recurrence != nil, shifted(t, i, utterance: utterance, now: now) != nil { return try await postponeOnce(t, to: d, now: now, prefs: prefs) }
        return try await move(t, to: d, dueText: spokenWhen(i, utterance: utterance).text, now: now, prefs: prefs)
    }

    /// "Push it by 30 minutes" is about this occurrence. The time of the series stays, so the next one comes when it always does.
    private func postponeOnce(_ t: TaskItem, to d: Date, now: Date, prefs: Preferences) async throws -> Outcome {
        let beforeState = try await store.state(for: t.id), fire = firstFire(due: d, kind: t.kind, now: now, prefs: prefs)
        var s = t; s.snoozedUntil = fire
        try await store.commit([StoreChange(task: s, state: ReminderState(taskId: t.id, level: 0, nextFireAt: fire),
                                            event: EventRecord(ts: now, kind: "snoozed", taskId: t.id, payload: json(["until": ISO8601DateFormatter().string(from: d)])))])
        recordUndo(tasks: [t], states: beforeState.map { [$0] } ?? [], now: now)
        return Outcome(kind: .rescheduled, task: s, line: "\"\(t.title)\" moved to \(Voice.describe(d, now: now, timeZone: tz)), this once. After that it keeps its usual time." + silence(fire, t.kind, now: now, prefs))
    }

    /// "By 30 minutes": from the task's own time, or from now when that has passed.
    func shifted(_ t: TaskItem, _ i: Intent, utterance: String, now: Date) -> Date? {
        guard let r = fallback.parse(utterance, now: now).first(where: { $0.op == .reschedule }), let w = r.when?.text, w.hasPrefix("by "), let l = TimeWords.firstLength(in: w)?.length, let due = t.due else { return nil }
        // A repeating one that was put off once already counts from there.
        let old = t.recurrence == nil ? due : max(due, t.snoozedUntil ?? due)
        let sign = w.hasSuffix(" earlier") ? -1 : 1
        guard let d = resolver.calendar.date(byAdding: DateComponents(month: sign * l.months, day: sign * l.days), to: max(old, now)) else { return nil }
        return d.addingTimeInterval(Double(sign) * l.seconds)
    }
    private static let saysDay = try! NSRegularExpression(pattern: #"\b(?:today|tonight|tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)day|week|weekend|month|in \d+ \w+|\d{1,2}(?:st|nd|rd|th)|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*|end of)\b"#, options: [.caseInsensitive])
    /// "Move it to 6" keeps the day of a task that is still ahead; "move it to Friday" keeps its hour.
    func keepingTheRest(_ t: TaskItem, _ d: Date, utterance: String, _ i: Intent, now: Date) -> Date {
        guard let old = t.due, let text = spokenWhen(i, utterance: utterance).text else { return d }
        let cal = resolver.calendar
        if !FallbackParser.hit(Self.saysDay, TimeWords(text).text) {
            guard old > now, let r = resolver.resolve(text, now: cal.startOfDay(for: old).addingTimeInterval(-1)), cal.isDate(r.date, inSameDayAs: old), r.date > now else { return d }
            return r.date
        }
        guard resolver.resolve(text, now: now)?.explicitTime == false else { return d }
        let c = cal.dateComponents([.hour, .minute], from: old)
        return cal.date(bySettingHour: c.hour ?? 9, minute: c.minute ?? 0, second: 0, of: d).flatMap { $0 > now ? $0 : nil } ?? d
    }

    /// Gives an open task a new time. A time in the past is refused.
    func move(_ t: TaskItem, to d: Date, dueText: String?, now: Date, prefs: Preferences) async throws -> Outcome {
        guard d > now else { return Outcome(kind: .clarify, task: t, line: "To when, \(prefs.userAddress)?") }
        // The time it has already is no postponement.
        if let old = t.due, abs(old.timeIntervalSince(d)) < 60, t.snoozedUntil == nil { return Outcome(kind: .duplicate, task: t, line: "\"\(t.title)\" is already set for \(Voice.describe(d, now: now, timeZone: tz)), so nothing was changed.") }
        let beforeState = try await store.state(for: t.id)
        var r = t; r.due = d; r.dueText = dueText; r.slipCount += 1; r.snoozedUntil = nil
        try await store.commit([StoreChange(task: r, state: ReminderState(taskId: t.id, level: 0, nextFireAt: firstFire(due: d, kind: t.kind, now: now, prefs: prefs)),
                                            event: EventRecord(ts: now, kind: "rescheduled", taskId: t.id, payload: json(["to": ISO8601DateFormatter().string(from: d), "slips": String(r.slipCount)])))])
        recordUndo(tasks: [t], states: beforeState.map { [$0] } ?? [], now: now)
        var line = "\"\(t.title)\" moved to \(Voice.describe(d, now: now, timeZone: tz))." + silence(firstFire(due: d, kind: t.kind, now: now, prefs: prefs), t.kind, now: now, prefs)
        if r.slipCount >= 3 { line += " That is postponement number \(r.slipCount), \(prefs.userAddress). Shall we break it down, or admit it is not happening?" }
        return Outcome(kind: .rescheduled, task: r, line: line)
    }

    static let undoneRepeat = "undone repeat"

    func doUndo(now: Date, prefs: Preferences) async throws -> Outcome {
        guard let u = undo, u.expires > now else {
            undo = nil
            return Outcome(kind: .clarify, task: nil, line: "There is nothing recent to undo, \(prefs.userAddress).")
        }
        var changes: [StoreChange] = []
        for id in u.deleteCreated {
            if var t = try await store.task(id: id) {
                t.status = .deleted
                // The next occurrence that "done" had made. The real one is back, so "restore" must never find this one.
                if t.recurrence != nil, u.restoreTasks.contains(where: { $0.title == t.title && $0.recurrence == t.recurrence }) { t.evidence = Self.undoneRepeat }
                changes.append(StoreChange(task: t, removeState: id, event: EventRecord(ts: now, kind: "undone", taskId: id)))
            }
        }
        // Earliest snapshot of a task must be applied last, so walk the record backwards.
        for t in u.restoreTasks.reversed() {
            let st = u.restoreStates.last { $0.taskId == t.id }
            changes.append(StoreChange(task: t, state: st, removeState: t.status == .deleted ? t.id : nil, event: EventRecord(ts: now, kind: "undone", taskId: t.id)))
        }
        for m in u.restoreMemories { changes.append(StoreChange(event: EventRecord(ts: now, kind: "undone", payload: json(["id": m.id.uuidString])), memory: m)) }
        try await store.commit(changes)
        undo = nil
        var removedTitles: [String] = []
        for id in u.deleteCreated { if let t = try await store.task(id: id) { removedTitles.append(t.title) } }
        let titles = u.restoreTasks.map(\.title) + u.restoreMemories.map(\.text)
        let total = titles.count + removedTitles.count
        let line: String
        if total > 1 { line = "Undone. \(total) things are back as they were, \(prefs.userAddress)." }
        else if let t = u.restoreTasks.first, t.status == .deleted { line = "Undone. \"\(t.title)\" is deleted again, \(prefs.userAddress)." }
        else if let t = titles.first { line = "Undone. \"\(t)\" is back as it was, \(prefs.userAddress)." }
        else if let t = removedTitles.first { line = "Undone. \"\(t)\" is removed again, \(prefs.userAddress)." }
        else { line = "Undone, \(prefs.userAddress)." }
        return Outcome(kind: .undone, task: u.restoreTasks.first, line: line)
    }

    // MARK: trash

    static let restoreRx = try! NSRegularExpression(pattern: #"^(restored?|undelete|on delete|recover|bring back)(?:\s+(.+?))??(?:\s+(?:from|out of)\s+(?:the\s+|my\s+)?(?:trash|bin))?$"#, options: [.caseInsensitive])

    /// "restore the tax filing": brings back a deleted task or a forgotten fact. Rules only. nil when the sentence is something else.
    func restore(_ utterance: String, now: Date, prefs: Preferences) async -> Reply? {
        let u = fallback.normalise(utterance)
        guard let m = Self.restoreRx.firstMatch(in: u, range: NSRange(u.startIndex..., in: u)) else { return nil }
        func g(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : (u as NSString).substring(with: m.range(at: i)) }
        let sure = ["restore", "undelete"].contains(g(1).lowercased()), query = g(2)
        func reply(_ o: Outcome) -> Reply { Reply(outcomes: [o], source: .fallback) }
        do {
            // "restore it": the last thing.
            if TaskMatcher.tokens(query).isEmpty { return sure ? reply(try await doUndo(now: now, prefs: prefs)) : nil }
            let gone = try await store.allTasks().filter { $0.status == .deleted && $0.evidence != Self.undoneRepeat } + store.trashedMemories().map { TaskItem(id: $0.id, title: $0.text, createdAt: $0.createdAt) }
            var chosen: TaskItem?
            let named = query.replacingOccurrences(of: #"(?i)^(?:the |my )?(?:reminder|task|memory|fact|to-?do)s? (?:about |to |that |of )?(?=\S)"#, with: "", options: .regularExpression)
            let want = Set(TaskMatcher.tokens(named)), full = want.isEmpty ? [] : gone.filter { want.isSubset(of: TaskMatcher.tokens($0.title)) }
            if g(1).lowercased() != "restored", full.isEmpty, !want.isEmpty, let there = try await store.openTasks().first(where: { want.isSubset(of: TaskMatcher.tokens($0.title)) }) {
                return reply(Outcome(kind: .notFound, task: nil, line: "\"\(there.title)\" is still on your list, \(prefs.userAddress); it was not deleted, so nothing was changed."))
            }
            switch TaskMatcher.decide(TaskMatcher.rank(query: query, tasks: full.isEmpty ? gone : full), confidence: 1) {
            case .none: break
            // Only some of the words fit: that may be another one, so it is asked about.
            case .unique(let t, _) where full.isEmpty: return reply(askToRestore([t], utterance, now, prefs))
            case .ambiguous(let c) where full.isEmpty: return reply(askToRestore(c, utterance, now, prefs))
            case .unique(let t, _): chosen = t
            case .ambiguous(let c):
                // The same words deleted twice are one thing to the user: the one deleted last. Events come newest first.
                if Set(c.map { $0.title.lowercased() }).count == 1 {
                    let log = try await store.events(limit: 1000)
                    func gone(_ t: TaskItem) -> Date { log.first { $0.taskId == t.id && $0.kind == "deleted" }?.ts ?? t.createdAt }
                    chosen = c.max { gone($0) < gone($1) }
                } else {
                    return reply(askToRestore(c, utterance, now, prefs))
                }
            }
            if let chosen { undo = nil; return reply(try await doRestore(chosen, now: now, prefs: prefs)) }
            // "restore the database tomorrow at 5" may be a request of another kind.
            guard sure, resolver.extract(from: u).whenText == nil else { return nil }
            return reply(Outcome(kind: .notFound, task: nil, line: "There is nothing like \"\(query)\" in the trash, \(prefs.userAddress)."))
        } catch { return reply(Outcome(kind: .refused, task: nil, line: "I could not read the trash, \(prefs.userAddress), so nothing was changed. Please try again.")) }
    }

    private func askToRestore(_ c: [TaskItem], _ utterance: String, _ now: Date, _ prefs: Preferences) -> Outcome {
        undo = nil
        pending = Pending(kind: .restore, candidates: c, intent: Intent(op: .undo), utterance: utterance, expires: now.addingTimeInterval(pendingWindow))
        return Outcome(kind: .askWhich, task: nil, line: question(for: .restore, c, addr: prefs.userAddress))
    }

    func doRestore(_ t: TaskItem, now: Date, prefs: Preferences) async throws -> Outcome {
        let line = "\"\(t.title)\" is back, \(prefs.userAddress)."
        if let m = try await store.trashedMemories().first(where: { $0.id == t.id }) {
            try await store.commit([StoreChange(event: EventRecord(ts: now, kind: "restored", payload: json(["id": m.id.uuidString])), memory: m)])
            return Outcome(kind: .undone, task: nil, line: line)
        }
        guard var back = try await store.task(id: t.id), back.status == .deleted else { return Outcome(kind: .notFound, task: nil, line: "That one is not in the trash, \(prefs.userAddress).") }
        if back.completedAt != nil {      // it was finished before it went to the trash
            let was = back
            back.status = .done
            try await store.commit([StoreChange(task: back, event: EventRecord(ts: now, kind: "restored", taskId: back.id))])
            recordUndo(tasks: [was], now: now)
            return Outcome(kind: .undone, task: back, line: line)
        }
        let was = back
        back.status = .open; back.snoozedUntil = nil
        // A time that has passed does not go off the moment the task is back.
        let fire = max(firstFire(due: back.due, kind: back.kind, now: now, prefs: prefs), now.addingTimeInterval(600))
        try await store.commit([StoreChange(task: back, state: ReminderState(taskId: back.id, nextFireAt: fire), event: EventRecord(ts: now, kind: "restored", taskId: back.id))])
        recordUndo(tasks: [was], now: now)
        return Outcome(kind: .undone, task: back, line: line)
    }

    func doForget(_ id: UUID, now: Date, prefs: Preferences) async throws -> Outcome {
        guard let m = try await store.memories().first(where: { $0.id == id }) else { return Outcome(kind: .notFound, task: nil, line: "I no longer have that memory, \(prefs.userAddress).") }
        try await store.commit([StoreChange(event: EventRecord(ts: now, kind: "forgot", payload: json(["id": id.uuidString])), removeMemory: id)])
        recordUndo(memories: [m], now: now)
        return Outcome(kind: .forgotten, task: nil, line: "Forgotten: \"\(m.text)\". It stays in the trash for \(Int(Trash.days)) days, \(prefs.userAddress): say \"undo\" or \(Trash.sentence("the memory", m.text)). Old backups keep it up to 14 days longer.")
    }

    // MARK: memory

    static let maxFacts = 100

    func doRemember(_ i: Intent, utterance: String, now: Date, prefs: Preferences) async throws -> Outcome {
        let addr = prefs.userAddress
        guard var fact = i.fact?.trimmed, fact.count >= 3 else { return Outcome(kind: .clarify, task: nil, line: "Remember what, \(addr)?") }
        fact = fact.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        let said = Self.normTokens(utterance), want = Self.normTokens(fact).filter { $0.count > 2 }
        if !want.isEmpty, Double(want.intersection(said).count) / Double(want.count) < 0.6 {
            return Outcome(kind: .clarify, task: nil, line: "What should I remember, \(addr)?")
        }
        if fact.contains(where: { "{}[]<>".contains($0) }) || fact.count > 200 {
            return Outcome(kind: .refused, task: nil, line: "That is too long or too odd to file, \(addr).")
        }
        if MemoryPolicy.looksSecret(fact) {
            return Outcome(kind: .refused, task: nil, line: "I will not keep passwords, keys or long numbers, \(addr).")
        }
        if MemoryPolicy.isAssistantDirected(fact) {
            return Outcome(kind: .refused, task: nil, line: "I keep facts about you, \(addr), not orders for me.")
        }
        let existing = try await store.memories()
        if existing.count >= Self.maxFacts {
            return Outcome(kind: .refused, task: nil, line: "My memory is full at \(Self.maxFacts) facts, \(addr), so ask me to forget something first.")
        }
        // The same words in the same order: "Priya reports to Rahul" is not "Rahul reports to Priya", and "off" is not "on".
        func inOrder(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !["a", "an", "the"].contains($0) } }
        for m in existing where inOrder(fact) == inOrder(m.text) && !inOrder(fact).isEmpty || inOrder(fact).isEmpty && min(TaskMatcher.score(query: fact, title: m.text), TaskMatcher.score(query: m.text, title: fact)) >= 0.9 {
            return Outcome(kind: .duplicate, task: nil, line: "I already know that, \(addr): \"\(m.text)\".")
        }
        let item = MemoryItem(text: fact, createdAt: now)
        try await store.commit([StoreChange(event: EventRecord(ts: now, kind: "remembered", payload: json(["id": item.id.uuidString])), memory: item)])
        return Outcome(kind: .remembered, task: nil, line: "Noted, \(addr): \"\(fact)\".")
    }

    /// The remembered facts, read out. No model.
    public func everythingRemembered() async -> String {
        guard let prefs = try? await store.preferences() else { return "I could not read my memory." }
        return (try? await doRecall(prefs: prefs).line) ?? "I could not read my memory, \(prefs.userAddress)."
    }
    func doRecall(prefs: Preferences) async throws -> Outcome {
        let all = try await store.memories()
        if all.isEmpty { return Outcome(kind: .recalled, task: nil, line: "Nothing yet, \(prefs.userAddress). Tell me \"remember that ...\" and I will keep it.") }
        let shown = all.suffix(8).map(\.text)
        var line = "Here is what I know, \(prefs.userAddress): " + shown.joined(separator: "; ") + "."
        if all.count > shown.count { line += " Plus \(all.count - shown.count) older." }
        return Outcome(kind: .recalled, task: nil, line: line)
    }

    func doForgetFact(_ i: Intent, utterance: String, now: Date, prefs: Preferences, open: [TaskItem], refs: [String: TaskItem], hint: String?) async throws -> [Outcome] {
        let addr = prefs.userAddress
        let all = try await store.memories()
        var query = (i.fact ?? "").trimmed
        // The words must be the user's own, like everything else the model hands back.
        if !query.isEmpty && !Self.grounded(query, in: utterance) { query = "" }
        guard !query.isEmpty else { return [Outcome(kind: .clarify, task: nil, line: "Forget what, \(addr)?")] }
        let asFacts = all.map { TaskItem(id: $0.id, title: $0.text, createdAt: $0.createdAt) }
        let factDecision = TaskMatcher.decide(TaskMatcher.rank(query: query, tasks: asFacts), confidence: 1)
        let taskDecision = TaskMatcher.decide(TaskMatcher.rank(query: query, tasks: open), confidence: 1)
        var factHit = false, taskHit = false
        if case .none = factDecision {} else { factHit = true }
        if case .none = taskDecision {} else { taskHit = true }
        // "What I told you about ..." is something remembered, also when a task shares a word with it.
        if factHit, utterance.range(of: #"\bwhat i (?:told you|said|asked you to remember)\b|\bfrom (?:your )?memory\b|\byou remember\b"#, options: [.regularExpression, .caseInsensitive]) != nil { taskHit = false }
        if taskHit && factHit {
            return [Outcome(kind: .clarify, task: nil, line: "Do you mean a task or something I remember, \(addr)?")]
        }
        if taskHit {   // it was a task all along: the normal confirmed deletion
            var d = i; d.op = .delete; d.targetQuote = query; d.fact = nil
            return await apply(d, utterance: utterance, now: now, prefs: prefs, open: open, refs: refs, hint: hint)
        }
        switch factDecision {
        case .unique(let t, _):
            return [askToRemove(.forget, t, i, utterance: utterance, now: now, prefs: prefs)]
        case .ambiguous(let c):
            let top = Array(c.prefix(3))
            pending = Pending(kind: .forget, candidates: top, intent: i, utterance: utterance, expires: now.addingTimeInterval(pendingWindow))
            return [Outcome(kind: .askWhich, task: nil, line: question(for: .forget, top, addr: addr))]
        case .none:
            return [Outcome(kind: .notFound, task: nil, line: "I have no memory like that, \(addr).")]
        }
    }

    func doQuery(_ i: Intent, utterance: String, now: Date, prefs: Preferences, open: [TaskItem]) async -> Outcome {
        var list = open
        var filter: String?
        if let span = resolver.span(of: utterance, now: now) ?? i.when?.text.flatMap({ resolver.span(of: $0, now: now) }) {
            list = open.filter { t in t.due.map { $0 >= span.start && $0 < span.end } ?? false }
            filter = i.when?.text ?? resolver.extract(from: utterance).whenText ?? "then"
        }
        list.sort { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        let addr = prefs.userAddress
        if list.isEmpty {
            return Outcome(kind: .listed, task: nil, line: filter == nil ? "Nothing on the list, \(addr). Either you are very efficient or very forgetful." : "Nothing due \(filter!), \(addr).")
        }
        if NextUp.asks(utterance), let n = NextUp.pick(list, now: now, zone: tz) {
            focus = Focus(ids: [n.task.id], at: now, turn: turn)
            var out = Outcome(kind: .listed, task: nil, line: n.line)
            out.listed = [n.task]; out.listedCut = list.count > 1
            return out
        }
        focus = Focus(ids: list.map(\.id), at: now, turn: turn)
        let overdue = list.filter { ($0.effectiveDue ?? .distantFuture) < now }.count
        let items = list.prefix(5).map { t -> String in
            t.due.map { "\(t.title), \(Voice.describe($0, now: now, timeZone: tz))" } ?? t.title
        }
        var line = "You have \(list.count) open: " + items.joined(separator: "; ") + "."
        if list.count > 5 { line += " Plus \(list.count - 5) more." }
        if overdue > 0 { line += " \(overdue) overdue, \(addr). I will not name names. Several of them are yours." }
        var out = Outcome(kind: .listed, task: nil, line: line)
        out.listed = Array(list.prefix(5)); out.listedCut = list.count > 5
        return out
    }

    // MARK: reminders

    public func tick() async -> [Nag] {
        // The timer, the wake observer and tests may all call tick(). Only one runs at a time, so a nag cannot fire twice.
        if ticking { return [] }
        ticking = true
        defer { ticking = false }
        let now = clock.now()
        // Settings that cannot be read may hold quiet hours, a pause or the gentle tone: all three count as on, and only an alarm still rings.
        let read = try? await store.preferences()
        var prefs = read ?? Preferences()
        if read == nil { prefs.mercy = true }
        let quiet = read == nil || prefs.inQuietHours(now, calendar: resolver.calendar)
        guard let states = try? await store.dueStates(upTo: now), !states.isEmpty else { return [] }
        var due: [(TaskItem, ReminderState)] = []
        for s in states {
            guard let t = try? await store.task(id: s.taskId), t.status == .open else { continue }
            if let sn = t.snoozedUntil, sn > now { continue }
            if quiet, !ringsNow(t, now: now) { continue }
            due.append((t, s))
        }
        guard !due.isEmpty else { return [] }
        let oldestOverdue = due.compactMap { $0.1.nextFireAt }.min().map { now.timeIntervalSince($0) } ?? 0
        let collapse = due.count >= 3 || (due.count >= 2 && oldestOverdue > 15 * 60)
        var nags: [Nag] = []
        var firedTitles: [(TaskItem, Int)] = []
        let ordered = due.sorted { ($0.1.nextFireAt ?? now) < ($1.1.nextFireAt ?? now) }
        for (idx, (t, s)) in ordered.enumerated() {
            let level = prefs.mercy ? min(1, s.level) : s.level
            var ns = s
            ns.lastNagAt = now
            ns.ignoredCount += 1
            let ladder: [Double] = [10, 15, 20, 30]
            var mins = ladder[min(3, s.level)] * prefs.cadenceMultiplier * (prefs.mercy ? 2 : 1)
            if t.due == nil { mins = max(mins, 90 * prefs.cadenceMultiplier) }
            let stagger = (collapse && idx > 0) ? Double(idx) * 180 : 0
            ns.nextFireAt = now.addingTimeInterval(mins * 60 + stagger)
            if let r = nextRing(t, after: now), let n = ns.nextFireAt, r < n { ns.nextFireAt = r }
            ns.level = min(prefs.mercy ? 1 : 3, s.level + 1)
            // Atomic: only the writer that still sees the state it read, for a task that is still open, gets to nag.
            let won = (try? await store.advanceState(ns, expecting: s.nextFireAt, event: EventRecord(ts: now, kind: "nagged", taskId: t.id, payload: json(["level": String(level)])))) ?? false
            if won { firedTitles.append((t, level)) }
        }
        guard !firedTitles.isEmpty else { return [] }
        let ringing = collapse ? firedTitles.filter { ringsNow($0.0, now: now) } : []
        let backlog = collapse ? firedTitles.filter { f in !ringing.contains { $0.0.id == f.0.id } } : []
        if let (t, level) = backlog.first {
            let line = await persona.nagLine(for: t, level: level, prefs: prefs, collapsedCount: backlog.count)
            nags.append(Nag(taskId: t.id, title: t.title, level: level, line: line, collapsedCount: backlog.count, firedAt: now, rings: backlog.contains { $0.0.kind == .alarm }))
            lastNagged = t.id
        }
        for (t, level) in collapse ? ringing : firedTitles {
            let line = await persona.nagLine(for: t, level: level, prefs: prefs, collapsedCount: 1)
            nags.append(Nag(taskId: t.id, title: t.title, level: level, line: line, collapsedCount: 1, firedAt: now, rings: t.kind == .alarm))
            lastNagged = t.id
        }
        return nags
    }

    // MARK: helpers

    func json(_ d: [String: String]) -> String {
        (try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

extension Array { var only: Element? { count == 1 ? first : nil } }
extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Template-only persona: instant, offline, always acceptable. The model-backed persona wraps this as a fallback.
public struct TemplatePersona: PersonaSource {
    let counter = Counter()
    public init() {}
    final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
    }
    public func nagLine(for task: TaskItem, level: Int, prefs: Preferences, collapsedCount: Int) async -> String {
        let t = Voice.nagTemplate(level: level, mercy: prefs.mercy || task.due == nil, collapsedCount: collapsedCount, index: counter.next())
        return Voice.fill(t, ["title": task.title, "addr": prefs.userAddress, "n": String(collapsedCount)])
    }
}
