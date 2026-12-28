import Foundation
import JarvisCore
import JarvisSuite
import KitAdvice

public protocol HiddenAdviceStoring: Sendable {
    func hidden(at now: Date) -> Set<String>
    func hide(_ id: String, until: Date)
}

public final class InMemoryHiddenAdvice: HiddenAdviceStoring, @unchecked Sendable {
    private let lock = NSLock(); private var until: [String: Date] = [:]
    public init() {}
    public func hidden(at now: Date) -> Set<String> { lock.withLock { Set(until.filter { $0.value > now }.keys) } }
    public func hide(_ id: String, until d: Date) { lock.withLock { until[id] = d } }
}

/// What the user may say after an answer, by rules on the whole sentence.
enum FollowUp: Equatable {
    case why(String), whatElse, done(String), push(String), skip(String), drop(String), start(String)
    case yes, no, moveIt, today, smaller, changeTime
    /// Words that only name an item ("the second one"), meaningful after "Which one?".
    case name(String)

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: "^(?:" + p + ")$", options: [.caseInsensitive]) }
    private static let table: [(NSRegularExpression, (String) -> FollowUp)] = [
        (rx(#"why(?: (?:is )?(.+?)(?: (?<!the )first| on top| at the top)?| so)?"#), { .why($0) }), (rx(#"how come"#), { _ in .why("") }),
        (rx(#"what else|anything else|what'?s next|and then|more"#), { _ in .whatElse }),
        (rx(#"(?:i(?:'ve| have)? )?(?:already )?(?:done|did|finished|sent|completed)(?: with)?(?: (.+?))?(?: already)?|(?:it'?s|that'?s) (?:already )?(?:done|sent)|mark (.+?) (?:as )?done"#), { .done($0) }),
        (rx(#"(.+?) is (?:already )?(?:done|finished|sent)"#), { .done($0) }),
        (rx(#"(?:push|move|postpone|reschedule|shift) (.+?) (?:to|till|until) tomorrow|(?:do )?(it|that|this) tomorrow"#), { .push($0) }),
        (rx(#"skip(?: (.+?))?(?: today)?|not today|hide (.+?)"#), { .skip($0) }),
        (rx(#"(?:drop|delete|remove|stop) (.+?)|drop"#), { .drop($0) }),
        (rx(#"(?:start|begin|go) with (.+?)"#), { .start($0) }),
        (rx(#"yes|yeah|yep|sure|ok(?:ay)?|please do|go ahead|haan|ha|yes please"#), { _ in .yes }),
        (rx(#"no|nope|nah|no thanks|leave it|never ?mind|nahi"#), { _ in .no }),
        (rx(#"(?:yes,? )?move(?: it| that)?|(?:yes,? )?push(?: it| that)?"#), { _ in .moveIt }),
        (rx(#"(?:i'?ll )?(?:do )?(?:it )?today|keep(?: it)?"#), { _ in .today }),
        (rx(#"(?:make it )?smaller"#), { _ in .smaller }), (rx(#"change (?:its|the) time"#), { _ in .changeTime }),
    ]

    static func parse(_ raw: String) -> FollowUp? {
        let t = DayAdviceCue.plain(raw)
        guard !t.isEmpty, t.count <= 120 else { return nil }
        for (r, make) in table {
            guard let m = r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) else { continue }
            let group = (1..<max(1, m.numberOfRanges)).compactMap { Range(m.range(at: $0), in: t).map { String(t[$0]) } }.first ?? ""
            return make(group)
        }
        return .name(t)
    }
}

/// The ten minutes after an answer. In memory only, and gone when the user turns to something else.
struct AdviceSession {
    enum Pending: Equatable {
        case which(FollowUpVerb)                    // "Which one: a, b or c?" was asked for this verb
        case confirmMove(String)                    // "Move it, or drop it?"
        case nameMoves([String])                    // the overload question
        case followUpFor(String)                    // the stalled deal question
        case firstStep(String)                      // the application question
        case moveAfter(String, Date)                // the clash question
        case logContact(id: String, name: String)   // after a deal follow-up was completed
        case pickBacklog(String)
    }
    enum FollowUpVerb: Equatable { case why, done, push, skip, drop }

    var ranked: [Insight]
    /// Ids already spoken, in order. "The second one" counts in the last batch.
    var spoken: [String]
    var batch: [String]
    var focus: String?
    var pending: Pending?
    var expires: Date
    /// "Change its time, or stop it?" was the last thing said.
    var offersStop = false

    func item(_ id: String?) -> Insight? { id.flatMap { i in ranked.first { $0.id == i } } }
    var batchItems: [Insight] { batch.compactMap { item($0) } }

    enum Target: Equatable { case one(String), ask, unknown }

    private static let ordinals: [String: Int] = ["first": 0, "1st": 0, "second": 1, "2nd": 1, "third": 2, "3rd": 2, "last": -1, "one": 0, "two": 1, "three": 2]
    private static let filler: Set<String> = ["the", "my", "a", "an", "one", "task", "reminder", "item", "thing", "with", "and", "to", "for", "of"]

    /// Ordinal, then a title, organisation or programme word that fits exactly one item, then the item in focus, then a question.
    /// `unknown` means the words name something this session does not know: an ordinary command, not a follow-up.
    func resolve(_ raw: String) -> Target {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if ["", "it", "that", "this", "that one", "this one"].contains(t) {
            if let f = focus { return .one(f) }
            return batch.count == 1 ? .one(batch[0]) : .ask
        }
        let w = t.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        if let o = w.first(where: { $0 != "the" }), let n = Self.ordinals[o], w.filter({ !Self.filler.contains($0) && $0 != o }).isEmpty {
            let i = n < 0 ? batch.count - 1 : n
            return batch.indices.contains(i) ? .one(batch[i]) : .ask
        }
        let want = Set(w.filter { !Self.filler.contains($0) })
        guard !want.isEmpty else { return .unknown }
        func fits(_ x: Insight) -> Bool {
            want.isSubset(of: Set([x.title, x.org ?? "", x.contactName ?? ""].joined(separator: " ").lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)))
        }
        let spokenHits = ranked.filter { spoken.contains($0.id) && fits($0) }
        if spokenHits.count == 1 { return .one(spokenHits[0].id) }
        return spokenHits.isEmpty ? .unknown : .ask
    }

    /// Whether the sentence belongs to this session.
    func takes(_ raw: String) -> Bool {
        guard let f = FollowUp.parse(raw) else { return false }
        // Said to make Jarvis quiet, unless a task was just offered to be stopped.
        if !offersStop, Self.quiet(raw) { return false }
        switch f {
        case .whatElse: return true
        case .why(let r), .done(let r), .push(let r), .skip(let r), .drop(let r), .start(let r): return !batch.isEmpty && resolve(r) != .unknown
        case .yes, .no: return pending != nil && !isWhich
        case .moveIt: if case .confirmMove = pending { return true }; return false
        case .today, .smaller, .changeTime: return focusOrTop?.isTask ?? false
        case .name(let r):
            switch pending {
            case .which: return resolve(r) != .unknown || r.split(separator: " ").count <= 4 && !Self.asksElse(r)
            case .firstStep: return AdviceSession.isStep(raw)
            default: return false
            }
        }
    }
    private static func quiet(_ raw: String) -> Bool { DayAdviceCue.plain(raw).range(of: #"^stop (?:it|that|this|talking)$"#, options: [.regularExpression, .caseInsensitive]) != nil }
    /// A question or a command of its own is no answer to "Which one?".
    private static func asksElse(_ s: String) -> Bool {
        s.range(of: #"^(?:(?:what|how)(?! about\b)|what'?s|who|when|where|why|open|close|show|remind|add|set|mute|unmute|stop|search|play|call)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    private var isWhich: Bool { if case .which = pending { return true }; return false }
    var focusOrTop: Insight? { item(focus ?? batch.first) }

    /// Free text is taken as the first step only when nothing else could want it: short, no question, no time, no command, nothing about health.
    static func isStep(_ raw: String) -> Bool {
        let n = raw.split(whereSeparator: \.isWhitespace).count
        guard (2...12).contains(n), !raw.contains(where: \.isNumber), !raw.contains("?"), !HealthClauses.matches(raw), !Crisis.isCrisis(raw), DashboardCommand.parse(raw) == nil,
              raw.range(of: #"^\s*(?:show|open|close|hide|list|delete|remove|cancel|snooze|stop|remember|forget|note|add|set|turn|spent|paid|brief|review|undo)\b"#, options: [.regularExpression, .caseInsensitive]) == nil,
              raw.range(of: #"\b(?:today|tonight|tomorrow|morning|afternoon|evening|noon|midnight|week|(?:mon|tues|wednes|thurs|fri|satur|sun)day|kal|subah|shaam)\b"#,
                        options: [.regularExpression, .caseInsensitive]) == nil      // a sentence with a time is a reminder of its own
        else { return false }
        let kind = IntentClassifier(router: nil, clock: { WallClock(date: Date(), timeZone: .current) }).decideRules(raw).kind
        return kind == .OTHER || kind == .CLARIFY
    }
}
