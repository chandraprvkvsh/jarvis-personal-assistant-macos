import Foundation
import JarvisCommands

/// One step as the model wrote it. Nothing in it is trusted.
public struct PlanStep: Equatable, Sendable {
    public var tool: String, args: [String: String], quote: String
    public init(tool: String, args: [String: String], quote: String) { self.tool = tool; self.args = args; self.quote = quote }
}
public struct PlanProposal: Equatable, Sendable {
    public static let maxSteps = 5
    public var steps: [PlanStep]
    public init(steps: [PlanStep]) { self.steps = steps }
}

/// The only names an argument can have.
public enum PlanArg: String, CaseIterable, Sendable { case title, text, target, whenText = "when_text", person, about, list }

/// One line of the form: a tool a plan may name.
public struct PlanToolSpec: Sendable {
    public let id: String
    /// The catalog entry that decides the tier.
    public let catalogID: String
    /// For the model: what it is for.
    public let line: String
    public let needs: [PlanArg], may: [PlanArg]
    /// Can it be taken back?
    public let undoable: Bool
    /// How the user's words for it begin. The groups hold what follows. A step whose quote does not begin like this is refused.
    let cues: [NSRegularExpression]
    /// Recognised by the rule of the single command instead: the quote must be that whole command.
    public let isCommand: Bool

    /// nil when the entry is missing from the catalog or may not be planned.
    public var tier: Tier? { Catalog.entry(catalogID).flatMap { Catalog.isPlannable($0) ? $0.tier : nil } }
}

/// An open reminder. `ref` is what the model may call it; nil = the model was not told about it.
public struct PlanTask: Equatable, Sendable {
    public var ref: String?, id: UUID, title: String, due: Date?
    public init(ref: String? = nil, id: UUID, title: String, due: Date?) { self.ref = ref; self.id = id; self.title = title; self.due = due }
}
public struct PlanPerson: Equatable, Sendable {
    public var id: String, name: String, org: String?
    public init(id: String, name: String, org: String? = nil) { self.id = id; self.name = name; self.org = org }
}
public enum PlanList: String, CaseIterable, Sendable { case overdue, today, later, noTime = "no_time", done, all }

/// Everything a step may depend on, gathered by Swift for this turn.
public struct PlanContext: Sendable {
    public var utterance: String, now: Date, timeZone: TimeZone
    public var tasks: [PlanTask], people: [PlanPerson]
    /// What the last answer read out, for "move them to Friday".
    public var lastListed: [UUID]
    /// Tools this door can carry out.
    public var tools: [PlanToolSpec]
    /// The catalog id of the single command these words are. Rules only.
    public var command: @Sendable (String) -> String?
    public init(utterance: String, now: Date, timeZone: TimeZone, tasks: [PlanTask] = [], people: [PlanPerson] = [], lastListed: [UUID] = [],
                tools: [PlanToolSpec] = PlanCatalog.tools, command: @escaping @Sendable (String) -> String? = { _ in nil }) {
        self.utterance = utterance; self.now = now; self.timeZone = timeZone; self.tasks = tasks; self.people = people; self.lastListed = lastListed
        self.tools = tools; self.command = command
    }
}

/// A step after validation, with everything looked up. Only `PlanValidator` makes these.
public enum PlanAction: Equatable, Sendable {
    case addTask(title: String, due: Date?, dueText: String?, by: Bool)
    case moveTask(PlanTask, to: Date, dueText: String)
    case completeTask(PlanTask)
    case note(String)
    /// `on`: the earlier day it was spent. nil = now.
    case expense(amount: Double, currency: String, what: String, on: Date? = nil)
    case followUp(PlanPerson, about: String, due: Date, dueText: String)
    case readList(PlanList)
    case brief
    /// A command of the app, by its whole sentence.
    case command(id: String, words: String)
}
public struct ValidStep: Equatable, Sendable {
    public let tool: String, tier: Tier, action: PlanAction, quote: String, undoable: Bool
    /// What it does, in code-written words around quoted data.
    public let words: String
}
public struct ValidPlan: Equatable, Sendable {
    public let steps: [ValidStep]
    /// Parts of the sentence that are requests but no step. Always named to the user.
    public let leftOut: [String]
    public var tier: Tier { steps.map(\.tier).max() ?? .H }
}

/// Why a form was refused. The code is all the model is told when it may try once more.
public struct PlanError: Error, Equatable, Sendable {
    public enum Code: String, Sendable, CaseIterable {
        case notOneObject = "not_one_json_object", tooLong = "too_long", badShape = "bad_shape", badVersion = "bad_version", noSteps = "no_steps", tooManySteps = "too_many_steps"
        case unknownTool = "unknown_tool", badArguments = "bad_arguments", badText = "bad_text"
        case quoteNotSaid = "quote_not_in_sentence", quoteNotRequest = "quote_is_no_request_for_that_tool", repeated = "repeated_step"
        case wordsNotSaid = "words_not_in_quote", wordsMissing = "words_missing", whenNotSaid = "when_text_not_in_quote", whenMissing = "when_text_missing", badTime = "time_not_understood"
        case badTarget = "target_does_not_match", badList = "list_does_not_match"
    }
    public let code: Code
    init(_ c: Code) { code = c }
}
/// The form is fine but the user has to say something first. `line` is code-written.
public struct PlanQuestion: Error, Equatable, Sendable { public let line: String }

/// How a valid plan goes on.
public enum PlanVerdict: Equatable, Sendable {
    /// Reads and small reversible things: at once.
    case run
    /// Read back, then a "yes".
    case confirm
    /// Read back, then a code with the hotkey held.
    case code
    case refuse(String)
}

/// Does the steps, with the code of the single command. The app's version is in JarvisTurn; tests use fakes.
public protocol PlanExecutor: Sendable {
    /// nil = still possible exactly as it was read back. Otherwise why not. Changes nothing.
    func obstacle(_ a: PlanAction) async -> String?
    func run(_ s: ValidStep) async -> StepResult
}
public struct StepResult: Sendable {
    public var done: Bool, line: String
    /// Puts back what was there before; false when it could not. nil = nothing to take back.
    public var undo: (@Sendable () async -> Bool)?
    public init(done: Bool, line: String, undo: (@Sendable () async -> Bool)? = nil) { self.done = done; self.line = line; self.undo = undo }
}

/// The model, seen from here: text in, text out. No tools, no history.
public protocol PlanModel: Sendable { func reply(system: String, user: String) async throws -> String }

extension PlanAction {
    /// One line without ids, for tests and probes.
    public func short(_ date: (Date?) -> String) -> String {
        switch self {
        case .addTask(let t, let d, _, _): return "add|\(t)|\(date(d))"
        case .moveTask(let t, let d, _): return "move|\(t.title)|\(date(d))"
        case .completeTask(let t): return "done|\(t.title)"
        case .note(let t): return "note|\(t)"
        case .expense(let a, let c, let w, let d): return "expense|\(a)|\(c)|\(w)" + (d.map { "|" + date($0) } ?? "")
        case .followUp(let p, let a, let d, _): return "follow|\(p.name)|\(a)|\(date(d))"
        case .readList(let l): return "read|\(l.rawValue)"
        case .brief: return "brief"
        case .command(let id, _): return "command|\(id)"
        }
    }
}
