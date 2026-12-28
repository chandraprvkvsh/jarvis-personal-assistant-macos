import Foundation

public enum IntentKind: String, Sendable, CaseIterable {
    case CRISIS, COMMAND, LOG, ASK, ADVISE, REMIND, CHAT, CLARIFY, NOOP, OTHER
}

public struct Intent: Equatable, Sendable {
    public var kind: IntentKind
    public var domains: [String] = []
    public var sensitivities: [String] = []
    public var confidence: Double = 0
    public var reason: String = ""
    public var routerMatched: Bool = false
    public var tool: String? = nil
    public var args: JSON = .object([])
    public var missing: [String] = []       // REMIND: fields still to ask for
    public var reply: String? = nil         // a fixed spoken line
    public var subject: String? = nil       // the earlier utterance a one-word answer refers to
    public var source: String = "rules"     // rules | router | model

    public init(_ kind: IntentKind, domains: [String] = [], sensitivities: [String] = [], confidence: Double = 0, reason: String = "",
                routerMatched: Bool = false, tool: String? = nil, args: JSON = .object([]), missing: [String] = [],
                reply: String? = nil, subject: String? = nil, source: String = "rules") {
        self.kind = kind; self.domains = domains; self.sensitivities = sensitivities; self.confidence = confidence
        self.reason = reason; self.routerMatched = routerMatched; self.tool = tool; self.args = args; self.missing = missing
        self.reply = reply; self.subject = subject; self.source = source
    }
}

/// One earlier turn of the conversation.
public struct Turn: Equatable, Sendable {
    public let role: String
    public let content: String
    public init(role: String, content: String) { self.role = role; self.content = content }
}

public enum RouterResult: Equatable, Sendable {
    case reply(text: String, kind: String)
    case match(tool: String, args: JSON, kind: String)
}

/// The existing fast router (Jarvis's own command router on the Mac). Not part of this package.
public protocol FastRouter: Sendable {
    func route(_ text: String, today: LocalDate?, now: WallClock?) -> RouterResult?
}

/// What the optional intent model answered: a JSON object, or text that should parse to one.
public enum IntentModelReply: Sendable {
    case json(JSON)
    case text(String)
}

public typealias IntentModel = @Sendable (String, [String]) async throws -> IntentModelReply

public struct IntentClassifier: Sendable {
    typealias D = RuleData.Intent
    public static let clarifyQuestion = D.CLARIFY_QUESTION
    /// A bare emotional statement ("i feel anxious") is not a loggable fact: one gentle question, no write, no model call.
    public static let emotionQuestion = D.EMOTION_QUESTION
    public static let minConfidence = D.MIN_CONFIDENCE
    public static let maxInputChars = D.MAX_INPUT_CHARS

    public let router: FastRouter?
    public let clock: @Sendable () -> WallClock
    public let modelTimeout: Double

    public init(router: FastRouter?, clock: @escaping @Sendable () -> WallClock, modelTimeout: Double = 20.0) {
        self.router = router
        self.clock = clock
        self.modelTimeout = modelTimeout
    }

    // MARK: normalisation

    static let homoglyphs: [Unicode.Scalar: Unicode.Scalar] = {
        var d: [Unicode.Scalar: Unicode.Scalar] = [:]
        for (k, v) in D._HOMOGLYPHS { if let a = k.unicodeScalars.first, let b = v.unicodeScalars.first { d[a] = b } }
        return d
    }()

    /// NFKC, no invisible or control characters, look-alikes folded, spaces collapsed.
    public static func normalize(_ text: String) -> String {
        let t = Py.nfkc(text)
        var out = String.UnicodeScalarView()
        for c in t.unicodeScalars {
            if Py.isSpace(c) { out.append(" "); continue }
            if Py.isDroppedCategory(c) { continue }
            var x = homoglyphs[c] ?? c
            if x == "\u{2019}" || x == "\u{2018}" { x = "'" }
            out.append(x)
        }
        return Py.strip(RxCache.get("\\s+").sub(String(out), with: " "))
    }

    static func lowerNorm(_ text: String) -> String { Py.lower(normalize(text)) }

    // MARK: typo tolerance

    static func osa1(_ a0: String, _ b0: String) -> Bool {
        let a = Py.scalars(a0), b = Py.scalars(b0)
        if a == b { return true }
        let la = a.count, lb = b.count
        if abs(la - lb) > 1 { return false }
        if la == lb {
            let diff = (0..<la).filter { a[$0] != b[$0] }
            if diff.count == 1 { return true }
            return diff.count == 2 && diff[1] == diff[0] + 1 && a[diff[0]] == b[diff[1]] && a[diff[1]] == b[diff[0]]
        }
        let (s, lg) = la < lb ? (a, b) : (b, a)
        for i in 0..<lg.count {
            var x = lg
            x.remove(at: i)
            if x == s { return true }
        }
        return false
    }

    static let shortTypos: [String: [String]] = Dictionary(D._SHORT_TYPOS, uniquingKeysWith: { a, _ in a })

    /// re.sub(r"(.)\1", r"\1", s)
    static func undouble(_ s: String) -> String {
        let sc = Py.scalars(s)
        var out: [Unicode.Scalar] = []
        var i = 0
        while i < sc.count {
            if i + 1 < sc.count, sc[i] == sc[i + 1], sc[i] != "\n" { out.append(sc[i]); i += 2 } else { out.append(sc[i]); i += 1 }
        }
        return Py.string(out)
    }

    static func verbMatch(_ tok: String, _ verb: String) -> Bool {
        if tok == verb { return true }
        let lt = Py.len(tok), lv = Py.len(verb)
        if lv >= 5 { return lt >= 4 && osa1(tok, verb) }
        let sortedTok = Py.scalars(tok).sorted(by: { $0.value < $1.value }), sortedVerb = Py.scalars(verb).sorted(by: { $0.value < $1.value })
        if lt == lv && sortedTok == sortedVerb && osa1(tok, verb) {
            return true
        }
        return (lt == lv + 1 && undouble(tok) == verb && verb != "log") || (shortTypos[verb] ?? []).contains(tok)
    }

    /// Fix one typo in the leading command verb ('remnid me to call mum' -> 'remind me to call mum'). Verbs only.
    public static func repairLeadVerb(_ text: String) -> String {
        var toks = Py.split(text, sep: " ")
        for i in 0..<min(6, toks.count) {
            let tok = toks[i]
            let bare = Py.strip(Py.lower(tok), ",.:;!?")
            if D._FILL.contains(bare) { continue }
            for verb in D._LEAD_VERBS where bare != verb && verbMatch(bare, verb) && !D._REAL_WORDS.contains(bare) {
                let keptTail = Py.slice(tok, Py.len(Py.rstrip(tok, ",.:;!?")), nil)
                toks[i] = verb + keptTail
                return toks.joined(separator: " ")
            }
            break
        }
        return toks.joined(separator: " ")
    }

    // MARK: rules

    static let negation = Rx(D._NEGATION)
    static let forget = Rx(D._FORGET)
    static let decline = Rx(D._DECLINE)
    static let questionStart = Rx(D._QUESTION_START)
    static let politeRequest = Rx(D._POLITE_REQUEST)
    static let advise = Rx(D._ADVISE)
    static let distress = Rx(D._DISTRESS)
    static let logCueStart = Rx(D._LOG_CUE_START)
    static let logCueHinglish = Rx(D._LOG_CUE_HINGLISH)
    static let remind = Rx(D._REMIND)
    static let greeting = Rx(D._GREETING)
    static let taskCue = Rx(D._TASK_CUE)
    static let activity = Rx(D._ACTIVITY)
    static let past = Rx(D._PAST)
    static let feelingOnly = Rx(D._FEELING_ONLY)
    static let ansLog = Rx(D._ANS_LOG)
    static let ansAdvise = Rx(D._ANS_ADVISE)
    static let ansTalk = Rx(D._ANS_TALK)
    static let ansLogNote = Rx(D._ANS_LOG_NOTE)
    static let hiNumLead = Rx(D._HI_NUM_LEAD)
    static let keepInMindTimed = Rx(D._KEEP_IN_MIND_TIMED)
    static let hiWhen = Rx(D._HI_WHEN)
    static let hiPoliteRemind = Rx(D._HI_POLITE_REMIND)
    static let emotionStatement = Rx(D._EMOTION_STATEMENT)
    static let domainRx: [(String, Rx)] = D._DOMAINS.map { ($0.0, Rx($0.1)) }
    static let sensRx: [(String, Rx)] = D._SENS.map { ($0.0, Rx($0.1)) }
    static let kya = Rx("\\bkya\\b")

    public static func domains(for text: String) -> [String] {
        let t = lowerNorm(text)
        let scored = domainRx.map { (n: $0.1.finditer(t).count, d: $0.0) }.filter { $0.n > 0 }
        return Array(Py.stableSorted(scored) { $0.n > $1.n }.prefix(3).map { $0.d })
    }

    public static func sensitivities(for text: String) -> [String] {
        let t = lowerNorm(text)
        return sensRx.filter { $0.1.search(t) != nil }.map { $0.0 }
    }

    static func hasFuzzyAdvice(_ low: String) -> Bool {
        Py.split(low).contains { w in Py.len(w) >= 6 && D._ADVICE_VERBS.contains { osa1(Py.strip(w, ",.!?"), $0) } }
    }

    public static func isQuestion(_ low: String) -> Bool {
        if politeRequest.match(low) != nil || hiPoliteRemind.match(low) != nil { return false }
        // a Hinglish number + time unit at the start ("do ghante baad") is two hours, not the English question verb "do"
        let start = questionStart.match(low) != nil && hiNumLead.match(low) == nil
        return low.hasSuffix("?") || start || kya.search(low) != nil
    }

    /// "remind me", "yaad dilana", ..., or "yaad rakhna" with a time in the same sentence.
    static func remindCueFound(_ low: String) -> Bool {
        remind.search(low) != nil || (keepInMindTimed.search(low) != nil && hiWhen.search(low) != nil)
    }

    public static func hasLogCue(_ low: String) -> Bool {
        logCueStart.match(low) != nil || logCueHinglish.search(low) != nil || taskCue.match(low) != nil
    }

    static func resolveFollowup(_ low: String, _ history: [Turn]?) -> Intent? {
        let turns = history ?? []
        guard turns.count >= 2 else { return nil }
        let last = turns[turns.count - 1]
        guard last.role == "assistant" || last.role == "system" else { return nil }
        let emotion = Py.lower(last.content).contains(Py.lower(emotionQuestion))
        guard emotion || Py.lower(last.content).contains(Py.lower(clarifyQuestion)) else { return nil }
        guard let prev = turns.dropLast().last(where: { $0.role == "user" })?.content, !prev.isEmpty else { return nil }
        // the answer to the gentle question: a note, or a conversation (advice path: health gate, no tools)
        if emotion {
            if ansLogNote.match(low) != nil || ansLog.match(low) != nil {
                return Intent(.LOG, domains: domains(for: prev), sensitivities: sensitivities(for: prev), confidence: 0.9, reason: "followup_log", subject: prev)
            }
            if ansTalk.match(low) != nil || ansAdvise.match(low) != nil {
                return Intent(.ADVISE, domains: domains(for: prev), sensitivities: uniq(sensitivities(for: prev) + ["mental_health"]), confidence: 0.9,
                              reason: "followup_talk", subject: prev)
            }
            return nil
        }
        if ansLog.match(low) != nil {
            return Intent(.LOG, domains: domains(for: prev), sensitivities: sensitivities(for: prev), confidence: 0.9, reason: "followup_log", subject: prev)
        }
        if ansAdvise.match(low) != nil {
            return Intent(.ADVISE, domains: domains(for: prev), sensitivities: sensitivities(for: prev), confidence: 0.9, reason: "followup_advise", subject: prev)
        }
        return nil
    }

    static let remindFill = Rx("\\b(?:please|pls|can you|could you|would you)\\b", ci: true)
    static let remindPolite = Rx("^kya (?:tum|aap|ap)\\b|\\b(?:sakte|sakti|sakoge|sakogi|sakenge)(?: ho| hain| hai)?\\b", ci: true)
    // "do" after "yaad dilana" is the polite "do" unless a time unit follows ("yaad dilana do ghante baad": two hours)
    static let remindCue = Rx(
        "\\bset (?:a |an )?reminder (?:to|for|that)?\\b|\\bremind me\\b(?: to| that| about)?|\\bremind(?:er)? (?:laga|set|bana|add)\\w*(?: kar)?(?: do| lo| dena)?\\b"
            + "|\\bmujhe\\b|\\byaad dila\\w*\\b(?:\\s+(?:kar\\s+do|do|lo|dena|dijiye|dijyo|karo)(?!\\s+(?:ghante|ghanta|ghanton|baje|minute|minutes|minat|mins?|din|hafte|mahine)\\b))?"
            + "|\\byaad dilado\\b|\\byaad rakh(?:na|ni|o|ana|iyo|en)\\b|\\bdila\\w*\\b(?:\\s+(?:do|lo))?",
        ci: true)
    static let remindLead = Rx("^(?:to|that|ki|ko)\\s+", ci: true)
    static let titleParticle = Rx(D._TITLE_PARTICLE)
    static let selfWord = Rx(D._SELF)
    static let selfShapes = Rx(D._SELF_SHAPES)
    static let notSelfAdvice = Rx(D._NOT_SELF_ADVICE)
    static let selfImplied = Rx(D._SELF_IMPLIED)
    static let shortChoice = Rx(D._SHORT_CHOICE)
    static let deictic = Rx(D._DEICTIC)

    /// A naturally worded request for advice about the user's own situation or decision (no explicit advice cue): first
    /// person / own-situation only, never a lookup of their data or a general or technical question.
    static func adviceAboutSelf(_ low: String) -> Bool {
        if notSelfAdvice.search(low) != nil { return false }
        if shortChoice.match(low) != nil { return true }
        if selfShapes.search(low) == nil { return false }
        return selfWord.search(low) != nil || selfImplied.search(low) != nil || deictic.search(low) != nil
    }

    /// The fast router's "that is a question, so I have not done anything" reply (kind no_action) gives way to the advice path
    /// when the rules read the same text as advice. Nothing was going to run either way; the user gets an answer.
    func yieldsToAdvice(_ text: String) -> Bool { decideRules(text).kind == .ADVISE }

    func remindIntent(_ raw: String, today: LocalDate?, now: WallClock?) -> Intent {
        var body = IntentClassifier.normalize(raw)
        body = IntentClassifier.remindFill.sub(body, with: " ")
        body = IntentClassifier.remindPolite.sub(body, with: " ")
        body = IntentClassifier.remindCue.sub(body, with: " ")
        body = IntentClassifier.remindLead.sub(Py.strip(RxCache.get("\\s+").sub(body, with: " "), " ,.:;-"), with: "")
        let (rawTitle, due, clock) = RouterTime.splitReminderWhen(body, today: today, now: now ?? self.clock())
        let title = Py.strip(IntentClassifier.titleParticle.sub(Py.strip(rawTitle, " ,.:;-"), with: ""), " ,.:;-")
        var args: [(String, JSON)] = [("title", .string(Py.prefix(title, 200)))]
        var missing: [String] = []
        if title.isEmpty { missing.append("title") }
        if let d = due, let c = clock, !d.isEmpty, !c.isEmpty { args.append(("when", .string("\(d)T\(c)"))) } else { missing.append("when") }
        return Intent(.REMIND, domains: IntentClassifier.domains(for: raw), sensitivities: IntentClassifier.sensitivities(for: raw),
                      confidence: 0.9, reason: "remind_cue", tool: "momentum.add_reminder", args: .object(args), missing: missing)
    }

    /// Rules only (no crisis check, no router, no model). OTHER when nothing matched, CLARIFY when two did.
    public func decideRules(_ text: String, history: [Turn]? = nil) -> Intent {
        typealias C = IntentClassifier
        let raw = C.normalize(text)
        if raw.isEmpty { return Intent(.OTHER, confidence: 1.0, reason: "empty") }
        let head = Py.prefix(raw, C.maxInputChars)
        let dom = C.domains(for: head), sens = C.sensitivities(for: head)
        let low = Py.prefix(Py.lower(raw), C.maxInputChars)
        if let f = C.resolveFollowup(low, history) { return f }
        if Py.len(raw) > C.maxInputChars {
            if C.advise.search(low) != nil || C.hasFuzzyAdvice(low) { return Intent(.ADVISE, domains: dom, sensitivities: sens, confidence: 0.7, reason: "too_long_advise") }
            return Intent(.OTHER, domains: dom, sensitivities: sens, confidence: 1.0, reason: "too_long")
        }
        let plain = C.forget.sub(low, with: " ")
        if C.decline.search(plain) != nil { return Intent(.NOOP, domains: dom, sensitivities: sens, confidence: 0.95, reason: "declined", reply: "Okay, I won't.") }
        if C.distress.search(low) != nil {
            var s = sens
            if !s.contains("mental_health") { s.append("mental_health") }
            return Intent(.ADVISE, domains: dom, sensitivities: s, confidence: 0.9, reason: "distress")
        }
        let negated = C.negation.search(plain) != nil
        if !negated && C.remindCueFound(low) && !C.isQuestion(low) { return remindIntent(raw, today: nil, now: nil) }
        let adv = C.advise.search(low) != nil || C.hasFuzzyAdvice(low) || C.adviceAboutSelf(low)
        let cue = C.hasLogCue(low)
        if adv && cue && !negated { return Intent(.CLARIFY, domains: dom, sensitivities: sens, confidence: 0.4, reason: "log_and_advise", reply: C.clarifyQuestion) }
        if adv { return Intent(.ADVISE, domains: dom, sensitivities: sens, confidence: 0.9, reason: "advise_cue") }
        if C.greeting.match(low) != nil { return Intent(.CHAT, confidence: 0.95, reason: "greeting") }
        if C.isQuestion(low) { return Intent(.ASK, domains: dom, sensitivities: sens, confidence: 0.85, reason: "question") }
        if negated { return Intent(.NOOP, domains: dom, sensitivities: sens, confidence: 0.8, reason: "negated") }
        let act = C.activity.search(low) != nil
        if cue { return Intent(.LOG, domains: dom, sensitivities: sens, confidence: 0.9, reason: "log_cue") }
        if C.emotionStatement.match(low) != nil {  // a feeling, not a loggable fact: ask once, gently
            return Intent(.CLARIFY, domains: dom, sensitivities: sens, confidence: 0.4, reason: "emotion", reply: C.emotionQuestion)
        }
        if act && C.past.search(low) != nil && Py.split(low).count >= 2 { return Intent(.LOG, domains: dom, sensitivities: sens, confidence: 0.8, reason: "past_event") }
        if Py.split(low).count <= 8 && (act || C.feelingOnly.match(low) != nil) {
            return Intent(.CLARIFY, domains: dom, sensitivities: sens, confidence: 0.4, reason: "bare_topic", reply: C.clarifyQuestion)
        }
        return Intent(.OTHER, domains: dom, sensitivities: sens, confidence: 0.0, reason: "no_rule")
    }

    // MARK: router (step 2)

    func fromRouter(_ text: String, today: LocalDate?, now: WallClock?) -> Intent? {
        guard let router = router, let res = router.route(text, today: today, now: now) else { return nil }
        let dom = IntentClassifier.domains(for: text), sens = IntentClassifier.sensitivities(for: text)
        switch res {
        case let .reply(t, kind):
            return Intent(.COMMAND, domains: dom, sensitivities: sens, confidence: 1.0, reason: kind == "no_action" ? "router_no_action" : "router_reply",
                          routerMatched: true, reply: t, source: "router")
        case let .match(tool, args, kind):
            if tool == "momentum.add_reminder" {
                return Intent(.REMIND, domains: dom, sensitivities: sens, confidence: 1.0, reason: "router_reminder", routerMatched: true, tool: tool, args: args, source: "router")
            }
            if tool == "momentum.add_task" && kind == "reminder_task" {
                return Intent(.REMIND, domains: dom, sensitivities: sens, confidence: 1.0, reason: "router_reminder_no_time", routerMatched: true,
                              tool: "momentum.add_reminder", args: .object([("title", args["title"] ?? .null)]), missing: ["when"], source: "router")
            }
            let k: IntentKind = D._READ_PREFIXES.contains(where: { tool.hasPrefix($0) }) ? .ASK : (D._LOG_TOOLS.contains(tool) ? .LOG : .COMMAND)
            return Intent(k, domains: dom, sensitivities: sens, confidence: 1.0, reason: "router_match", routerMatched: true, tool: tool, args: args, source: "router")
        }
    }

    // MARK: model (step 4)

    static func pyFloat(_ v: JSON?) -> Double? {
        guard let v = v else { return 0.0 }
        switch v {
        case let .int(i): return Double(i)
        case let .double(d): return d
        case let .bool(b): return b ? 1 : 0
        case let .string(s): return Double(Py.replace(Py.strip(s), "_", ""))
        default: return nil
        }
    }

    static func iterStrings(_ v: JSON?) -> [String] {
        switch v {
        case let .array(a)?: return a.compactMap { $0.string }
        case let .string(s)?: return s.unicodeScalars.map { String($0) }
        case let .object(o)?: return o.map { $0.0 }
        default: return []
        }
    }

    func askModel(_ model: @escaping IntentModel, _ text: String, _ history: [Turn]?) async -> Intent? {
        let ctx = (history ?? []).suffix(4).map { "\($0.role): \(Py.prefix($0.content, 300))" }
        let input = Py.prefix(text, IntentClassifier.maxInputChars)
        let reply: IntentModelReply
        do {
            reply = try await withTimeout(modelTimeout) { try await model(input, Array(ctx)) }
        } catch {
            return nil
        }
        var data: JSON
        switch reply {
        case let .json(j): data = j
        case let .text(t): guard let j = try? JSON.parse(t) else { return nil }; data = j
        }
        guard data.isObject else { return nil }
        let kindText = (data["kind"] ?? .string("")).pyStr.uppercased()
        guard let conf = IntentClassifier.pyFloat(data["confidence"]) else { return nil }
        guard let kind = IntentKind(rawValue: kindText), RuleData.Intent.MODEL_KINDS.contains(kindText), conf >= 0, conf <= 1 else { return nil }
        let known = Set(IntentClassifier.domainRx.map { $0.0 }), knownS = Set(IntentClassifier.sensRx.map { $0.0 })
        let dom = IntentClassifier.iterStrings(data["domains"]).filter { known.contains($0) }
        let sen = IntentClassifier.iterStrings(data["sensitivities"]).filter { knownS.contains($0) }
        return Intent(kind, domains: Array(uniq(IntentClassifier.domains(for: text) + dom).prefix(4)),
                      sensitivities: uniq(IntentClassifier.sensitivities(for: text) + sen), confidence: conf, reason: "model", source: "model")
    }

    static func clarify(_ base: Intent) -> Intent {
        Intent(.CLARIFY, domains: base.domains, sensitivities: base.sensitivities, confidence: min(base.confidence, 0.5),
               reason: base.reason.isEmpty ? "low_confidence" : base.reason, reply: clarifyQuestion)
    }

    /// Classify one utterance.
    public func classify(_ text: String, history: [Turn]? = nil, model: IntentModel? = nil, today: LocalDate? = nil, now: WallClock? = nil) async -> Intent {
        typealias C = IntentClassifier
        if Crisis.isCrisis(text) || Crisis.isCrisis(C.normalize(text)) { return Intent(.CRISIS, confidence: 1.0, reason: "crisis") }
        let norm = C.normalize(text)
        if norm.isEmpty { return Intent(.OTHER, confidence: 1.0, reason: "empty") }
        let normLow = Py.lower(norm)
        let low = Py.len(norm) <= C.maxInputChars ? C.repairLeadVerb(normLow) : normLow
        let plain = C.forget.sub(low, with: " ")
        let negated = C.decline.search(plain) != nil || C.negation.search(plain) != nil
        if !negated && Py.len(norm) <= 400 {
            var routed = fromRouter(low != normLow ? low : norm, today: today, now: now)
            // "that is a question, so I have not done anything": an advice question goes to advice instead
            if let r = routed, r.reason == "router_no_action", yieldsToAdvice(low) { routed = nil }
            if let routed = routed,
               !((routed.kind == .LOG || routed.kind == .COMMAND) && C.isQuestion(low) && C.politeRequest.match(low) == nil) {
                return routed
            }
        }
        var rules = decideRules(low, history: history)
        if rules.kind == .REMIND, let today = today {
            rules = remindIntent(Py.len(norm) <= C.maxInputChars ? C.repairLeadVerb(norm) : norm, today: today, now: now)
        }
        guard rules.kind == .OTHER || rules.kind == .CLARIFY, let model = model else { return rules }
        if rules.reason == "bare_topic" { return rules }
        let got = await askModel(model, norm, history)
        if got == nil || got!.confidence < C.minConfidence {
            return C.clarify(rules.kind == .CLARIFY ? rules : (got ?? rules))
        }
        return got!
    }
}

func uniq(_ a: [String]) -> [String] {
    var seen = Set<String>()
    return a.filter { seen.insert($0).inserted }
}

struct TimeoutError: Error {}

/// Run `op`, giving up after `seconds` (the losing task is cancelled).
func withTimeout<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { g in
        g.addTask { try await op() }
        g.addTask {
            try await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
            throw TimeoutError()
        }
        guard let first = try await g.next() else { throw TimeoutError() }
        g.cancelAll()
        return first
    }
}
