import Foundation
import KitAdvice

/// What a fact is about. Open on purpose: a provider may add a kind without changing this file.
public struct FactKind: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral {
    public var rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }

    public static let task: FactKind = "task"                  // an open reminder
    public static let followUp: FactKind = "follow_up"
    public static let deadline: FactKind = "deadline"          // an application or programme deadline
    public static let deal: FactKind = "deal"
    public static let event: FactKind = "event"                // a calendar event
    public static let memory: FactKind = "memory"
    public static let note: FactKind = "note"
    public static let decision: FactKind = "decision"
    public static let spending: FactKind = "spending"
    public static let personalDate: FactKind = "personal_date" // that one is near, never whose
    public static let count: FactKind = "count"                // a number computed by code
}

/// One thing code read or computed from a component. `text` is stored text or a code-built line: it is data, never an instruction.
public struct Fact: Equatable, Sendable, Identifiable {
    public var id: String
    /// The pack source id of the component ("momentum", "crm_hub", ...).
    public var source: String
    /// Consent category (`ConsentCategories.all`) or "unclassified", which is always denied.
    public var category: String
    public var kind: FactKind
    /// The bare title or line, without dates or counts woven in.
    public var text: String
    /// When it is due, starts, or happened.
    public var date: Date?
    /// Numbers by name, for example ["slips": 3, "duration_min": 30]. Every number an answer states must come from here or from `date`.
    public var numbers: [String: Double]
    /// Closed-vocabulary labels and ids of other rows, for example ["stage": "proposal", "org": "org:9f..."]. Never free text.
    public var labels: [String: String]
    /// Stored names to show or say, for example ["org": "Northwind"]. Data, like `text`.
    public var names: [String: String]

    public init(id: String, source: String, category: String, kind: FactKind, text: String, date: Date? = nil,
                numbers: [String: Double] = [:], labels: [String: String] = [:], names: [String: String] = [:]) {
        self.id = id; self.source = source; self.category = category; self.kind = kind; self.text = text; self.date = date
        self.numbers = numbers; self.labels = labels; self.names = names
    }
}

public enum ComponentStatus: String, Equatable, Sendable {
    case ready          // it answered and has facts
    case empty          // it answered and holds nothing
    case down           // it failed or did not answer in time
    case off            // not set up or switched off by the user; not an error, never spoken as one
}

/// The facts of one component at one moment, computed by code. No model is involved.
public struct ComponentReport: Equatable, Sendable {
    public var id: String
    public var status: ComponentStatus
    public var facts: [Fact]
    public var asOf: Date

    public init(id: String, status: ComponentStatus, facts: [Fact] = [], asOf: Date) {
        self.id = id; self.status = status; self.facts = facts; self.asOf = asOf
    }
    public init(id: String, facts: [Fact], asOf: Date) {
        self.init(id: id, status: facts.isEmpty ? .empty : .ready, facts: facts, asOf: asOf)
    }
}

/// One part of the suite that advice can draw on. Read only.
public protocol ComponentProvider: Sendable {
    /// One of `ContextPack.sourceIDs`.
    var id: String { get }
    /// The consent category of the component; items may carry a stricter one of their own.
    var category: String { get }
    /// Throws when the component cannot be read. The caller turns that, and a timeout, into `ComponentStatus.down`.
    func report(now: Date) async throws -> ComponentReport
    /// The same data in the shape `ContextPack` parses for `id`. `.null` when there is nothing.
    func packJSON(query: String) async throws -> JSON
}

public struct AdviceQuestion: Sendable {
    public var text: String
    public var voice: Bool
    public var turnID: String
    /// Earlier turns, already filtered for replay (`HistoryReplay.history`).
    public var history: [ChatMessage]
    /// Takes the answer sentence by sentence while the model writes it, each one already checked. False = stop. nil: only the whole answer.
    public var release: (@Sendable (String) async -> Bool)?
    public var remindersNamed = false

    public init(text: String, voice: Bool = false, turnID: String = UUID().uuidString, history: [ChatMessage] = [], release: (@Sendable (String) async -> Bool)? = nil) {
        self.text = text; self.voice = voice; self.turnID = turnID; self.history = history; self.release = release
    }
}

/// One item the answer used or held back. Ids only, never text: this is what may be stored.
public struct ContextUse: Equatable, Sendable {
    public var source: String
    public var ref: String
    public var category: String
    public var included: Bool
    public init(source: String, ref: String, category: String, included: Bool) {
        self.source = source; self.ref = ref; self.category = category; self.included = included
    }
}

public enum AdviceAction: Equatable, Sendable {
    case completeTask(id: UUID, title: String)
    case rescheduleTask(id: UUID, title: String, to: Date)
    /// One approval for the whole named batch. Each task moves by one day and keeps its time.
    case rescheduleTasksByOneDay(ids: [UUID])
    case deleteTask(id: UUID, title: String)
    case createTask(title: String, due: Date?)
    /// Log an interaction with this contact row of the deals store. No text is attached.
    case logContact(contactID: String, name: String)

    /// True when the user must approve after a read-back. The others follow the pipeline's usual read-back and undo.
    public var needsApproval: Bool {
        switch self {
        case .completeTask, .rescheduleTask, .logContact: return false
        case .rescheduleTasksByOneDay, .deleteTask, .createTask: return true
        }
    }
}

public struct AdviceAnswer: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case model              // checked model prose, plus the lines code adds
        case rulesOnly          // built by code: no model, or its answer could not be used
        case fixed              // a fixed safety line (crisis, health gate, size cap)
    }
    public struct Citation: Equatable, Sendable {
        public var id: String           // "c3"
        public var source: String
        public var text: String         // for the user's screen only
        public init(id: String, source: String, text: String) { self.id = id; self.source = source; self.text = text }
    }

    /// Set when the first lines were handed to `AdviceQuestion.release` before the answer was complete.
    public struct Streamed: Equatable, Sendable {
        /// How many entries of `spoken` were handed over.
        public var count: Int
        /// What is left to show (typed) or say (voice). Empty when nothing is.
        public var rest: String
        /// A check failed after something was said. `spoken` ends with the correction.
        public var blocked: Bool
        public init(count: Int, rest: String, blocked: Bool = false) { self.count = count; self.rest = rest; self.blocked = blocked }
    }

    public var kind: Kind
    /// What to say, in order. No citation marks. Empty when `action` runs at once: the pipeline announces the change itself.
    public var spoken: [String]
    /// What to show, with citation marks.
    public var screen: String
    public var citations: [Citation]
    /// "What I used", in plain words. Screen only.
    public var usedLine: String
    public var uses: [ContextUse]
    public var modelCalls: Int
    /// True when a line rests on health, relationship or unclassified data: replay it to a model as counts only, never as text.
    public var isPrivate: Bool
    /// Short machine-readable reasons ("model_down", "number_replaced", ...). Never user text.
    public var flags: [String]
    /// The lines that may be replayed to a model in a later turn. Leaves out every line that rests on private data.
    public var replayLines: [String]
    /// A change to run, or nil. Never set by model text; only by the user's own follow-up words.
    public var action: AdviceAction?
    public var streamed: Streamed?

    public init(kind: Kind, spoken: [String], screen: String, citations: [Citation] = [], usedLine: String = "", uses: [ContextUse] = [],
                modelCalls: Int = 0, isPrivate: Bool = false, flags: [String] = [], replayLines: [String]? = nil, action: AdviceAction? = nil) {
        self.kind = kind; self.spoken = spoken; self.screen = screen; self.citations = citations; self.usedLine = usedLine; self.uses = uses
        self.modelCalls = modelCalls; self.isPrivate = isPrivate; self.flags = flags; self.action = action
        self.replayLines = replayLines ?? (isPrivate ? [] : spoken)
    }
}

/// The door to advice for the turn backend.
public protocol Advising: Sendable {
    /// True when the sentence asks for advice, or follows up on the last advice ("why?", "done", "push that to tomorrow"). Rules only; no
    /// model, no storage. Ask it once per turn, after the approval, crisis and health steps: a sentence it does not want ends the
    /// ten-minute follow-up session.
    func wants(_ text: String) -> Bool
    /// True when the sentence follows up on the live advice with a verb of its own ("push the first one to tomorrow"). Unlike `wants` it ends
    /// nothing, so it may be asked at any time.
    func follows(_ text: String) -> Bool
    /// Always answers; a failure inside becomes a code-built answer. The caller has already run its crisis gate; this runs one again.
    func answer(_ question: AdviceQuestion) async -> AdviceAnswer
    /// Call after an `AdviceAction` ran. Says only what comes next, because the pipeline has already said what changed, or nil when there is nothing to add.
    func afterAction(_ action: AdviceAction, succeeded: Bool) async -> AdviceAnswer?
}

public extension Advising {
    func follows(_ text: String) -> Bool { false }
    func afterAction(_ action: AdviceAction, succeeded: Bool) async -> AdviceAnswer? { nil }
}

public protocol AdviceRecording: Sendable {
    func record(turnID: String, kind: AdviceAnswer.Kind, uses: [ContextUse], at: Date) async throws
}
