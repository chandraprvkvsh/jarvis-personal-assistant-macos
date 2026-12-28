import Foundation
import ConsoleCore
import JarvisCommands
import JarvisCore
import JarvisScheduler
import KitVoice

/// "The second one is done", "move that one to Friday", "delete both": sentences about reminders that Jarvis has just named. Rules on the
/// whole sentence, no model. The words only point; what is changed is the stored id, and a stored title is never read as words of the user.
/// When it is not clear which one, Jarvis asks.
public final class DialogueDesk: UtteranceRouter, @unchecked Sendable {
    public let dialogue: Dialogue
    private let runtime: Runtime
    private let resolver: TimeResolver
    private let lock = NSLock()
    /// Reminders fired when the last list was read: after a new one, "it" is that one.
    private var nags = 0
    /// The turn was answered here.
    private var mine = false
    /// ... by reading an item of the list again.
    private var picked = false
    /// Where the open question was asked. The other channel cannot answer it.
    private var asked = TurnChannel.typed
    /// A typed deletion that waits for a typed yes.
    private var removal: (ids: [UUID], turn: Int, until: Date)?

    static let gone = "All right. Nothing was changed."
    static let toWhen = "To when?"
    static let noTime = "I could not read that time. Nothing was changed."

    init(runtime: Runtime, dialogue: Dialogue = Dialogue()) {
        self.runtime = runtime; self.dialogue = dialogue; resolver = TimeResolver(timeZone: runtime.options.timeZone)
    }

    // MARK: what the sentence asks

    enum Verb: String { case done, delete, move, pick }
    struct Request: Equatable { var verb: Verb; var which: String; var time: String? }

    private static let one = #"(?:one|task|reminder|item)"#
    private static let nth = #"(?:first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|last|\d{1,2}(?:st|nd|rd|th))"#
    static let pointer = #"(?:it|(?:that|this)(?: "# + one + #")?|both(?: (?:of )?(?:them|(?:the |my |those |these )?(?:tasks|reminders|items|ones)|those|these))?|the (?:"# + nth + #"|other)(?: "# + one + #")?|"# + nth + " " + one + #"|number \w+)"#
    private static let forms: [(Verb, Rx)] = [
        (.done, Rx("^(?:mark|tick|check) (" + pointer + ") (?:off|(?:as )?(?:done|complete|completed|finished))$")),
        (.done, Rx("^(?:complete|completed|finish|finished|tick off|check off|i (?:did|finished|have done|have finished)) (" + pointer + ")$")),
        (.done, Rx("^(" + pointer + ") (?:is|are) (?:already )?(?:done|finished|complete|completed)$")),
        (.delete, Rx("^(?:delete|remove|erase|drop|cancel) (" + pointer + ")$")),
        (.move, Rx("^(?:move|moved|push|shift|postpone|reschedule|snooze|bump|delay|change) (" + pointer + ")(?: (?:to |until |till |for |by |at |on )?(.+))?$")),
        (.pick, Rx("^(?:what (?:is|about) |what's |read (?:me )?)?(" + pointer + ")$")),
    ]
    static func parse(_ text: String) -> Request? {
        let t = text.lowercased()
        for (verb, rx) in forms { if let g = rx.groups(t), let which = g[1] { return Request(verb: verb, which: which, time: g.count > 2 ? g[2] : nil) } }
        return nil
    }
    private static let bare: Set<String> = ["it", "that", "this", "that one", "this one"]

    // MARK: the turn

    public func route(_ raw: String) async -> RoutedReply? {
        let r = await respond(raw)
        lock.withLock { mine = r != nil }
        return r
    }

    private func respond(_ raw: String) async -> RoutedReply? {
        // The recogniser writes "6 p.m.".
        let text = SpokenForms.plain(raw).text.replacingOccurrences(of: #"(?i)\b([ap])\.\s?m\b\.?"#, with: "$1m", options: .regularExpression)
        guard !text.isEmpty, text.count <= 160 else { return nil }
        if let r = await answerRemoval(text, raw) { return r }
        if let r = await answerQuestion(text, raw) { return r }
        guard let q = Self.parse(text), dialogue.hasList else { return nil }
        if Self.bare.contains(q.which) {
            // Not right after a list, "it" is the last change or the last reminder: others know that one.
            guard dialogue.justListed, runtime.nagTotal == lock.withLock({ nags }), q.verb != .pick else { return nil }
        } else if q.which.contains("last"), !dialogue.justListed { return nil       // the last thing logged, perhaps
        } else if q.verb == .pick, runtime.replyHistory().last?.reply.outcomes.contains(where: { $0.kind == .askWhich }) == true, !dialogue.justListed { return nil }      // the answer to somebody else's question
        // "Change the first one to 500" is about an expense.
        if text.lowercased().hasPrefix("change "), let t = q.time, NewTime.resolve(t, old: nil, now: runtime.clock.now(), resolver: resolver) == nil { return nil }
        switch dialogue.resolve(q.which, kinds: [.task]) {
        case .none: return nil
        case .items(let found): return await perform(q.verb, found.compactMap { UUID(uuidString: $0.id) }, q.time, raw)
        case .ask(let line):
            // An old list says nothing any more: then this is an ordinary sentence.
            guard dialogue.resolve("the first one").items != nil else { return nil }
            return ask("which", line, ["verb": q.verb.rawValue, "time": q.time ?? ""])
        }
    }

    /// Told about every reply of the runtime: what it named can be pointed at.
    func noteReply(_ r: Reply) {
        let (ours, again) = lock.withLock { () -> (Bool, Bool) in nags = runtime.nagTotal; defer { mine = false; picked = false }; return (mine, picked) }
        guard !r.privateInput else { return dialogue.listIsOver() }
        let list = r.outcomes.flatMap(\.listed)
        if !list.isEmpty { return dialogue.named(list.map(Self.referent), listed: true, cut: r.outcomes.contains(where: \.listedCut)) }
        let changed = r.outcomes.filter { $0.kind != .needsApproval }.compactMap(\.task)
        // Any other answer may have read out items we do not know. "The second one" could then mean one of those.
        if changed.isEmpty, !ours { return dialogue.listIsOver() }
        dialogue.named(changed.map(Self.referent), listed: false, picked: again)
    }
    private static func referent(_ t: TaskItem) -> Referent { Referent(.task, id: t.id.uuidString, name: t.title) }

    // MARK: questions

    private var named: Bool { DoorTurn.current?.trigger != .followUp }

    private func ask(_ slot: String, _ line: String, _ known: [String: String]) -> RoutedReply {
        lock.withLock { asked = TurnChannel.current }
        dialogue.with { c, at in c.ask(PendingQuestion(owner: "tasks", slot: slot, text: line, known: known), at: at) }
        return RoutedReply(lines: [line], asksBack: true)
    }
    /// The question has been read out, and the microphone listens for the answer.
    public func questionEnded() { dialogue.with { c, at in c.questionEnded(at: at) } }
    /// Nobody answered in time: what to say about it, once.
    public func unanswered() -> String? { dialogue.with { c, at in c.pending != nil && lock.withLock({ asked }) == .spoken ? c.expire(at: at) : nil } }

    private func answerQuestion(_ text: String, _ raw: String) async -> RoutedReply? {
        guard let q = dialogue.with({ c, _ in c.pending }), q.owner == "tasks" else { return nil }
        guard lock.withLock({ asked }) == TurnChannel.current else { return nil }
        let value: String?
        if q.slot == "which" {
            let picked = Rx("^(?:i (?:mean|meant) )?(" + Self.pointer + ")$").groups(text)?[1]
            value = picked.flatMap { p in dialogue.resolve(p, kinds: [.task]).items?.map(\.id).joined(separator: ",") }
        } else {
            let t = Rx("^(?:to|until|till|for|by|at|on) ").removing(from: text)
            value = NewTime.resolve(t, old: nil, now: runtime.clock.now(), resolver: resolver) == nil ? nil : t
        }
        // A sentence of its own is not the answer, also without the name.
        let isNew = named || Self.parse(text) != nil && value == nil
        let answer: PendingAnswer<String> = dialogue.with { c, at in c.answer(text, value: value, named: isNew, at: min(at, DoorTurn.current?.startedAt ?? at)) }
        switch answer {
        case .notWaiting: return nil
        case .retry(let line): return RoutedReply(lines: [line], asksBack: true)
        case .dropped(let line), .cancelled(let line): return RoutedReply(lines: [line])
        case .filled(let v, let q):
            guard let verb = Verb(rawValue: q.known["verb"] ?? "") else { return nil }
            let ids = (q.slot == "which" ? v : q.known["ids"] ?? "").split(separator: ",").compactMap { UUID(uuidString: String($0)) }
            return await perform(verb, ids, q.slot == "which" ? q.known["time"].flatMap { $0.isEmpty ? nil : $0 } : v, raw)
        }
    }

    /// "Undo" while something waits for an answer. true: something did.
    func dropQuestion() -> Bool {
        let waited = lock.withLock { () -> Bool in defer { removal = nil }; return removal != nil }
        return dialogue.with { c, at in
            guard c.pending?.owner == "tasks" else { return waited }
            _ = c.answer("", value: String?.none, named: true, at: at) as PendingAnswer<String>; return true
        }
    }
    private func answerRemoval(_ text: String, _ raw: String) async -> RoutedReply? {
        guard let w = lock.withLock({ () -> (ids: [UUID], turn: Int, until: Date)? in defer { removal = nil }; return removal }) else { return nil }
        let now = runtime.clock.now(), op = FallbackParser(resolver: resolver).parse(text, now: now).first?.op
        let plain = op == .confirm ? true : op == .deny ? false : [text, raw].lazy.compactMap { SpokenAnswer.read($0, to: self.runtime.replyHistory().last?.reply.lines.last ?? "") }.first
        guard w.turn + 1 == runtime.turns, w.until > now, let plain else { return nil }
        if TurnChannel.current == .spoken { lock.withLock { removal = (w.ids, runtime.turns, w.until) }; return RoutedReply(lines: ["That was asked on screen, so it is answered there."]) }
        return plain ? await run(w.ids.map { .delete($0) }, raw) : RoutedReply(lines: [Self.gone])
    }

    // MARK: doing it

    func askToDelete(_ tasks: [TaskItem], _ raw: String) async -> RoutedReply {
        lock.withLock { mine = true }
        // The spoken question is cut when it is long, so several names are said before it.
        guard TurnChannel.current == .spoken, tasks.count > 1, let approvals = TurnApprovals.current else { return await perform(.delete, tasks.map(\.id), nil, raw) }
        let changes = tasks.map { TaskChange.delete($0.id) }, named = tasks.allSatisfy { !TaskMatcher.tokens($0.title).isEmpty }
        approvals.add(RoutedApproval(preview: "Shall I delete those \(tasks.count) reminders", digest: ["delete"] + tasks.flatMap { [$0.id.uuidString, $0.title] }, recoverable: named) { [weak self] in
            await self?.run(changes, raw).lines.joined(separator: " ") ?? ""
        })
        var r = RoutedReply(lines: ["That is \(tasks.count) reminders: " + tasks.map { "\"\($0.title)\"" }.joined(separator: ", ") + "."])
        r.brief = SpokenBrief.names(tasks).map { "That is \(tasks.count) reminders: \($0)." }
        return r
    }

    private func perform(_ verb: Verb, _ ids: [UUID], _ time: String?, _ raw: String) async -> RoutedReply {
        var tasks: [TaskItem] = []
        for id in ids { if let t = try? await runtime.store.task(id: id) { tasks.append(t) } }
        guard !tasks.isEmpty, tasks.count == ids.count else { return RoutedReply(lines: ["I no longer have that one. Nothing was changed."]) }
        if verb != .pick, let closed = tasks.first(where: { $0.status != .open }) { return RoutedReply(lines: ["\"\(closed.title)\" is already settled. Nothing was changed."]) }
        let now = runtime.clock.now(), names = tasks.map { "\"\($0.title)\"" }.joined(separator: " and ")
        switch verb {
        case .pick:
            lock.withLock { picked = true }
            let lines = tasks.map { t in "\"\(t.title)\"" + (t.due.map { ", " + Voice.describe($0, now: now, timeZone: runtime.options.timeZone) } ?? "") + (t.status == .open ? "" : ", already settled") }
            return RoutedReply(lines: [lines.joined(separator: "; ") + "."], about: tasks)
        case .done: return await run(tasks.map { .complete($0.id) }, raw)
        case .delete:
            if TurnChannel.current == .spoken {
                let changes = tasks.map { TaskChange.delete($0.id) }
                // What "restore ..." could not find by its name keeps the button.
                let named = tasks.allSatisfy { !TaskMatcher.tokens($0.title).isEmpty }
                TurnApprovals.current?.add(RoutedApproval(preview: tasks.count == 1 ? "Shall I delete \(names)" : "Shall I delete \(tasks.count == 2 ? "both" : "all \(tasks.count)") of them", digest: ["delete"] + tasks.flatMap { [$0.id.uuidString, $0.title] }, recoverable: named) { [weak self] in
                    await self?.run(changes, raw).lines.joined(separator: " ") ?? ""
                })
                var r = RoutedReply(lines: [TurnApprovals.current == nil ? "That needs your approval in the app. Nothing was changed."
                    // The question is cut at 90 characters, so several names are said before it.
                    : tasks.count == 1 ? "Let me read it back." : "That is \(tasks.count) reminders: \(names)."])
                if TurnApprovals.current != nil { r.brief = SpokenBrief.names(tasks).map { "That is \(tasks.count) reminders: \($0)." } }
                return r
            }
            lock.withLock { removal = (tasks.map(\.id), runtime.turns, now.addingTimeInterval(60)) }
            var r = RoutedReply(lines: ["Delete \(names)?"], asksBack: true)
            r.brief = SpokenBrief.names(tasks).map { "Delete \(tasks.count) reminders: \($0)?" }
            return r
        case .move:
            guard let time else { return ask("when", Self.toWhen, ["verb": verb.rawValue, "ids": ids.map(\.uuidString).joined(separator: ",")]) }
            var changes: [TaskChange] = []
            for t in tasks {
                guard let d = NewTime.resolve(time, old: t.due, now: now, resolver: resolver) else { return RoutedReply(lines: [Self.noTime]) }
                guard d > now else { return RoutedReply(lines: ["That time is already behind us, so nothing was changed."]) }
                changes.append(.reschedule(t.id, to: d))
            }
            return await run(changes, raw)
        }
    }

    private func run(_ changes: [TaskChange], _ raw: String) async -> RoutedReply {
        let r = await runtime.pipeline.run(changes.count == 1 ? changes[0] : .several(changes), words: raw)
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        TurnReport.current?.keepBrief(of: r)
        var x = RoutedReply(lines: r.lines, about: r.outcomes.compactMap(\.task))
        if r.aloud != r.lines { x.brief = r.aloud.joined(separator: " ") }
        return x
    }
}
