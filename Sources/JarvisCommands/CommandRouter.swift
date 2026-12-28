import Foundation
import KitVoice

/// One sentence and what is known about how it came in.
public struct CommandTurn: Sendable {
    public var text: String
    public var context: CommandContext
    /// Start of the first word, on the router's clock. nil for typed words.
    public var startedAt: TimeInterval?
    /// The least certain word. nil = unknown: then a spoken "yes" does not count.
    public var confidence: Double?
    /// nil = unknown.
    public var inCall: Bool?
    public var spokenApprovals: Bool
    public init(text: String, context: CommandContext, startedAt: TimeInterval? = nil, confidence: Double? = nil, inCall: Bool? = nil, spokenApprovals: Bool = true) {
        self.text = text; self.context = context; self.startedAt = startedAt; self.confidence = confidence; self.inCall = inCall; self.spokenApprovals = spokenApprovals
    }
}

public struct CommandReply: Equatable, Sendable {
    public var id: String, spoken: String, screen: String, asks: Bool
}

public actor CommandRouter {
    public static let standard: [any Command] = [HelpCommands(), SafetyCommands(), SettingsCommands(), SystemCommands(), HealthCommands()]
    static let memory: TimeInterval = 600
    static let minConfidence = 0.5
    static let left = "I left it as it was."
    static let unclear = "I did not catch that clearly. Say it again, please?"
    static let nothingAsked = "I am not waiting for a yes. Please say again what you want."
    static let nameFirst = "It is noisy here. Please say my name first, and then your answer."

    private struct Question { let plan: CommandPlan; let askedAt: TimeInterval; let until: TimeInterval; var misses = 0; let typed: Bool }

    private let commands: [any Command]
    private let host: any CommandHost
    private let now: @Sendable () -> TimeInterval
    private var question: Question?
    /// The last sentence was answered here, so a bare "yes" now is not for the others, who may still be waiting for one before they delete something.
    private var mine = false
    private let dialogue: Dialogue
    /// The way back of the newest action, when it was one of these commands. `dialogue` knows whether it still is, and for how long.
    private var undo: (what: CommandUndo, plan: CommandPlan)?
    /// The last thing that happened was an "undo": a second one finds nothing, and nothing older.
    private var undone = false
    private var follow: (command: any Command, until: TimeInterval)?

    /// `now` must be the clock that stamps spoken words.
    public init(commands: [any Command] = CommandRouter.standard, host: any CommandHost, dialogue: Dialogue? = nil, now: @escaping @Sendable () -> TimeInterval) {
        self.commands = commands; self.host = host; self.now = now; self.dialogue = dialogue ?? Dialogue(now: now)
    }

    /// Forget the question, the undo and the list being read.
    ///  What was done last cannot be taken back any more, and "undo" must not reach something older instead.
    public func forget() { undone = undone || undo != nil; question = nil; undo = nil; follow = nil; dialogue.clear() }

    /// This sentence goes to somebody else without being looked at here: our question is over, and the next "yes" is theirs. What was done
    /// here can still be undone.
    public func leaveToOthers() { question = nil; follow = nil; mine = false }

    /// nil = not a command: the sentence goes on to the others, and a list that was being read is over. What was done here can still be undone
    /// until somebody else changes something.
    public func handle(_ t: CommandTurn) async -> CommandReply? {
        let r = await respond(t)
        mine = r != nil
        return r
    }

    private func respond(_ t: CommandTurn) async -> CommandReply? {
        // "Kill switch?" asks about it; only a statement turns it on.
        let asks = t.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") && t.text.range(of: #"^\W*(?:(?:use|hit|pull) )?(?:the |your )?kill switch\W*$"#, options: [.regularExpression, .caseInsensitive]) != nil
        let text = asks ? "" : CommandText.plain(t.text), at = now()
        guard !text.isEmpty else { return nil }
        if let q = question {
            question = nil
            if at <= q.until {
                if let r = await answer(q, text, t) { return r }
                if let other = Self.corrected(q.plan, CommandText.unnamed(t.text)) { return await start(other, t) }
            }
        }
        if mine, Self.yes.contains(text) || Self.otherYes.contains(text) { return reply("yes.none", CommandResult(Self.nothingAsked)) }
        if let f = follow, at > f.until { follow = nil }
        if dialogue.lastOwner == Dialogue.others { undo = nil; undone = false }
        if Self.undoWords.contains(text) {
            if undone { return reply("undo", CommandResult(DialogueLine.nothingToUndo.rawValue)) }
            if let r = await takeBack(t) { return r }
        } else if let r = await correct(t) { return r }
        guard let plan = match(text, t.context) ?? Self.withoutNo(text).flatMap({ match($0, t.context) }).map(insteadOfTheLast) else { follow = nil; return nil }
        return await start(plan, t)
    }

    private func match(_ text: String, _ c: CommandContext) -> CommandPlan? { follow?.command.match(text, context: c) ?? commands.lazy.compactMap { $0.match(text, context: c) }.first }

    // MARK: undo and corrections

    private func takeBack(_ t: CommandTurn) async -> CommandReply? {
        guard let u = undo, dialogue.lastOwner == Dialogue.commands, dialogue.with({ c, at in c.undo(at: at) }) != .nothing(DialogueLine.nothingToUndo.rawValue) else { undo = nil; return nil }
        guard !t.context.tainted, !(spoken(t) && t.context.locked == true) else { register(u.plan, u.what); return reply("undo", CommandResult(Self.locked)) }
        follow = nil
        switch u.what {
        case .restore(let back): undo = nil; undone = true; return reply("undo", CommandResult(await back(host)))
        // Stays: a second "undo" must not reach an older change of somebody else.
        case .never(let why): register(u.plan, u.what); return reply("undo", CommandResult(why))
        }
    }

    /// "No, I meant British": the last command is taken back and done again with the other word, as one step. nil = no correction of a command.
    private func correct(_ t: CommandTurn) async -> CommandReply? {
        guard let u = undo, dialogue.lastOwner == Dialogue.commands else { return nil }
        let words = CommandText.unnamed(t.text), result = dialogue.with { c, at in c.correct(words, at: at) }
        switch result {
        case .none: return nil
        case .reverse: register(u.plan, u.what); return await takeBack(t)
        // Only right after it. Later the words are about something else.
        case .ask(let line): return mine ? reply(u.plan.id, CommandResult(line, asks: true)) : nil
        case .refuse(let line): return mine ? reply(u.plan.id, CommandResult(line)) : nil
        case .redo(let redo):
            register(u.plan, u.what)       // it stands until the new one is really done
            guard let again = u.plan.amend?.again(redo.again.arguments) else { return reply(u.plan.id, CommandResult(Self.noFit)) }
            return await start(insteadOfTheLast(again), t)
        }
    }
    /// "No, British" while the question about Indian English is still open.
    private static func corrected(_ plan: CommandPlan, _ words: String) -> CommandPlan? {
        guard let a = plan.amend else { return nil }
        var c = DialogueContext()
        let step = ActionStep(owner: Dialogue.commands, name: plan.id, tier: .l, arguments: a.values)
        c.did([DoneAction(step, slots: a.slots, inverse: step)], at: 0)
        guard case .redo(let r) = c.correct(words, at: 0) else { return nil }
        return a.again(r.again.arguments)
    }
    private static let noFit = "That does not fit there. Nothing was changed."

    /// "No, quiet hours from eleven to six." nil = no such beginning.
    private static func withoutNo(_ text: String) -> String? {
        let t = text.replacingOccurrences(of: #"^(?:(?:no|nope|sorry|wait|actually)[,. ]+)+"#, with: "", options: .regularExpression)
        return t == text || t.isEmpty ? nil : t
    }

    /// The plan, after taking the last one back when it was of the same kind. If that fails, nothing more happens.
    private func insteadOfTheLast(_ plan: CommandPlan) -> CommandPlan {
        guard let u = undo, u.plan.id == plan.id, dialogue.lastOwner == Dialogue.commands, case .restore(let back) = u.what else { return plan }
        var p = plan
        p.run = { h in
            guard await back(h) != Say.notKept else { return CommandResult(Say.notKept) }
            let r = await plan.run(h)
            return r.undo == nil ? CommandResult("I took the first one back, but the new one did not work.") : r
        }
        return p
    }

    private func register(_ plan: CommandPlan, _ what: CommandUndo) {
        undo = (what, plan); undone = false
        let step = ActionStep(owner: Dialogue.commands, name: plan.id, tier: Catalog.entry(plan.id)?.tier == .A ? .a : .l, arguments: plan.amend?.values ?? [:])
        let back: ActionStep? = if case .restore = what { ActionStep(owner: Dialogue.commands, name: "undo", tier: .l) } else { nil }
        dialogue.with { c, at in c.did([DoneAction(step, slots: plan.amend?.slots ?? [:], inverse: back)], at: at) }
    }

    // MARK: running

    private static let undoWords: Set<String> = ["undo", "undo that", "undo it", "take that back", "take it back", "put it back", "scratch that", "change it back"]
    private static let locked = "The screen is locked, so I will not do that now."
    /// These leave a list that is being read where it is.
    private static let asides: Set<String> = ["speech.repeat", "speech.pace"]

    private func spoken(_ t: CommandTurn) -> Bool { t.context.trigger != .typed }

    private func start(_ plan: CommandPlan, _ t: CommandTurn) async -> CommandReply {
        func no(_ why: String) -> CommandReply { reply(plan.id, CommandResult(why)) }
        guard let e = Catalog.entry(plan.id), [.command, .ownerList].contains(e.availability) else { return no(Say.failed) }
        if e.id == "unlock", let why = await host.damagedSwitches() { return no(why) }
        guard e.tier != .H else { return no(e.wayOut ?? "That needs your hands.") }
        guard e.tier <= t.context.trigger.highestTier else { return no("That needs the hotkey held down while you say it.") }
        guard !t.context.tainted || e.tier == .R else { return no("Those are not only your own words, so I will not act on them.") }
        // Locking down works at any time.
        if spoken(t), t.context.locked == true, !e.id.hasPrefix("lock.") { return no(Self.locked) }
        guard e.tier >= .A else { return await run(plan, t) }
        if let why = refusal(t) { return no(why) }
        // Class B has a code, which this router does not issue: until a unit needs it, it is closed.
        guard e.tier == .A, let prepare = plan.prepare else { return no("That needs your hands.") }
        switch await prepare(host) {
        case .answer(let r): dialogue.turnPassed(); return reply(plan.id, r)
        case .ask(let what):
            dialogue.turnPassed()
            let line = what + " Shall I?", asked = now()
            // Twenty seconds, after the time it takes to say the question.
            question = Question(plan: plan, askedAt: asked, until: asked + 20 + Double(line.count) * 0.08, typed: !spoken(t))
            return reply(plan.id, CommandResult(line, asks: true))
        }
    }

    private func run(_ plan: CommandPlan, _ t: CommandTurn) async -> CommandReply {
        let r = await plan.run(host), at = now()
        if let u = r.undo { register(plan, u) }
        if let n = r.named { dialogue.named(spoken(t) ? Array(n.items.prefix(n.heard)) : n.items, chosen: n.chosen, listed: true, cut: spoken(t) && n.heard < n.items.count) } else if !Self.asides.contains(plan.id) { dialogue.turnPassed() }
        if let f = r.follow { follow = (f, at + Self.memory) } else if !Self.asides.contains(plan.id) { follow = nil }
        return reply(plan.id, r)
    }

    private func reply(_ id: String, _ r: CommandResult) -> CommandReply { CommandReply(id: id, spoken: r.spoken, screen: r.screen ?? r.spoken, asks: r.asks) }

    // MARK: the "yes"

    private static let yes: Set<String> = ["yes", "yeah", "yep", "yes do it", "confirm", "yes confirm", "do it", "go ahead", "yes go ahead"]
    /// What the others take for a "yes" as well.
    private static let otherYes: Set<String> = ["yup", "sure", "ok", "okay", "haan", "ha", "yes forget it"]
    private static let no: Set<String> = ["no", "nope", "don't", "do not", "no don't", "cancel", "stop", "never mind", "leave it", "not", "not now", "no thanks", "no thank you", "no that's okay", "no that's ok", "no that's fine", "no it's okay", "no it's ok", "no it's fine", "cancel that", "cancel it", "stop that"]

    /// Why no A action may be asked for or approved in this turn.
    private func refusal(_ t: CommandTurn) -> String? {
        if t.context.killSwitch { return "I am locked down, so I will not change that." }
        guard spoken(t) else { return nil }
        if !t.spokenApprovals { return "Spoken approvals are off, so that needs the menu or the keyboard." }
        if t.context.locked != false || t.inCall != false { return "I cannot tell if it is safe to take a spoken yes right now. Please type it." }
        return nil
    }

    /// nil = these words are no answer; the question is over and they are an ordinary sentence.
    private func answer(_ q: Question, _ text: String, _ t: CommandTurn) async -> CommandReply? {
        if Self.no.contains(text.replacingOccurrences(of: ",", with: "")) { return reply(q.plan.id, CommandResult(Self.left)) }
        guard Self.yes.contains(text) else { return nil }
        // As everywhere: a typed question is answered by typing and a spoken one by speaking. A voice in the room must not confirm what was typed.
        if q.typed == spoken(t) { return reply(q.plan.id, CommandResult(Self.nothingAsked)) }
        if t.context.tainted { return reply(q.plan.id, CommandResult(Self.left)) }
        if let why = refusal(t) { return reply(q.plan.id, CommandResult(why)) }
        if spoken(t) {
            if t.context.noisy, t.context.trigger == .followUp { return again(q, Self.nameFirst) }
            guard let began = t.startedAt, began >= q.askedAt, let c = t.confidence, c >= Self.minConfidence else { return again(q, Self.unclear) }
        }
        return await run(q.plan, t)
    }
    private func again(_ q: Question, _ line: String) -> CommandReply {
        guard q.misses == 0 else { return reply(q.plan.id, CommandResult(Self.left)) }
        question = Question(plan: q.plan, askedAt: q.askedAt, until: now() + 25, misses: 1, typed: q.typed)
        return reply(q.plan.id, CommandResult(line, asks: true))
    }
}
