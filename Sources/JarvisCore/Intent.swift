import Foundation

public enum IntentOp: String, Codable, CaseIterable, Sendable {
    case add, complete, snooze, reschedule, delete, query, setPref = "set_pref", undo, chat, confirm, deny
    case remember, recall, forgetFact = "forget_fact"
}

public struct WhenSpec: Codable, Equatable, Sendable {
    public var text: String?
    public var isoLocal: String?
    public var kind: DeadlineKind?
    public init(text: String?, isoLocal: String? = nil, kind: DeadlineKind? = nil) {
        self.text = text; self.isoLocal = isoLocal; self.kind = kind
    }
    enum CodingKeys: String, CodingKey { case text, isoLocal = "iso_local", kind }
}

public struct PrefSpec: Codable, Equatable, Sendable {
    public var key: String
    public var value: String
    public init(key: String, value: String) { self.key = key; self.value = value }
}

public struct Intent: Codable, Equatable, Sendable {
    public var op: IntentOp
    public var title: String?
    public var target: String?          // short ref such as "t1"
    public var targetQuote: String?
    public var when: WhenSpec?
    public var durationMin: Int?
    public var recurrence: String?
    public var priority: Int?
    public var pref: PrefSpec?
    public var confidence: Double?
    public var fact: String?            // remember / forget_fact: the fact in the user's words

    public init(op: IntentOp, title: String? = nil, target: String? = nil, targetQuote: String? = nil,
                when: WhenSpec? = nil, durationMin: Int? = nil, recurrence: String? = nil,
                priority: Int? = nil, pref: PrefSpec? = nil, confidence: Double? = nil, fact: String? = nil) {
        self.op = op; self.title = title; self.target = target; self.targetQuote = targetQuote
        self.when = when; self.durationMin = durationMin; self.recurrence = recurrence
        self.priority = priority; self.pref = pref; self.confidence = confidence; self.fact = fact
    }

    enum CodingKeys: String, CodingKey {
        case op, title, target, targetQuote = "target_quote", when, durationMin = "duration_min"
        case recurrence, priority, pref, confidence, fact
    }
}

public struct IntentBatch: Equatable, Sendable {
    public var intents: [Intent]
    public var replyHint: String?
    public var source: Source
    public enum Source: String, Sendable { case model, fallback }
    public init(intents: [Intent], replyHint: String? = nil, source: Source) {
        self.intents = intents; self.replyHint = replyHint; self.source = source
    }
}

/// What the extractor is told about the world. Short refs, never database ids.
public struct ExtractionContext: Sendable {
    public var now: Date
    public var timeZone: TimeZone
    public var openTasks: [(ref: String, title: String, due: Date?)]
    /// Refs of the tasks talked about just before, so that "it" and "that one" mean something to the model.
    public var recent: [String]
    public init(now: Date, timeZone: TimeZone, openTasks: [(ref: String, title: String, due: Date?)], recent: [String] = []) {
        self.now = now; self.timeZone = timeZone; self.openTasks = openTasks; self.recent = recent
    }
}

public enum IntentValidationError: Error, Equatable, CustomStringConvertible {
    case notJSON, wrongVersion, unknownKey(String), badOp(String), badField(String), tooMany
    public var description: String {
        switch self {
        case .notJSON: return "response is not a JSON object"
        case .wrongVersion: return "v must be 1"
        case .unknownKey(let k): return "unknown key \(k)"
        case .badOp(let o): return "unknown op \(o)"
        case .badField(let f): return "bad field \(f)"
        case .tooMany: return "too many intents"
        }
    }
}

/// Validation of the model's JSON. Unknown ops are rejected, not guessed; extra keys are ignored, never acted on.
public enum IntentValidator {
    static let topKeys: Set<String> = ["v", "intents", "reply_hint"]
    static let intentKeys: Set<String> = ["op", "title", "target", "target_quote", "when", "duration_min",
                                          "recurrence", "priority", "pref", "confidence", "fact"]
    static let whenKeys: Set<String> = ["text", "iso_local", "kind"]

    /// An answer in words, at most 400 characters, and never cut in the middle of a sentence when there is a whole one.
    static func whole(_ s: String) -> String {
        guard s.count > 400 else { return s }
        let t = s.prefix(400)
        return t.lastIndex { ".!?".contains($0) }.map { String(t[...$0]) } ?? String(t)
    }

    public static func parse(_ json: String, knownRefs: Set<String>) throws -> IntentBatch {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw IntentValidationError.notJSON }
        // Extra keys are ignored, never acted on. Safety comes from the op allow-list, the guards and the confirmation step.
        guard (obj["v"] as? Int) == 1 else { throw IntentValidationError.wrongVersion }
        guard let raw = obj["intents"] as? [[String: Any]] else { throw IntentValidationError.badField("intents") }
        guard raw.count <= 8 else { throw IntentValidationError.tooMany }
        var out: [Intent] = []
        var hintFromIntent: String?
        for item in raw {
            if hintFromIntent == nil, let h = item["reply_hint"] as? String { hintFromIntent = whole(h) }
            guard let opS = item["op"] as? String else { throw IntentValidationError.badField("op") }
            guard IntentOp(rawValue: opS) != nil else { throw IntentValidationError.badOp(opS) }
            let d = try JSONSerialization.data(withJSONObject: item)
            var intent: Intent
            do { intent = try JSONDecoder().decode(Intent.self, from: d) } catch { throw IntentValidationError.badField("intent shape") }
            // The model fills unused fields with "" or 0; treat those as absent.
            if intent.title?.trimmed.isEmpty == true { intent.title = nil }
            if intent.target?.trimmed.isEmpty == true { intent.target = nil }
            if intent.targetQuote?.trimmed.isEmpty == true { intent.targetQuote = nil }
            if intent.durationMin == 0 { intent.durationMin = nil }
            if let r = intent.recurrence, ["", "none", "null", "never"].contains(r.lowercased().trimmed) { intent.recurrence = nil }
            if var w = intent.when {
                if let t = w.text?.trimmed.lowercased(), t.isEmpty || ["now", "none", "null", "n/a", "na", "unspecified", "no time", "no deadline", "unknown", "any time", "anytime", "whenever", "asap"].contains(t) { w.text = nil }
                if w.isoLocal?.trimmed.isEmpty == true { w.isoLocal = nil }
                intent.when = (w.text == nil && w.isoLocal == nil) ? nil : w
            }
            if intent.pref?.key.isEmpty == true { intent.pref = nil }
            if intent.fact?.trimmed.isEmpty == true { intent.fact = nil }
            if let f = intent.fact { intent.fact = String(f.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200)) }
            if intent.priority == 0 { intent.priority = nil }   // the model emits 0 for "unspecified"
            if let t = intent.title { intent.title = String(t.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
            if let q = intent.targetQuote { intent.targetQuote = String(q.prefix(160)) }
            if let tgt = intent.target, !tgt.isEmpty, !knownRefs.contains(tgt) { intent.target = nil }   // unknown ref: ignore, the matcher decides
            if let p = intent.priority, !(0...3).contains(p) { intent.priority = min(3, max(0, p)) }
            if let m = intent.durationMin, !(1...(60 * 24 * 14)).contains(m) { intent.durationMin = nil }
            if let c = intent.confidence { intent.confidence = min(1, max(0, c)) }
            if let r = intent.recurrence, Recurrence(spec: r) == nil { intent.recurrence = nil }
            out.append(intent)
        }
        let hint = (obj["reply_hint"] as? String).map(whole) ?? hintFromIntent
        return IntentBatch(intents: out, replyHint: hint, source: .model)
    }
}

/// A destructive intent must be backed by words the user actually said. This stops injected text (or a confused
/// model) from deleting tasks the user never mentioned deleting.
public enum IntentGuard {
    static let deleteCue = try! NSRegularExpression(pattern: #"\b(delete|remove|cancel|drop|forget|scrap|discard|get rid|clear|wipe|trash|erase|bin (?:the|that|this|it|them|those|my)|take .{1,60} off|(?:don'?t|do not|no longer|longer) need|never ?mind)\b"#, options: [.caseInsensitive])

    static let rememberCue = try! NSRegularExpression(pattern: #"\b(remember(?!\s+to\b)|note that|make a note|keep in mind|bear in mind|fyi|for the record|don'?t forget that|take note)\b"#, options: [.caseInsensitive])
    static let recallCue = try! NSRegularExpression(pattern: #"\b(remember|know|recall|told you|noted|memor(?:y|ies)|facts?)\b"#, options: [.caseInsensitive])

    static let prefCue = try! NSRegularExpression(pattern: #"\b(mercy|nice|gentle|easy|ease|swamped|rough|quiet|disturb|silence|nag|nagging|pester|remind me (?:less|more)|less often|more often|less|more|call me|address me|refer to me|night|sleep|bedtime|morning|hours|stop|calm|back off)\b"#, options: [.caseInsensitive])

    static let snoozeCue = try! NSRegularExpression(pattern: #"\b(snooze|later|postpone|delay|push|put (?:it |that )?off|bump|again|ping|remind|minutes?|mins?|hours?|wait|not now|give me|defer|hold off|in a (?:bit|while)|few|moment)\b"#, options: [.caseInsensitive])
    static let rescheduleCue = try! NSRegularExpression(pattern: #"\b(move|moved|push|postpone|delay|reschedule|change|shift|bump|make it|instead|put|back|defer|until|later|tomorrow|today|tonight|monday|tuesday|wednesday|thursday|friday|saturday|sunday|next|weekend|morning|evening|noon|at \d|by|to)\b"#, options: [.caseInsensitive])

    static let completeCue = try! NSRegularExpression(pattern: #"\b(did|done|finish\w*|complet\w*|sent|paid|took|taken|ate|drank|wrote|bought|made|got|gave|found|met|had|\w+ed|off|just|already|tick|cross|mark|check|wrapped|nailed)\b"#, options: [.caseInsensitive])

    public static func filter(_ intents: [Intent], utterance: String) -> [Intent] {
        let r = NSRange(utterance.startIndex..., in: utterance)
        let hasDelete = deleteCue.firstMatch(in: utterance, range: r) != nil
        let hasRemember = rememberCue.firstMatch(in: utterance, range: r) != nil
        let hasRecall = recallCue.firstMatch(in: utterance, range: r) != nil
        return intents.filter { i in
            switch i.op {
            case .delete, .forgetFact: return hasDelete
            case .complete:
                // A statement of having done it. A question ("did I send it?") or a mere mention never completes anything.
                return !utterance.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") && completeCue.firstMatch(in: utterance, range: r) != nil
            case .setPref: return prefCue.firstMatch(in: utterance, range: r) != nil
            case .snooze: return snoozeCue.firstMatch(in: utterance, range: r) != nil
            case .reschedule: return rescheduleCue.firstMatch(in: utterance, range: r) != nil
            case .remember: return hasRemember
            case .recall: return hasRecall
            default: return true
            }
        }
    }
}
