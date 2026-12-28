import Foundation

public enum DialogueTier: Int, Comparable, Sendable {
    /// Reads; small or reversible; confirmed by "yes"; confirmed by code and hotkey; hands only.
    case r, l, a, b, h
    public static func < (x: DialogueTier, y: DialogueTier) -> Bool { x.rawValue < y.rawValue }
}

/// One thing a router can do, as data. This module only stores it and hands it back.
public struct ActionStep: Equatable, Sendable {
    /// The router that performs it.
    public var owner: String
    public var name: String
    public var tier: DialogueTier
    public var arguments: [String: String]
    public init(owner: String, name: String, tier: DialogueTier, arguments: [String: String] = [:]) {
        self.owner = owner; self.name = name; self.tier = tier; self.arguments = arguments
    }
}

/// An action that was carried out.
public struct DoneAction: Equatable, Sendable {
    public var step: ActionStep
    public var slots: [String: SlotKind]
    /// What takes it back, with the tier of THAT step. Nil = cannot be taken back.
    public var inverse: ActionStep?
    public init(_ step: ActionStep, slots: [String: SlotKind] = [:], inverse: ActionStep?) { self.step = step; self.slots = slots; self.inverse = inverse }
}

/// Jarvis asked something and the answer fills one slot of a command.
public struct PendingQuestion: Equatable, Sendable {
    public var owner: String
    public var slot: String
    public var text: String
    /// What the command already has.
    public var known: [String: String]
    public init(owner: String, slot: String, text: String, known: [String: String] = [:]) { self.owner = owner; self.slot = slot; self.text = text; self.known = known }
}

public enum Resolution: Equatable, Sendable {
    /// The text points at nothing: handle it as it stands.
    case none
    case items([Referent])
    /// It points at something, but not at what. Say this line.
    case ask(String)
    public var items: [Referent]? { if case .items(let r) = self { return r } else { return nil } }
}

public enum PendingAnswer<Value: Equatable & Sendable>: Equatable, Sendable {
    /// No question is open (any more): an ordinary command, or nothing.
    case notWaiting
    case filled(Value, PendingQuestion)
    case retry(String), dropped(String), cancelled(String)
}

public enum UndoResult: Equatable, Sendable {
    /// Perform these in order. `partial`: other parts of the same request stay as they are; say so.
    /// A step of tier A goes through the usual "yes" if the router's own rules ask for it.
    case perform([ActionStep], partial: Bool)
    case nothing(String), cannot(String)
}

/// Reverse, then do again. One step: if `reverse` fails, `again` must not run.
public struct Redo: Equatable, Sendable {
    public var reverse: ActionStep
    public var again: ActionStep
    public var changes: [String: String]
    /// The higher of the two.
    public var tier: DialogueTier { max(reverse.tier, again.tier) }
}

public enum CorrectionResult: Equatable, Sendable {
    /// Not a correction: route the text as usual.
    case none
    case redo(Redo)
    /// "Scratch that".
    case reverse([ActionStep], partial: Bool)
    case ask(String), refuse(String)
}

/// The lines this file asks the host to say. None contains a name or heard text.
public enum DialogueLine: String, CaseIterable, Sendable {
    case whichOne = "Which one?"
    case whatToChange = "What should I change?"
    case dropped = "I did not get that, so I left it."
    case leftIt = "Okay, I left it."
    case nothingToUndo = "There is nothing recent to undo."
    case nothingToChange = "There is nothing recent to change."
    case cannotUndo = "That one cannot be taken back."
    case needsHands = "Taking that back needs your hands."
    case startAgain = "I will not change that one halfway. Please ask for it again from the start."
}

/// What the conversation is about: the items just named, the open question and the last action. One object for every router, in memory
/// only. Not `Codable` on purpose: it is never stored and never sent to a model.
///
/// Pure. Times are seconds on any one clock that does not go backwards (use the capture clock of `WakeSession`).
/// Call it after the approval and crisis gates. Order for a new text: `answer`, `isUndo`, `correct`, then the routers with `resolve`.
public struct DialogueContext: Sendable {
    public let config: WakeConfig

    private var list: [Referent] = []
    private var chosen: Int?
    private var namedAt: TimeInterval = 0

    public private(set) var pending: PendingQuestion?
    private var askedAt: TimeInterval = 0
    private var endedAt: TimeInterval?
    private var retried = false

    /// The actions of the last request, in order.
    public private(set) var last: [DoneAction]?
    private var doneAt: TimeInterval = 0

    public init(config: WakeConfig = WakeConfig()) { self.config = config }

    /// Screen locked, crisis card shown.
    public mutating func clear() { self = DialogueContext(config: config) }

    // MARK: "that one"

    public mutating func named(_ items: [Referent], at now: TimeInterval) {
        guard now.isFinite, !items.isEmpty else { return }
        if items.count == 1, fresh(namedAt, now), let i = list.firstIndex(where: { $0.kind == items[0].kind && $0.id == items[0].id }) {
            chosen = i
        } else {
            list = items; chosen = nil
        }
        namedAt = now
    }

    /// What "that one", "the second one" or "both" in the text stands for. `kinds`: what the command can work with.
    /// Call it only for text the router understands apart from the item; item names in quotes are not looked at.
    public func resolve(_ text: String, kinds: Set<ReferentKind>? = nil, at now: TimeInterval) -> Resolution {
        let all = Reference.all(in: text)
        guard let r = all.first else { return .none }
        guard all.count == 1, fresh(namedAt, now), let found = pick(r, kinds) else { return .ask(DialogueLine.whichOne.rawValue) }
        return .items(found)
    }

    private func pick(_ r: Reference, _ kinds: Set<ReferentKind>?) -> [Referent]? {
        func fits(_ x: Referent) -> Bool { kinds?.contains(x.kind) ?? true }
        let pool = list.indices.filter { r.kind == nil || list[$0].kind == r.kind }
        let found: [Int]
        switch r.which {
        case .that:
            if let chosen { found = pool.contains(chosen) ? [chosen] : [] } else {
                let possible = pool.filter { fits(list[$0]) }
                found = possible.count == 1 ? possible : []
            }
        case .other: found = pool.count == 2 && chosen.map(pool.contains) == true ? pool.filter { $0 != chosen } : []
        case .both: found = pool.count == 2 ? pool : []
        case .last: found = pool.suffix(1)
        case .ordinal(let n): found = n <= pool.count ? [pool[n - 1]] : []
        }
        let items = found.map { list[$0] }
        return items.isEmpty || !items.allSatisfy(fits) ? nil : items
    }

    // MARK: the open question

    public mutating func ask(_ question: PendingQuestion, at now: TimeInterval) {
        guard now.isFinite else { return }
        pending = question; askedAt = now; endedAt = nil; retried = false
    }

    /// The question (or its retry) was read out. The answer must start inside the follow-up window after this.
    public mutating func questionEnded(at now: TimeInterval) { if pending != nil, now.isFinite { endedAt = now } }

    /// - value: what the user of the question reads in the text, nil when it is no answer.
    /// - named: the wake word or the hotkey came first, so the text may be a new command.
    /// - at: when the text began.
    public mutating func answer<V>(_ text: String, value: V?, named: Bool, at now: TimeInterval) -> PendingAnswer<V> {
        guard let q = pending else { return .notWaiting }
        guard isOpen(now) else { pending = nil; return .notWaiting }
        if Self.letsGo.contains(Self.plain(text)) { pending = nil; return .cancelled(DialogueLine.leftIt.rawValue) }
        if let value { pending = nil; return .filled(value, q) }
        if named { pending = nil; return .notWaiting }
        if retried { pending = nil; return .dropped(DialogueLine.dropped.rawValue) }
        retried = true; askedAt = now; endedAt = nil
        let first = q.text.prefix { !$0.isWhitespace }
        let isI = first == "I" || first.hasPrefix("I'")
        return .retry("Sorry, " + (isI ? q.text : q.text.prefix(1).lowercased() + q.text.dropFirst()))
    }

    /// Call when the follow-up window closed without a turn. The line to say when a question was dropped by that.
    public mutating func expire(at now: TimeInterval) -> String? {
        guard pending != nil, !isOpen(now) else { return nil }
        pending = nil
        return DialogueLine.dropped.rawValue
    }

    private func isOpen(_ now: TimeInterval) -> Bool {
        guard now.isFinite else { return false }
        return endedAt.map { now <= $0 + config.speakerTail + config.followUpWindow } ?? fresh(askedAt, now)
    }

    private static let letsGo: Set<String> = ["never mind", "nevermind", "cancel", "cancel that", "forget it", "forget that", "skip it", "leave it", "nothing"]

    // MARK: undo

    /// Call after a request was carried out, with all its actions. Reads are ignored. Also call it with the result of a correction.
    public mutating func did(_ actions: [DoneAction], at now: TimeInterval) {
        let writes = actions.filter { $0.step.tier > .r }
        guard now.isFinite, !writes.isEmpty else { return }
        last = writes; doneAt = now
    }

    public static func isUndo(_ text: String) -> Bool { ["undo", "undo that", "undo it", "undo this", "put it back", "take that back"].contains(plain(text)) }

    public mutating func undo(at now: TimeInterval) -> UndoResult {
        guard let actions = last, fresh(doneAt, now) else { last = nil; return .nothing(DialogueLine.nothingToUndo.rawValue) }
        let steps = actions.reversed().compactMap(\.inverse).filter { $0.tier <= .a }
        guard !steps.isEmpty else {
            return .cannot((actions.contains { $0.inverse != nil } ? DialogueLine.needsHands : .cannotUndo).rawValue)
        }
        last = nil
        return .perform(steps, partial: steps.count < actions.count)
    }

    // MARK: corrections

    /// "No, I meant Friday." After `.redo` or `.reverse` the action is forgotten here: register the new one with `did`.
    public mutating func correct(_ text: String, at now: TimeInterval) -> CorrectionResult {
        guard let c = Correction.parse(text) else { return .none }
        guard let actions = last, let action = actions.last, fresh(doneAt, now) else {
            return c.isStrong ? .ask(DialogueLine.nothingToChange.rawValue) : .none
        }
        if c.form == .scratch {
            if actions.contains(where: { $0.step.tier > .a }) { return .refuse(DialogueLine.startAgain.rawValue) }
            switch undo(at: now) {
            case .perform(let steps, let partial): return .reverse(steps, partial: partial)
            case .nothing(let line), .cannot(let line): return .refuse(line)
            }
        }
        switch c.change(slots: action.slots, values: action.step.arguments) {
        case .none: return .none
        case .unclear: return .ask(DialogueLine.whatToChange.rawValue)
        case .set(let changes):
            if action.step.tier > .a { return .refuse(DialogueLine.startAgain.rawValue) }
            guard let inverse = action.inverse else { return .refuse(DialogueLine.cannotUndo.rawValue) }
            if inverse.tier > .a { return .refuse(DialogueLine.needsHands.rawValue) }
            var again = action.step
            again.arguments.merge(changes) { $1 }
            last = actions.count > 1 ? Array(actions.dropLast()) : nil
            return .redo(Redo(reverse: inverse, again: again, changes: changes))
        }
    }

    // MARK: helpers

    private func fresh(_ since: TimeInterval, _ now: TimeInterval) -> Bool { now.isFinite && now - since <= config.dialogueMemory }

    private static func plain(_ text: String) -> String {
        var w = Words.split(text)
        if w.count > 1, w.last == "please" { w.removeLast() }
        if w.count > 1, w.first == "please" { w.removeFirst() }
        return w.joined(separator: " ")
    }
}
