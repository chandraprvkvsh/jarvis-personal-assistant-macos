import Foundation

public struct StoreChange: Sendable {
    public var task: TaskItem?
    public var state: ReminderState?
    public var removeState: UUID?
    public var event: EventRecord?
    public var memory: MemoryItem?
    public var removeMemory: UUID?
    public init(task: TaskItem? = nil, state: ReminderState? = nil, removeState: UUID? = nil, event: EventRecord? = nil,
                memory: MemoryItem? = nil, removeMemory: UUID? = nil) {
        self.task = task; self.state = state; self.removeState = removeState; self.event = event
        self.memory = memory; self.removeMemory = removeMemory
    }
}

/// One atomic commit per change: task, reminder state and event log entry succeed or fail together.
public protocol TaskStore: Sendable {
    func commit(_ changes: [StoreChange]) async throws
    func task(id: UUID) async throws -> TaskItem?
    func openTasks() async throws -> [TaskItem]
    func allTasks() async throws -> [TaskItem]
    func state(for id: UUID) async throws -> ReminderState?
    func dueStates(upTo date: Date) async throws -> [ReminderState]
    func events(limit: Int) async throws -> [EventRecord]
    func memories() async throws -> [MemoryItem]
    /// Facts forgotten in the last 30 days (`Trash.days`), newest first. `removeMemory` moves a fact here; it never destroys one.
    func trashedMemories() async throws -> [MemoryItem]
    /// Moves a reminder to its next state only if it is still where the caller saw it and its task is still open.
    /// One transaction; returns false when someone else got there first. This is what keeps two processes from both nagging.
    func advanceState(_ s: ReminderState, expecting: Date?, event: EventRecord?) async throws -> Bool
    func preferences() async throws -> Preferences
    func setPreference(key: String, value: String) async throws
}

/// Nothing the user deletes is gone at once. A deleted task keeps its row; a forgotten fact waits here before it is destroyed.
public enum Trash {
    public static let days = 30.0; public static let seconds = days * 86400
    /// The sentence that brings something back: its first words are enough to find it.
    public static func sentence(_ kind: String, _ name: String) -> String {
        "\"restore \(kind) \(name.replacingOccurrences(of: "\"", with: "").split(separator: " ").prefix(6).joined(separator: " "))\""
    }
}

/// Where a request came from. A question is answered only through the channel it was asked in, and by voice nothing is deleted without
/// a yes to the read-back. Set by the door for one turn; a door that says nothing is a keyboard.
public enum TurnChannel: String, Sendable {
    case typed, spoken
    @TaskLocal public static var current: TurnChannel = .typed
}

/// A change that a router was asked for by voice and that waits for the user's approval. `preview` is shown and may be read out.
/// `recoverable`: it only moves things to the trash, so a spoken yes is enough. `tool` names another row of the console's table of spoken
/// approvals, with the origin it asks for (a plan). Anything else keeps the stricter rule.
public struct RoutedApproval: Sendable {
    public let preview: String, digest: [String], recoverable: Bool, tool: String?, origin: String
    /// Health is approved with the button only, whatever the tool.
    public let isHealth: Bool
    public let run: @Sendable () async throws -> String
    public init(preview: String, digest: [String], recoverable: Bool = false, tool: String? = nil, origin: String = "advisor", isHealth: Bool = false, run: @escaping @Sendable () async throws -> String) {
        self.preview = preview; self.digest = digest; self.recoverable = recoverable; self.tool = tool; self.origin = origin; self.isHealth = isHealth; self.run = run
    }
}
/// Collects them for the door that can show an approval. One per turn.
public final class TurnApprovals: @unchecked Sendable {
    @TaskLocal public static var current: TurnApprovals?
    private let lock = NSLock(); private var list: [RoutedApproval] = []
    public init() {}
    public func add(_ p: RoutedApproval) { lock.withLock { list.append(p) } }
    public var all: [RoutedApproval] { lock.withLock { list } }
}

public protocol IntentExtractor: Sendable {
    func extract(utterance: String, context: ExtractionContext) async -> IntentBatch
}

public struct Nag: Equatable, Sendable {
    public var taskId: UUID
    public var title: String
    public var level: Int
    public var line: String
    public var collapsedCount: Int
    public var firedAt: Date
    /// A wake-up, alarm or timer: it makes a sound from the first time on.
    public var rings = false
}

public protocol PersonaSource: Sendable {
    func nagLine(for task: TaskItem, level: Int, prefs: Preferences, collapsedCount: Int) async -> String
}

public protocol NotificationSink: Sendable {
    func deliver(_ nag: Nag) async
    func clear(taskId: UUID) async
    /// All that is to be shown at `firedAt` if this process is not there to say it; replaces the plan before.
    func plan(_ nags: [Nag]) async
}
extension NotificationSink { public func plan(_ nags: [Nag]) async {} }

public protocol Speaker: Sendable {
    func say(_ text: String) async
    func stop() async
}

public extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// A rule-based step that sees a sentence BEFORE the model does. If it answers, the sentence never reaches the model or the task store.
/// Used for things that must not depend on a model: health sentences (handed to the health app), crisis wording, and the suite's own commands.
public struct RoutedReply: Equatable, Sendable {
    public var lines: [String]
    /// True when the sentence is private: it must not be kept in reply history or shown back verbatim.
    public var privateInput: Bool
    /// True when a model wrote any of the lines: the runtime then runs its reply filter on them. A router that asks a model must set it.
    public var modelWritten: Bool
    /// True when the lines end in a question: a door with a microphone then listens without the wake word.
    public var asksBack: Bool
    /// The reminders the lines read out, in that order, and those the lines are only about (just changed).
    public var listed: [TaskItem], about: [TaskItem]
    /// Only a part of the sentence is dealt with (its health part, handed to Vitalis). The runtime goes on with these words as if they were all
    /// that was said, and puts `lines` in front of the answer.
    public var rest: String?
    /// The result of a change in the pipeline's own form, with its kinds, names and proposals. Replaces `lines` when it is not empty.
    public var outcomes: [Outcome] = []
    /// What is read out instead of `lines`, when those name many things.
    public var brief: String?
    public init(lines: [String], privateInput: Bool = false, modelWritten: Bool = false, asksBack: Bool = false, listed: [TaskItem] = [], about: [TaskItem] = []) {
        self.listed = listed; self.about = about; self.lines = lines; self.privateInput = privateInput; self.modelWritten = modelWritten; self.asksBack = asksBack
    }
}

/// Set while the runtime works on the rest of a sentence whose health part went to Vitalis. Such an answer is not streamed: what happened to the
/// health part is said first.
public enum SplitTurn { @TaskLocal public static var isRest = false }

public protocol UtteranceRouter: Sendable {
    func route(_ text: String) async -> RoutedReply?
}
