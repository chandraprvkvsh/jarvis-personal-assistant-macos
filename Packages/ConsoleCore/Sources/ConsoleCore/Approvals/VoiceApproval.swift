import Foundation

public enum VoiceClass: String, Codable, Equatable, Sendable { case a = "A", b = "B", physical }

public enum ActionDataClass: String, Codable, Equatable, Sendable { case general, startup, relationship, health, mentalHealth, desktop }

public enum VoiceApprovalPolicy {
    public static let table: [String: VoiceClass] = [
        "crm_hub.add_task": .a,
        "crm_hub.complete_task": .a,
        "crm_hub.log_interaction": .a,
        "focus_guard.log_distraction": .a,
        "focus_guard.log_life": .a,
        "notes.quick_note": .a,
        "momentum.add_reminder": .a,
        "rituals.evening_answer": .a,
        "momentum.mark_done": .b,
        "momentum.add_task": .b,
        "momentum.snooze_reminder": .b,
        "memory.forget": .b,
        "momentum.capture_note": .b,
    ]
    public static let ownerOnly: Set<String> = ["momentum.add_reminder", "rituals.evening_answer"]
    public static let ownerOrigins: Set<String> = ["remind", "router"]
    public static let ownerOriginsByTool: [String: Set<String>] = ["rituals.evening_answer": ["evening"]]
    public static let neverVoice: Set<String> = ["desktop.run", "wellbeing.ask", "vitalis.capture", "vitalis.quick_log"]
    /// Names that must never be voice-approvable whatever a future table edit says (console verbs, consent, kill switch).
    public static let neverVoicePrefixes = ["console.", "desk.", "advice", "consent", "killswitch", "kill_switch", "settings."]

    public static func voiceClass(tool: String, dataClass: ActionDataClass, origin: String?) -> VoiceClass {
        if neverVoice.contains(tool) || neverVoicePrefixes.contains(where: { tool.hasPrefix($0) }) { return .physical }
        switch dataClass {
        case .health, .mentalHealth, .desktop: return .physical
        default: break
        }
        if ownerOnly.contains(tool), !(origin.map((ownerOriginsByTool[tool] ?? ownerOrigins).contains) ?? false) { return .physical }
        return table[tool] ?? .physical
    }
}

/// What the AppModel proposes for spoken approval. `argsDigest` is any stable digest of the arguments (the caller computes it).
public struct ProposedAction: Equatable, Sendable {
    public var approvalID: String
    public var tool: String
    public var dataClass: ActionDataClass
    public var origin: String?
    public var preview: String        // untrusted text (a task title...): sanitised before it is read back
    public var argsDigest: String
    public var undoable: Bool
    public init(approvalID: String, tool: String, dataClass: ActionDataClass, origin: String?, preview: String, argsDigest: String, undoable: Bool = true) {
        self.approvalID = approvalID; self.tool = tool; self.dataClass = dataClass; self.origin = origin
        self.preview = preview; self.argsDigest = argsDigest; self.undoable = undoable
    }
}

/// Conditions checked at offer time and again when the answer arrives. nil = unknown = fail closed.
public struct ApprovalConditions: Equatable, Sendable {
    public var killSwitchOn: Bool
    public var screenLocked: Bool?
    public var inCall: Bool?
    public var halfDuplex: Bool            // mic closed while Jarvis speaks
    public var headphonesVerified: Bool
    public var voiceApprovalsEnabled: Bool
    /// What opened the turn being judged. A class B answer counts only with `.pushToTalk`; nil = unknown = refused.
    public var trigger: VoiceTrigger?
    public init(killSwitchOn: Bool, screenLocked: Bool?, inCall: Bool?, halfDuplex: Bool, headphonesVerified: Bool, voiceApprovalsEnabled: Bool,
                trigger: VoiceTrigger?) {
        self.killSwitchOn = killSwitchOn; self.screenLocked = screenLocked; self.inCall = inCall
        self.halfDuplex = halfDuplex; self.headphonesVerified = headphonesVerified; self.voiceApprovalsEnabled = voiceApprovalsEnabled
        self.trigger = trigger
    }
}

public enum OfferResult: Equatable, Sendable {
    case spoken(challengeID: String, readback: String, voiceClass: VoiceClass)
    case physicalOnly(reason: String)
}

public enum HeardResult: Equatable, Sendable {
    case notForUs                              // no live challenge, or unrelated words: route normally
    case swallowed(reason: String)             // looked like an answer but must not count and must not reach the model
    case say(String, reason: String)           // speak this (a miss); the challenge may still be live
    case approved(approvalID: String, argsDigest: String)
    case rejected(approvalID: String)
    case cancelled(approvalID: String)
}

public struct ApprovalTiming: Equatable, Sendable {
    public var window: TimeInterval = 20
    public var openDelay: TimeInterval = 0.4
    public var issueTimeout: TimeInterval = 60
    public var maxAttempts = 2
    public var maxPerHour = 6
    public var echoMax = 0.7
    public var echoMemory: TimeInterval = 10
    public var minConfidence: Double = 0.5
    public var recentCodes = 64
    public init() {}
}

/// One spoken-approval session. Not thread-safe by itself: owned by the @MainActor AppModel.
public struct ApprovalCode: Equatable, Sendable {
    public var a: String
    public var b: String
}

/// A RandomNumberGenerator box (avoids opening an `any RandomNumberGenerator` existential inout). Default: the OS CSPRNG.
public struct AnyRandom: RandomNumberGenerator {
    private var nextValue: () -> UInt64
    public init<G: RandomNumberGenerator>(_ g: G) {
        var g = g
        nextValue = { g.next() }
    }
    public mutating func next() -> UInt64 { nextValue() }
}

public final class VoiceApprovalManager {
    public static let leftOnScreen = "I've left it for you on screen."
    public static let noMatch = "That didn't match; say it again or say cancel."
    public static let unclear = "I didn't catch that clearly; say it again or say cancel."
    public static let needsTalkKey = "Hold the talk key and say it again, or approve it on screen."

    struct Challenge {
        var id: String
        var action: ProposedAction
        var voiceClass: VoiceClass
        var code: ApprovalCode?
        var issuedAt: TimeInterval
        var readback: String
        var windowOpen: TimeInterval?
        var expires: TimeInterval?
        var attempts = 0
        /// The read-back was stopped or never spoken: this can still be refused by voice, never approved.
        var cut = false
        var finished = false
    }

    public let timing: ApprovalTiming
    private let now: () -> TimeInterval
    private var rng: AnyRandom
    private var live: Challenge?
    private var issued: [TimeInterval] = []
    private var recentCodes: [String] = []
    private var spoken: [(at: TimeInterval, text: String)] = []
    private var counter = 0

    /// `now` must be monotonic seconds (ProcessInfo.systemUptime in the app). `rng` defaults to the OS CSPRNG.
    public init(timing: ApprovalTiming = ApprovalTiming(), now: @escaping () -> TimeInterval,
                rng: AnyRandom = AnyRandom(SystemRandomNumberGenerator())) {
        self.timing = timing; self.now = now; self.rng = rng
    }

    public var hasLiveChallenge: Bool { liveChallenge() != nil }
    public var liveApprovalID: String? { liveChallenge()?.action.approvalID }

    /// Remember what Jarvis said (for the echo check). Text only, memory only, last `echoMemory` seconds.
    public func noteSpoken(_ text: String) {
        let t = now()
        spoken.append((t, text))
        spoken.removeAll { t - $0.at > max(timing.echoMemory, timing.window + timing.issueTimeout) }
    }

    // MARK: offer

    public func offer(_ action: ProposedAction, conditions c: ApprovalConditions) -> OfferResult {
        let cls = VoiceApprovalPolicy.voiceClass(tool: action.tool, dataClass: action.dataClass, origin: action.origin)
        if cls == .physical { return .physicalOnly(reason: "This one needs a click.") }
        if !c.voiceApprovalsEnabled { return .physicalOnly(reason: "Voice approvals are off.") }
        if c.killSwitchOn { return .physicalOnly(reason: "The kill switch is on.") }
        if !(c.halfDuplex || c.headphonesVerified) { return .physicalOnly(reason: "Voice approval needs half-duplex audio or headphones.") }
        if c.screenLocked != false || c.inCall != false { return .physicalOnly(reason: "I can't tell if it's safe to approve by voice.") }
        if liveChallenge() != nil { return .physicalOnly(reason: "Another approval is waiting.") }
        let t = now()
        issued.removeAll { t - $0 > 3600 }
        if issued.count >= timing.maxPerHour { return .physicalOnly(reason: "Too many voice approvals this hour.") }

        counter += 1
        let id = "va-\(counter)-\(UInt32.random(in: 0...UInt32.max, using: &rng))"
        let code: ApprovalCode? = cls == .b ? freshCode() : nil
        let what = action.dataClass == .health ? "Log the health entry you just described?" : Self.safePreview(action.preview) + "."
        let readback: String
        if let code {
            let a = code.a, b = code.b
            let tail = action.undoable ? "" : " This cannot be undone."
            let key = c.trigger == .pushToTalk ? "" : " hold the talk key and"   // hands-free: say what will work
            readback = "\(what)\(tail) To approve,\(key) say confirm, followed by the code: \(a) \(b)."
        } else {
            // Never the word "yes": heard back late, it would approve, and "yes, delete it" could not be told from an echo.
            readback = what.hasPrefix("Shall I ") ? String(what.dropLast()) + "?" : "\(what) Shall I?"
        }
        live = Challenge(id: id, action: action, voiceClass: cls, code: code, issuedAt: t, readback: readback)
        issued.append(t)
        return .spoken(challengeID: id, readback: readback, voiceClass: cls)
    }

    /// The synthesiser finished playing the read-back for `challengeID` at monotonic time `at`. Only then does the window open.
    public func readbackFinished(challengeID: String, at: TimeInterval) {
        guard var c = live, c.id == challengeID, !c.finished, !c.cut, c.windowOpen == nil else { return }
        guard at - c.issuedAt <= timing.issueTimeout else { live?.finished = true; return }
        c.windowOpen = at + timing.openDelay
        c.expires = at + timing.openDelay + timing.window
        live = c
        noteSpoken(c.readback)
    }

    /// The read-back was stopped, or never spoken. No answer window opens; the next answer is told so instead of being swallowed in silence.
    public func readbackCancelled(challengeID: String) {
        if live?.id == challengeID, live?.windowOpen == nil { live?.cut = true }
    }

    public func decidedElsewhere(approvalID: String) {
        if live?.action.approvalID == approvalID { live?.finished = true }
    }

    // MARK: heard

    /// Judge one final transcript. `startedAt` = monotonic time the capture began; `confidence` in 0...1 (nil = unknown = fail).
    public func heard(_ text: String, startedAt: TimeInterval, confidence: Double?, conditions cond: ApprovalConditions) -> HeardResult {
        guard var c = liveChallenge() else { return .notForUs }
        let words = Self.words(text)
        guard let kind = candidate(c, words) else { return .notForUs }
        let aid = c.action.approvalID
        switch kind {
        case "cancel":
            finish(&c); return .cancelled(approvalID: aid)
        case "reject":
            finish(&c); return .rejected(approvalID: aid)
        default: break
        }
        if cond.killSwitchOn { finish(&c); return .say("I can't approve anything while the kill switch is on.", reason: "kill_switch") }
        if cond.screenLocked != false || cond.inCall != false {
            finish(&c); return .say("I can't tell if it's safe to approve by voice, so it stays on screen.", reason: "state")
        }
        if c.cut { finish(&c); return .say(Self.leftOnScreen, reason: "cut") }
        guard let open = c.windowOpen, startedAt >= open else { return .swallowed(reason: "early") }
        if let exp = c.expires, now() > exp { finish(&c); return .say(Self.leftOnScreen, reason: "expired") }
        // The name read out holds these very words ("Say yes to Raj"): nobody can tell whose they are, so a click decides.
        if c.code == nil, Set(words).isSubset(of: Self.words(c.readback)) { finish(&c); return .say(Self.leftOnScreen, reason: "own_words") }
        if isEcho(text, words: words, code: c.code) { return .swallowed(reason: "echo") }
        // Class B needs the talk key held. Checked before the code is compared, so the reply says nothing about the code, and no
        // attempt is used up.
        if c.voiceClass == .b, cond.trigger != .pushToTalk { return .say(Self.needsTalkKey, reason: "needs_hotkey") }
        c.attempts += 1
        live = c
        guard let conf = confidence, conf >= timing.minConfidence else { return miss(&c, Self.unclear, "low_conf") }
        if isOldCode(c, words) { return miss(&c, Self.noMatch, "replay") }
        guard matches(c, words) else { return miss(&c, Self.noMatch, "mismatch") }
        finish(&c)
        return .approved(approvalID: aid, argsDigest: c.action.argsDigest)
    }

    // MARK: internals

    private func liveChallenge() -> Challenge? {
        guard let c = live, !c.finished else { return nil }
        let t = now()
        if c.windowOpen == nil, t - c.issuedAt > timing.issueTimeout { live?.finished = true; return nil }
        if let exp = c.expires, t > exp + 5 { live?.finished = true; return nil }   // short grace so a late answer is still swallowed
        return c
    }

    private func finish(_ c: inout Challenge) { c.finished = true; live = c }

    private func miss(_ c: inout Challenge, _ say: String, _ reason: String) -> HeardResult {
        if c.attempts >= timing.maxAttempts { finish(&c); return .say(Self.leftOnScreen, reason: reason) }
        live = c
        return .say(say, reason: reason)
    }

    private static let filler: Set<String> = ["please", "okay", "ok", "yes", "thanks", "so"]
    private static let yes: Set<String> = ["yes", "yeah", "yep", "confirm", "yes please", "yes confirm"]
    private static let cancelSet: Set<String> = ["cancel", "stop", "never mind", "leave it", "not now", "later", "skip"]
    private static let rejectSet: Set<String> = ["no", "nope", "reject", "dont", "do not", "no thanks"]

    private func candidate(_ c: Challenge, _ words: [String]) -> String? {
        let t = words.joined(separator: " ")
        if Self.cancelSet.contains(t) { return "cancel" }
        if Self.rejectSet.contains(t) { return "reject" }
        if words.contains("confirm") || Self.yes.contains(t) { return "answer" }
        if let code = c.code, words.contains(code.a) || words.contains(code.b) { return "answer" }
        // Any approval word at all while a class B challenge is live is swallowed: a partial code must never reach the model.
        if c.code != nil, words.contains(where: { ApprovalWords.words.contains($0) }) { return "answer" }
        return nil
    }

    private func core(_ words: [String], keepSingle: Bool) -> [String] {
        var w = words
        while let f = w.first, Self.filler.contains(f), !(keepSingle && w.count == 1) { w.removeFirst() }
        while let l = w.last, Self.filler.contains(l), !(keepSingle && w.count == 1) { w.removeLast() }
        return w
    }

    private func matches(_ c: Challenge, _ words: [String]) -> Bool {
        if let code = c.code {
            return Self.constantTimeEqual(core(words, keepSingle: false).joined(separator: " "), "confirm \(code.a) \(code.b)")
        }
        return Self.yes.contains(core(words, keepSingle: true).joined(separator: " "))
    }

    private func isOldCode(_ c: Challenge, _ words: [String]) -> Bool {
        let k = words.filter { !Self.filler.contains($0) && $0 != "confirm" }
        guard k.count == 2 else { return false }
        if let code = c.code, k == [code.a, code.b] { return false }
        return recentCodes.contains("\(k[0]) \(k[1])")
    }

    private func freshCode() -> ApprovalCode {
        let list = ApprovalWords.words
        for _ in 0..<32 {
            let a = list[Int.random(in: 0..<list.count, using: &rng)]
            var b = a
            while b == a { b = list[Int.random(in: 0..<list.count, using: &rng)] }
            if !recentCodes.contains("\(a) \(b)") { remember(a, b); return ApprovalCode(a: a, b: b) }
        }
        for a in list { for b in list where a != b && !recentCodes.contains("\(a) \(b)") { remember(a, b); return ApprovalCode(a: a, b: b) } }
        return ApprovalCode(a: list[0], b: list[1])
    }

    private func remember(_ a: String, _ b: String) {
        recentCodes.append("\(a) \(b)")
        if recentCodes.count > timing.recentCodes { recentCodes.removeFirst(recentCodes.count - timing.recentCodes) }
    }

    private func isEcho(_ text: String, words: [String], code: ApprovalCode?) -> Bool {
        let t = now()
        let recent = spoken.filter { t - $0.at <= timing.echoMemory || $0.text == live?.readback }.map(\.text)
        for s in recent where Self.similarity(words, Self.words(s)) >= timing.echoMax { return true }
        return Self.repeatsRun(words, spoken: recent, code: code, minRun: code == nil ? 2 : 3)
    }

    // MARK: pure helpers (internal for tests)

    static func words(_ text: String) -> [String] {
        let lowered = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        var out = ""
        for u in lowered.unicodeScalars {
            if (u.value >= 97 && u.value <= 122) || u.value == 32 { out.unicodeScalars.append(u) }
            else if u.value == 39 { continue }   // apostrophe: "don't" -> "dont"
            else { out.append(" ") }
        }
        return out.split(separator: " ").map(String.init)
    }

    static func similarity(_ a: [String], _ b: [String]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var prev = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var cur = [Int](repeating: 0, count: b.count + 1)
            for (j, y) in b.enumerated() { cur[j + 1] = x == y ? prev[j] + 1 : max(prev[j + 1], cur[j]) }
            prev = cur
        }
        return 2.0 * Double(prev[b.count]) / Double(a.count + b.count)
    }

    /// True when `words` contains `minRun` consecutive words we said ourselves. "confirm A B" is cut out of our speech first.
    static func repeatsRun(_ words: [String], spoken: [String], code: ApprovalCode?, minRun: Int) -> Bool {
        guard words.count >= minRun else { return false }
        var pieces: [[String]] = []
        for s in spoken {
            let w = Self.words(s)
            guard let code else { pieces.append(w); continue }
            let phrase = ["confirm", code.a, code.b]
            var cur: [String] = []; var i = 0
            while i < w.count {
                if i + 3 <= w.count, Array(w[i..<i + 3]) == phrase { pieces.append(cur); cur = []; i += 3 } else { cur.append(w[i]); i += 1 }
            }
            pieces.append(cur)
        }
        for i in 0...(words.count - minRun) {
            let run = Array(words[i..<i + minRun])
            for p in pieces where p.count >= minRun {
                for j in 0...(p.count - minRun) where Array(p[j..<j + minRun]) == run { return true }
            }
        }
        return false
    }

    static func safePreview(_ preview: String) -> String {
        let banned: Set<String> = ["confirm", "approve", "approved", "yes", "code"]
        let kept = TextClean.singleLine(preview).split(separator: " ").filter { w in
            let bare = Self.words(String(w)).joined()
            return !banned.contains(bare)
        }
        var s = kept.joined(separator: " ").replacingOccurrences(of: ":", with: ",").replacingOccurrences(of: ";", with: ",")
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " .,"))
        if s.count > 90 { s = String(s.prefix(90)).trimmingCharacters(in: CharacterSet(charactersIn: " ,")) }
        return s.isEmpty ? "this action" : s
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) { diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0) }
        return diff == 0
    }
}
