import Foundation
import KitVoice

/// The one memory of the conversation in this process: the items just named, the open question, the last action. Shared by the command
/// router and the reminder side, so "that one", "no, I meant ..." and "undo" mean the newest thing, whoever did it. Memory only.
public final class Dialogue: @unchecked Sendable {
    /// Whose action the last one was.
    public static let commands = "commands", others = "others"

    private let lock = NSLock()
    /// The open question and the last action.
    private var context = DialogueContext()
    /// The items that were read out. Apart from the rest, because a new list replaces the old one whole.
    private var lists = DialogueContext()
    private var cut = false
    private var clock: @Sendable () -> TimeInterval
    private var last: TimeInterval = 0
    private var listOver = true, _justListed = false

    /// Seconds on a clock that does not jump.
    public init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { clock = now }
    /// The app has a clock of its own, the one that stamps spoken words. Set once at start.
    public func use(clock c: @escaping @Sendable () -> TimeInterval) { lock.withLock { clock = c; last = 0; context.clear(); lists.clear(); listOver = true; _justListed = false } }

    public func with<T>(_ f: (inout DialogueContext, TimeInterval) -> T) -> T {
        lock.withLock { last = max(last, clock()); return f(&context, last) }
    }

    /// Screen locked, safety card shown.
    public func clear() { with { c, _ in c.clear() }; listIsOver() }

    // MARK: lists

    /// A reply named these. `listed`: it read a list; otherwise it was about them, and that only chooses among the items of the list.
    /// `picked`: an item of the list was read again, so "it" means that one.
    /// `cut`: there are more than were read, so nobody can say which is the last one.
    public func named(_ items: [Referent], chosen: Int? = nil, listed: Bool, picked: Bool = false, cut: Bool = false) {
        lock.withLock {
            _justListed = false
            guard !items.isEmpty, listed || !listOver else { return }
            last = max(last, clock())
            if listed { lists.clear(); self.cut = cut; listOver = false; _justListed = true }
            lists.named(items, at: last)
            if picked { _justListed = true }
            if let i = chosen, items.indices.contains(i) { lists.named([items[i]], at: last) }
        }
    }
    /// What "the second one" or "both" in the text stands for.
    public func resolve(_ text: String, kinds: Set<ReferentKind>? = nil) -> Resolution {
        lock.withLock {
            last = max(last, clock())
            if cut, text.range(of: #"\blast\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return .ask(DialogueLine.whichOne.rawValue) }
            return lists.resolve(text, kinds: kinds, at: last)
        }
    }
    /// A reply that listed nothing: "it" is no longer about the list; "the second one" still is.
    public func turnPassed() { lock.withLock { _justListed = false } }
    /// Somebody who keeps the items of an answer in a memory of their own (advice) has answered: "the second one" is theirs now.
    public func listIsOver() { lock.withLock { listOver = true; _justListed = false; cut = false; lists.clear() } }
    public var hasList: Bool { lock.withLock { !listOver } }
    public var justListed: Bool { lock.withLock { !listOver && _justListed } }

    // MARK: the last action

    /// Something was changed that keeps its own way back (reminders, notes, contacts, dates).
    public func othersActed() {
        with { c, at in c.did([DoneAction(ActionStep(owner: Self.others, name: "change", tier: .a), inverse: ActionStep(owner: Self.others, name: "undo", tier: .l))], at: at) }
    }
    var lastOwner: String? { with { c, _ in c.last?.last?.step.owner } }
}
