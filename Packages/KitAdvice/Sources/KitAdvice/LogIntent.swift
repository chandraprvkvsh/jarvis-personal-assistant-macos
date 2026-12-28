import Foundation

public enum LogProposalResult: Equatable, Sendable {
    case proposal(LogProposal)
    case clarify(question: String)
    case unsupported(reason: String, code: String)
}

public struct LogProposal: Equatable, Sendable {
    public let tool: String
    public let args: JSON
    public let readback: String          // plain words, ends with a question
    public let approvalClass: String     // "A" | "B" | "HEALTH" | "PHYSICAL"
    public let classifierChosen: Bool    // never router-matched: forces CONFIRM, no convenience mode
    public let idempotencySeed: String   // stable for the same write on the same day
}

public enum LogIntent {
    typealias D = RuleData.LogIntent
    typealias I = RuleData.Intent

    public static let voiceClass: [String: String] = [
        "crm_hub.add_task": "A", "crm_hub.complete_task": "A", "crm_hub.log_interaction": "A",
        "focus_guard.log_distraction": "A", "focus_guard.log_life": "A", "notes.quick_note": "A", "momentum.add_reminder": "A",
        "rituals.evening_answer": "A",
        "momentum.mark_done": "B", "momentum.add_task": "B", "momentum.snooze_reminder": "B", "memory.forget": "B",
        "momentum.capture_note": "B",
    ]

    static let area: [String: String] = Dictionary(D._AREA, uniquingKeysWith: { a, _ in a })

    public static func approvalClass(for tool: String) -> String {
        if D.HEALTH_TOOLS.contains(tool) { return "HEALTH" }
        if let v = voiceClass[tool], v == "A" || v == "B" { return v }
        return "PHYSICAL"
    }

    static func seed(_ tool: String, _ args: JSON, _ today: LocalDate) -> String {
        let blob = JSON.array([.string(tool), args, .string(today.iso)]).dumps(sortKeys: true)
        return String(SHA256.hex(blob).prefix(16))
    }

    static func words(_ s: String, _ n: Int) -> String {
        let w = Py.split(s)
        return w.prefix(n).joined(separator: " ") + (w.count > n ? "…" : "")
    }

    static func clean(_ s: String) -> String { Py.strip(RxCache.get("\\s+").sub(s, with: " "), " ,.:;-") }

    static let hinglishTail = Rx(D._HINGLISH_TAIL)
    static let leadFill = Rx(D._LEAD_FILL)
    static let logCueStart = Rx(I._LOG_CUE_START)
    static let logCueHinglish = Rx(I._LOG_CUE_HINGLISH)
    static let taskCue = Rx(I._TASK_CUE)
    static let thatLead = Rx("^(?:that|this|ki|ye|yeh)\\s+", ci: true)
    static let taskLead = Rx("^(?:task|todo|to-do)\\b[ :,-]*|^add (?:a )?(?:task|todo)\\b[ :,-]*", ci: true)
    static let minutesRx = Rx(D._DURATION)
    static let rx: [String: Rx] = Dictionary(D._RX.map { ($0.0, Rx($0.1)) }, uniquingKeysWith: { a, _ in a })
    static let meal = Rx(D._MEAL)
    static let person = Rx(D._PERSON)
    static let workWords = Rx("\\b(?:meeting|investor|client|deal)\\b")
    static let callWords = Rx("\\b(?:call|called|spoke)\\b")
    static let mealWith = Rx("\\b(?:dinner|lunch|coffee) with (?!(?:a|an|the|some|my own)\\b)")

    static func body(_ raw: String) -> String {
        var t = leadFill.sub(IntentClassifier.normalize(raw), with: "")
        t = logCueStart.sub(t, with: "", count: 1)
        t = hinglishTail.sub(t, with: "")
        t = logCueHinglish.sub(t, with: " ")
        t = thatLead.sub(clean(t), with: "")
        return clean(taskLead.sub(t, with: ""))
    }

    static func minutes(_ text: String) -> Int? {
        guard let m = minutesRx.search(text), let g = m.group(1), let mins = RouterTime.parseDuration(g) else { return nil }
        return (1...1440).contains(mins) ? mins : nil
    }

    static func classifyTarget(_ body: String, taskCue: Bool, today: LocalDate) -> (String, JSON)? {
        let low = Py.lower(body)
        if taskCue {
            var (title, due, when) = RouterTime.splitWhen(body, today: today)
            if let w = when { title = "\(title) \(w)" }
            var args: [(String, JSON)] = [("title", .string(Py.prefix(clean(title), 200)))]
            if let d = due { args.append(("due_date", .string(d))) }
            return (args[0].1.string ?? "").isEmpty ? nil : ("momentum.add_task", .object(args))
        }
        if rx["symptom"]!.search(low) != nil { return ("vitalis.log_symptom", .object([("symptom", .string(Py.prefix(body, 500)))])) }
        if rx["sleep"]!.search(low) != nil {
            return ("vitalis.quick_log", .object([("kind", .string("sleep")), ("fields", .object([("notes", .string(Py.prefix(body, 200)))]))]))
        }
        if rx["gym"]!.search(low) != nil && rx["contact"]!.search(low) == nil {
            var a: [(String, JSON)] = [("kind", .string("gym"))]
            if let m = minutes(low) { a.append(("minutes", .int(m))) }
            return ("focus_guard.log_life", .object(a))
        }
        if rx["partner"]!.search(low) != nil && workWords.search(low) == nil {
            var a: [(String, JSON)] = [("kind", .string("partner_time"))]
            if let m = minutes(low) { a.append(("minutes", .int(m))) }
            return ("focus_guard.log_life", .object(a))
        }
        if let act = rx["move"]!.search(low) {
            var fields: [(String, JSON)] = [("activity", .string(Py.prefix(act.text, 40)))]
            if let m = minutes(low) { fields.append(("minutes", .string(String(m)))) }
            return ("vitalis.quick_log", .object([("kind", .string("activity")), ("fields", .object(fields))]))
        }
        if rx["mood"]!.search(low) != nil && rx["contact"]!.search(low) == nil {
            return ("vitalis.quick_log", .object([("kind", .string("mood")),
                                                  ("fields", .object([("mood", .string(Py.prefix(body, 40))), ("notes", .string(Py.prefix(body, 200)))]))]))
        }
        if rx["contact"]!.search(low) != nil && rx["family"]!.search(low) == nil && person.search(body) != nil {
            let kind = callWords.search(low) != nil ? "call" : "meeting"
            return ("crm_hub.log_interaction", .object([("kind", .string(kind)), ("summary", .string(Py.prefix(body, 1000)))]))
        }
        if rx["food"]!.search(low) != nil && mealWith.search(low) == nil {
            var fields: [(String, JSON)] = [("items", .string(Py.prefix(body, 200)))]
            if let mm = meal.search(low), let g = mm.group(1) { fields.append(("meal", .string(g))) }
            return ("vitalis.quick_log", .object([("kind", .string("food")), ("fields", .object(fields))]))
        }
        return ("notes.quick_note", .object([("text", .string(Py.prefix(body, 2000)))]))
    }

    static func readback(_ tool: String, _ args: JSON, _ body: String) -> String {
        let a = area[tool] ?? ""
        let q = words(body, 12)
        switch tool {
        case "focus_guard.log_life":
            let what = args["kind"]?.string == "gym" ? "gym" : "time with your partner"
            let mins = (args["minutes"]?.truthy ?? false) ? " for \(args["minutes"]!.pyStr) minutes" : ""
            return "Log \(what)\(mins) to \(a)?"
        case "crm_hub.log_interaction": return "Log to \(a): \(q)?"
        case "momentum.add_task": return "Add a task to \(a): \(words(args["title"]?.string ?? "", 12))?"
        case "vitalis.log_symptom": return "Log this symptom in \(a): \(q)?"
        case "vitalis.quick_log": return "Log \(args["kind"]?.pyStr ?? "") in \(a): \(q)?"
        default: return "Save a note: \(q)?"
        }
    }

    /// Never throws. Questions, negations, advice requests, reminders and crisis text never produce a proposal.
    public static func propose(_ text: String, today: LocalDate, history: [Turn]? = nil, routerMatched: Bool = false,
                               classifier: IntentClassifier) -> LogProposalResult {
        var raw = IntentClassifier.normalize(text)
        if Py.len(raw) <= IntentClassifier.maxInputChars { raw = IntentClassifier.repairLeadVerb(raw) }
        if raw.isEmpty { return .unsupported(reason: "I didn't catch anything to log.", code: "empty") }
        if Crisis.isCrisis(text) || Crisis.isCrisis(raw) { return .unsupported(reason: "I won't log that by voice.", code: "crisis") }
        if Py.len(raw) > IntentClassifier.maxInputChars {
            return .unsupported(reason: "That's too long to log by voice. Save it from the screen.", code: "too_long")
        }
        let verdict = classifier.decideRules(raw, history: history)
        if verdict.kind == .CLARIFY { return .clarify(question: IntentClassifier.clarifyQuestion) }
        if verdict.kind == .REMIND { return .unsupported(reason: "That sounds like a reminder, not a log.", code: "is_reminder") }
        if verdict.kind != .LOG {
            let why: String
            switch verdict.kind {
            case .NOOP: why = "Okay, I won't log it."
            case .ASK: why = "That's a question, so I won't log it."
            case .ADVISE: why = "That sounds like a request for advice, so I won't log it."
            default: why = "I'm not sure that's something to log."
            }
            return .unsupported(reason: why, code: "not_a_log:\(verdict.kind.rawValue.lowercased())")
        }
        let source = verdict.subject ?? raw
        let b = body(source)
        if b.isEmpty || ["it", "that", "this", "ye", "yeh", "isko"].contains(Py.lower(b)) {
            return .unsupported(reason: "What should I log?", code: "empty_body")
        }
        let isTask = taskCue.match(leadFill.sub(IntentClassifier.normalize(source), with: "")) != nil
        guard let (tool, args) = classifyTarget(b, taskCue: isTask, today: today) else {
            return .unsupported(reason: "I didn't catch what to log.", code: "empty_body")
        }
        return .proposal(LogProposal(tool: tool, args: args, readback: readback(tool, args, b), approvalClass: approvalClass(for: tool),
                                     classifierChosen: !routerMatched, idempotencySeed: seed(tool, args, today)))
    }
}
