import Foundation
import KitAdvice

public enum EveningRoute {
    typealias R = RitualsData.Route
    static let ritChars = Rx(R.RIT_CHARS)
    static let ums = Rx(R.UMS)
    static let commaRun = Rx(R.COMMA_RUN)
    static let leadFill = Rx(R.LEAD_FILL)
    static let spaceComma = Rx(R.SPACE_COMMA)
    static let polite = Rx(R.POLITE)
    static let spaces = Rx("\\s+")

    public static let how = R.EVENING_HOW
    public static let allDone = R.EVENING_ALL_DONE

    /// `_rit_norm`: lower case, punctuation to spaces, leading filler/verb/determiner words and trailing "please/now/karo" dropped.
    public static func norm(_ text: String) -> String {
        var words = Py.split(ritChars.sub(Py.lower(Py.prefix(text, 200)), with: " "))
        for group in R.RIT_LEAD {
            while let w = words.first, group.contains(w) { words.removeFirst() }
        }
        while words.count > 1, let w = words.last, R.RIT_TAIL.contains(w) { words.removeLast() }
        return words.joined(separator: " ")
    }

    static let startPhrases: Set<String> = Set(RitualsData.Phrases.PHRASES.map(norm))
    static let historyPhrases: Set<String> = Set(RitualsData.Phrases.HISTORY_PHRASES.map(norm))

    /// `ritual_match`: "evening" (summary + first question), "evening_history" (which evenings have answers) or nil.
    public static func match(_ text: String) -> String? {
        if Py.len(text) > 80 { return nil }
        let t = norm(text)
        if startPhrases.contains(t) { return "evening" }
        if historyPhrases.contains(t) { return "evening_history" }
        return nil
    }

    /// `_disfluent`: drop spoken fillers ("um", "uh", a leading "so like").
    static func disfluent(_ t0: String) -> String {
        var t = ums.sub(t0, with: " ")
        t = Py.strip(commaRun.sub(spaces.sub(t, with: " "), with: ","), " ,")
        t = Py.strip(leadFill.sub(t, with: ""))
        return spaceComma.sub(t, with: ",")
    }

    public static func route(_ text: String) -> String? {
        var t = Py.strip(Py.rstrip(Py.strip(text), "?.!"))
        if t.isEmpty || Py.len(t) > 400 { return nil }
        t = disfluent(t)
        t = Py.strip(polite.sub(t, with: ""))
        return match(t)
    }

    /// `evening_pending`: (key, question) still unanswered today, in order (from the `rituals.evening` READ result).
    public static func pending(_ data: JSON) -> [(key: String, question: String)] {
        let done = Set((data["answers_so_far"]?.object ?? []).map { $0.0 })
        let qs = (data["questions"]?.array ?? []).filter { $0.isObject }
        return qs.compactMap { q in
            if let k = q["key"]?.string, done.contains(k) { return nil }
            return (pyStr(q["key"]), pyStr(q["text"]))
        }
    }

    /// Python `str(v)` for a JSON value that may be missing (None).
    static func pyStr(_ v: JSON?) -> String { v.map { $0.pyStr } ?? "None" }

    /// `_evening_text`
    public static func text(kind: String, _ data: JSON) -> String {
        if kind == "evening_history" {
            let days = (data["last_evenings"]?.array ?? []).compactMap { h -> String? in
                guard h.isObject, let d = h["day"], d.truthy else { return nil }
                return d.pyStr
            }
            if days.isEmpty { return "You have no evening answers saved yet. Say evening review to start one." }
            return "You have evening answers for \(days.count) of the last 7 evenings: \(days.joined(separator: ", ")). They are on the rituals page."
        }
        let s = data["summary"]
        let summary = (s?.truthy ?? false) ? s!.pyStr : ""
        let p = pending(data)
        if p.isEmpty { return Py.strip("\(summary) \(allDone)") }
        return Py.strip("\(summary) \(p[0].question) \(how)")
    }

    /// `render` for an ok `rituals.evening` result.
    public static func render(kind: String, _ data: JSON) -> String { "(instant) " + text(kind: kind, data) }
}

public struct EveningConversation: Sendable {
    typealias R = RitualsData.Route
    public var pending: [(key: String, question: String)]
    /// When the last question was asked (monotonic seconds, the caller's clock).
    public var askedAt: Double

    public init(pending: [(key: String, question: String)], askedAt: Double) { self.pending = pending; self.askedAt = askedAt }

    /// Starts a review from the `rituals.evening` READ result (nil when every question is answered).
    public init?(data: JSON, now: Double) {
        let p = EveningRoute.pending(data)
        if p.isEmpty { return nil }
        self.init(pending: p, askedAt: now)
    }

    public static let waitSeconds = R.EVENING_WAIT_S
    public static let stopWords = R.EV_STOP
    public static let skipWords = R.EV_SKIP
    public static let notAnswerWords = R.EV_NOT_ANSWER
    public static let savedLast = R.EVENING_SAVED_LAST
    public static let stopped = R.EVENING_STOPPED
    public static let tool = "rituals.evening_answer"

    /// What the evening path proposes (CONFIRM). `origin` "evening" allows a spoken class-A "yes"; "evening_private" never does.
    public struct Proposal: Equatable, Sendable {
        public let tool: String, question: String, text: String, category: String, origin: String, tainted: Bool
    }

    /// One reply line (`_reply_events`): its text, whether it is tainted (a TTS line was playing) and its categories.
    public struct Reply: Equatable, Sendable {
        public let text: String, tainted: Bool, cats: [String]
    }

    static let chars = Rx("[^\\w' ]+")

    public static func handle(_ state: inout EveningConversation?, text: String, now: Double, ttsRecent: Bool,
                              healthFlavoured: (String) -> Bool = HealthGate.healthFlavoured,
                              propose: (Proposal) -> (refusal: String?, duplicate: Bool)) -> [Reply]? {
        guard let w = state else { return nil }
        if now - w.askedAt > waitSeconds || w.pending.isEmpty { state = nil; return nil }
        let low = Py.split(chars.sub(Py.lower(text), with: " ")).joined(separator: " ")
        if low.isEmpty || notAnswerWords.contains(low) || low.hasPrefix("confirm ") { return nil }
        if stopWords.contains(low) { state = nil; return [Reply(text: stopped, tainted: false, cats: [])] }
        if skipWords.contains(low) {
            let rest = Array(w.pending.dropFirst())
            if rest.isEmpty { state = nil; return [Reply(text: savedLast, tainted: false, cats: [])] }
            state = EveningConversation(pending: rest, askedAt: now)
            return [Reply(text: "Okay. \(rest[0].question)", tainted: false, cats: [])]
        }
        let (key, question) = w.pending[0]
        var category = RitualsData.Evening.QUESTIONS.first(where: { $0.0 == key })?.2 ?? "general"
        let isPrivate = healthFlavoured(text)
        if isPrivate { category = "health" }
        let (refusal, dup) = propose(Proposal(tool: tool, question: key, text: Py.prefix(text, 1000), category: category,
                                              origin: isPrivate ? "evening_private" : "evening", tainted: ttsRecent))
        var rest = Array(w.pending.dropFirst())
        var msg: String
        if let refusal {
            msg = refusal
            rest = w.pending  // nothing was queued: the same question stays open
        } else if dup {
            msg = "That answer is already waiting for your approval."
        } else if isPrivate {
            msg = "That sounds personal, so I'll keep it private. Approve it on the screen."
        } else {
            msg = "Save that for \(Py.lower(Py.rstrip(question, "?")))? Say yes to save it."
        }
        if !rest.isEmpty {
            state = EveningConversation(pending: rest, askedAt: now)
            msg += " Next: \(rest[0].question)"
        } else {
            state = nil
            msg += " " + savedLast
        }
        return [Reply(text: msg, tainted: ttsRecent, cats: [isPrivate ? "health" : "general"])]
    }

    public static func preview(question: String, text: String, category: String) -> String {
        let label = R.EVENING_LABELS.first(where: { $0.0 == question })?.1 ?? question
        if category == "health" || category == "relationship" { return "Save your private evening answer (\(label))" }
        return "Save your evening answer (\(label)): \(text)"
    }
}
