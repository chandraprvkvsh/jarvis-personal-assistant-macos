import Foundation
import CryptoKit
import JarvisCore
import JarvisCrm
import JarvisJournal
import JarvisAdvisor

struct PersonRef: Equatable, Sendable { var id: String; var name: String }

/// One change to the deals notes, the journal or a follow-up, with everything in it already looked up. Runs as it is, or waits for a yes.
struct LogChange: Equatable, Sendable {
    enum Op: Equatable, Sendable {
        case note(String)
        case expense(amount: Double, currency: String, what: String)
        case decision(String, confidence: Int?)
        case contact(name: String, org: String?, role: String)
        case interaction(kind: String, with: PersonRef, about: String)
        /// Someone who is not in the contacts yet: both are saved.
        case newPerson(kind: String, name: String, about: String)
        case deal(title: String, org: String?)
        case stage(id: String, title: String, DealStage)
        case application(String, status: AppStatus?, deadline: Date?)
        case person(PersonRef, PersonField, String)
        case followUp(PersonRef, about: String, due: Date, dueText: String)
        case moveFollowUp(task: UUID, PersonRef, due: Date, dueText: String)
        case resolveDecision(String)
        case delete(StoredKind, id: String, label: String)
        case restore(file: String, id: String, label: String)
        case editNote(id: String, String)
        case editExpense(id: String, amount: Double?, currency: String?, what: String?)
        case editDecision(id: String, text: String?, confidence: Int?)
        case completeTask(UUID, title: String)
        case deleteTask(UUID, title: String)
    }
    var op: Op
    /// When it happened, which may be before today.
    var at: Date
    /// The user's words, kept as evidence when a task is completed.
    var words: String

    /// What stands there now, when something is written over.
    var was: String?

    /// Binds a yes to exactly this change.
    var digest: String { SHA256.hash(data: Data("\(op)|\(at.timeIntervalSince1970)".utf8)).map { String(format: "%02x", $0) }.joined() }

    /// The name the approval policy knows.
    var tool: String {
        switch op {
        case .interaction, .newPerson: return "crm_hub.log_interaction"
        case .application: return "crm_hub.add_task"
        case .note, .expense, .decision: return "notes.quick_note"
        case .delete, .deleteTask: return AdviceAction.recoverable
        default: return "logging.other"      // not on the voice list
        }
    }
    /// The question, without its mark. It starts with "Shall I" so that, heard back through the microphone, it is not an order.
    func preview(_ day: (Date) -> String) -> String {
        switch op {
        case .note(let t): return "Shall I save a note: \(t)"
        case .expense(let a, let c, let w): return "Shall I log \(JournalRouter.moneyText(a, c)) on \(w)"
        case .decision(let t, _): return "Shall I record the decision: \(t)"
        case .newPerson(let k, let n, let about): return "Shall I add \(n) to your contacts and log \(Self.article(k)) \(k)" + (about.isEmpty ? "" : " about \(about)")
        case .interaction(let k, let p, let about): return "Shall I log \(Self.article(k)) \(k) with \(p.name)" + (about.isEmpty ? "" : " about \(about)")
        case .application(let p, _, let d): return "Shall I track an application to \(p)" + (d.map { ", due \(day($0))" } ?? "")
        case .delete(let k, _, let label): return "Shall I delete the \(k.rawValue) \"\(label)\""
        case .completeTask(_, let t): return "Is \"\(t)\" done too"
        case .deleteTask(_, let t): return "Shall I delete \"\(t)\""
        case .stage(_, let t, let s): return "Shall I move the deal \"\(t)\" to \(s.rawValue)"
        case .person(let p, let f, let v): return "Shall I change the \(f == .name ? "name" : f == .org ? "company" : "role") of \(p.name) to \"\(v)\""
        case .followUp(let p, let about, let due, _): return "Shall I set a follow-up with \(p.name)" + (about.isEmpty ? "" : " about \(about)") + ", due \(day(due))"
        case .moveFollowUp(_, let p, let due, _): return "Shall I move the follow-up with \(p.name) to \(day(due))"
        case .contact(let n, let org, _): return "Shall I add \(n) to your contacts" + (org.map { ", at \($0)" } ?? "")
        case .deal(let t, _): return "Shall I add the deal \"\(t)\""
        case .restore(_, _, let label): return "Shall I restore \"\(label)\""
        case .editNote(_, let t): return "Shall I change the note" + (was.map { " \"\($0)\"" } ?? "") + " to: \(t)"
        case .editExpense(_, let a, let c, let w): return "Shall I change the expense" + (was.map { " \"\($0)\"" } ?? "") + " to " + [a.map { JournalRouter.moneyText($0, c ?? "INR") }, w].compactMap { $0 }.joined(separator: " on ")
        case .editDecision(_, let t, let c): return "Shall I change the decision" + (was.map { " \"\($0)\"" } ?? "") + " to " + [t, c.map { "\($0) percent sure" }].compactMap { $0 }.joined(separator: ", ")
        default: return "Shall I make that change"
        }
    }
    static func article(_ w: String) -> String { "aeiou".contains(w.first ?? "x") ? "an" : "a" }
}

/// Lets one turn at a time through, in order.
actor TurnLock {
    private var busy = false, waiting: [CheckedContinuation<Void, Never>] = []
    func take() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func give() { if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() } }
}

/// Carries a change that needs approval from `LogRouter` to `LocalBackend`, for a door that has the approval card. Task-local, one per turn.
final class LogTurn: @unchecked Sendable {
    @TaskLocal static var current: LogTurn?
    struct Proposal { let id: String; let change: LogChange; let preview: String }
    private let lock = NSLock(); private var stored: Proposal?
    var proposal: Proposal? { get { lock.withLock { stored } } set { lock.withLock { stored = newValue } } }
}

extension LocalBackend { static func logRouter(of routers: [UtteranceRouter]) -> LogRouter? { LogRouter.find(in: routers) } }
