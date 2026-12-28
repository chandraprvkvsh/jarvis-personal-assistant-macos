import Foundation

public struct ChatMessage: Equatable, Sendable {
    public let role: String  // system | user | assistant
    public let content: String
    public init(role: String, content: String) { self.role = role; self.content = content }
}

/// One chat completion. There is deliberately no way to pass tools. Throw on any failure; an empty reply counts as down.
public protocol ChatModel: Sendable {
    func complete(_ messages: [ChatMessage]) async throws -> String
    /// The same with the advice request's output cap and sampling. Implement this one to pass them on (OpenAI-style
    /// `max_tokens`, `temperature`); the default ignores them and calls `complete(_:)`. Throw `ChatTruncated` when the model
    /// stopped at the output cap (finish_reason "length"): an incomplete answer is never shown, the data speaks instead.
    func complete(_ messages: [ChatMessage], params: ChatParams) async throws -> String
}

extension ChatModel {
    public func complete(_ messages: [ChatMessage], params: ChatParams) async throws -> String { try await complete(messages) }
}

public struct ChatParams: Equatable, Sendable {
    public let maxTokens: Int
    public let temperature: Double
    public static let advice = ChatParams(maxTokens: RuleData.Advise.ADVICE_MAX_TOKENS, temperature: RuleData.Advise.ADVICE_TEMPERATURE)
}

/// The model stopped at its output cap: the answer is incomplete and is never shown.
public struct ChatTruncated: Error, Equatable, Sendable { public init() {} }

public struct AdviceRequest: Sendable {
    public var text: String
    public var domains: [String]
    public var sensitivities: [String]
    public var voice: Bool
    public var history: [(role: String, content: String)]
    public var priorPack: Pack?
    public var turnID: String
    public var release: SentenceSink?

    public init(text: String, domains: [String] = [], sensitivities: [String] = [], voice: Bool = false,
                history: [(role: String, content: String)] = [], priorPack: Pack? = nil, turnID: String = "", release: SentenceSink? = nil) {
        self.text = text; self.domains = domains; self.sensitivities = sensitivities; self.voice = voice
        self.history = history; self.priorPack = priorPack; self.turnID = turnID; self.release = release
    }
}

public struct AdviceResult: Sendable {
    public var text = ""
    public var kind = "answer"  // answer | fixed | rules_only
    public var pack: Pack?
    public var modelCalls = 0
    public var retried = false
    public var healthWithheld = false
    public var cited: [String] = []
    public var categories: [String] = []
    public var flags: [String] = []
    public var visibility: ModelVisibility
    /// Set when sentences were handed to `AdviceRequest.release` before the answer was complete.
    public var streamed: StreamedAdvice?
}

public enum AnswerChecks {
    typealias D = RuleData.Advise
    public static let noNumber = D.NO_NUMBER
    public static let downLine: [String: String] = Dictionary(D.DOWN_LINE, uniquingKeysWith: { a, _ in a })
    static let cite = Rx(D._CITE)
    static let cid = Rx(D._CID)
    static let bareCid = Rx(D._BARE_CID)
    static let dataTag = Rx(D._DATA_TAG)
    static let sentence = Rx(D._SENTENCE)
    static let emphasis = Rx(D._EMPHASIS)
    static let listMark = Rx(D._LIST_MARK)
    static let tableSep = Rx(D._TABLE_SEP)
    static let healthWords = Rx(D._HEALTH_WORDS)
    static let spaceBeforePunct = Rx(D._SPACE_BEFORE_PUNCT)
    static let runOfBlanks = Rx("[ \\t]{2,}")
    static let oldWords = Rx("\\b(?:old|older|days)\\b", ci: true)

    /// Plain text only: no markdown, no table, no list marks, no data tags; capped in sentences and characters.
    public static func sanitize(_ text: String, voice: Bool) -> String {
        var lines: [String] = []
        for ln in Py.splitlines(dataTag.sub(text, with: " ")) {
            var s = Py.strip(ln)
            if s.isEmpty || s.contains("```") || tableSep.match(s) != nil { continue }
            if s.unicodeScalars.filter({ $0 == "|" }).count >= 2 {
                if voice { continue }
                s = Py.split(Py.strip(s, "|"), sep: "|").map { Py.strip($0) }.filter { !$0.isEmpty }.joined(separator: ", ")
            }
            lines.append(listMark.sub(s, with: "", count: 1))
        }
        var out = Py.flat(lines.joined(separator: " "))
        for _ in 0..<3 { out = emphasis.sub(out) { $0.group(2) ?? "" } }
        out = Py.replace(Py.replace(out, "`", ""), "**", "")
        let (maxS, maxC) = voice ? (D.VOICE_MAX_SENTENCES, D.VOICE_MAX_CHARS) : (D.TEXT_MAX_SENTENCES, D.TEXT_MAX_CHARS)
        out = sentence.split(out).filter { !$0.isEmpty }.prefix(maxS).joined(separator: " ")
        if Py.len(out) > maxC {
            let cut = Py.prefix(out, maxC)
            let end = max(Py.rfind(cut, ". "), Py.rfind(cut, "! "), Py.rfind(cut, "? "))
            out = end > 80 ? Py.prefix(cut, end + 1) : Py.rstrip(cut) + "\u{2026}"
        }
        return Py.strip(out)
    }

    /// Drop every citation that is not a real id of this pack (and the empty brackets it leaves). Returns (text, dropped).
    public static func stripCites(_ text: String, valid: Set<String>) -> (String, Int) {
        var dropped = 0
        var out = cite.sub(text) { m in
            let ids = cid.findall(m.text).map { "c\($0)" }
            let keep = ids.filter { valid.contains($0) }
            dropped += ids.count - keep.count
            return keep.isEmpty ? "" : "[\(keep.joined(separator: ", "))]"
        }
        out = spaceBeforePunct.sub(out) { $0.group(1) ?? "" }
        return (Py.strip(runOfBlanks.sub(out, with: " ")), dropped)
    }

    public static func cited(_ text: String) -> [String] {
        var seen: [String] = []
        for m in cite.finditer(text) { for n in cid.findall(m.text) where !seen.contains("c\(n)") { seen.append("c\(n)") } }
        return seen
    }

    static func uncited(_ s: String) -> String { bareCid.sub(cite.sub(s, with: " "), with: " ") }

    static let onlyCites = Rx(D._ONLY_CITES)
    static let imperative = Rx(D._IMPERATIVE)

    /// The answer's sentences, with a citation said after the full stop ("... 7 tasks. [c2]") kept on its sentence.
    public static func claims(_ text: String) -> [String] {
        var out: [String] = []
        for s in sentence.split(text) {
            if !out.isEmpty && onlyCites.match(s) != nil { out[out.count - 1] = out[out.count - 1] + " " + s }
            else if !s.isEmpty { out.append(s) }
        }
        return out
    }

    public static func ungroundedNumberSentences(_ text: String, items: [String: String], question: String, clock: String) -> [String] {
        let always = Grounding.groundedNumbers([question, clock])
        var bad: [String] = []
        for s in claims(text) {
            var nums = Grounding.statedNumbers(uncited(s))
            if nums.isEmpty { continue }
            let cids = cited(s)
            let texts = cids.compactMap { items[$0] }
            let allowed = texts.isEmpty ? always : always.union(Grounding.groundedNumbers(texts))
            if cids.isEmpty && imperative.match(Py.strip(s)) != nil { nums = nums.filter { $0 > D.ADVICE_COUNT_MAX } }
            if nums.contains(where: { !allowed.contains($0) }) { bad.append(s) }
        }
        return bad
    }

    /// True when replacing the `bad` sentences leaves at least one sentence of the model's own.
    static func hasKeptSentence(_ text: String, _ bad: [String]) -> Bool {
        claims(text).contains { !bad.contains($0) && !Py.strip(cite.sub($0, with: ""), " .!?").isEmpty }
    }

    public static func replaceSentences(_ text: String, bad: [String]) -> String {
        var out: [String] = []
        for s in claims(text) {
            if bad.contains(s) {
                if out.last != noNumber { out.append(noNumber) }
            } else {
                out.append(s)
            }
        }
        return out.joined(separator: " ")
    }

    /// What the data says, with no advice: used when the model cannot be reached or there is nothing to reason over.
    public static func renderRulesOnly(_ pack: Pack?) -> String {
        let items = Array((pack?.items ?? []).prefix(D.RULES_ONLY_ITEMS))
        // never claim the data is empty when sources could not be read
        if items.isEmpty { return (pack != nil && !(pack!.down.isEmpty)) ? D.SOURCES_DOWN_LINE : D.NO_ITEMS_LINE }
        let parts = items.map { it -> String in
            var t = Py.flat(it.text)
            if Py.len(t) > D.RULES_ITEM_CHARS { t = Py.rstrip(Py.prefix(t, D.RULES_ITEM_CHARS - 1)) + "\u{2026}" }
            return Py.endsWith(t, [".", "!", "?", "\u{2026}", ")"]) ? t : t + "."
        }
        return "Here's what I know: " + parts.joined(separator: " ")
    }

    static func downLines(_ pack: Pack?) -> String {
        guard let p = pack, !p.down.isEmpty else { return "" }
        return p.down.prefix(3).map { downLine[$0] ?? "\($0) unreachable." }.joined(separator: " ")
    }

    /// A follow-up turn keeps the citation ids the user already heard (same source and ref); new items get the next ids.
    public static func keepCids(_ prev: Pack?, _ new: Pack) -> Pack {
        guard let prev = prev, !prev.items.isEmpty else { return new }
        var old: [String: String] = [:]
        for i in prev.items { old[i.source + "\u{0}" + i.ref] = i.cid }
        var top = old.values.compactMap { c -> Int? in let d = String(c.dropFirst()); return Py.isASCIIDigits(d) ? Int(d) : nil }.max() ?? 0
        var mapping: [String: String] = [:]
        var used: Set<String> = []
        for it in new.items {
            if let c = old[it.source + "\u{0}" + it.ref], !used.contains(c) { mapping[it.cid] = c; used.insert(c) }
        }
        var items: [PackItem] = []
        for it in new.items {
            let cid: String
            if let c = mapping[it.cid] { cid = c } else { top += 1; cid = "c\(top)"; mapping[it.cid] = cid }
            items.append(PackItem(cid: cid, source: it.source, ref: it.ref, category: it.category, form: it.form, text: it.text, ts: it.ts, score: it.score))
        }
        items = Py.stableSorted(items) { Int($0.cid.dropFirst()) ?? 0 < Int($1.cid.dropFirst()) ?? 0 }
        var out = new
        out.items = items
        out.stale = new.stale.map { mapping[$0] ?? $0 }
        return out
    }

    static func join(_ parts: [String]) -> String { parts.map { Py.strip($0) }.filter { !$0.isEmpty }.joined(separator: " ") }
}

public struct AdviceCoordinator: Sendable {
    public let model: ChatModel?
    public let consent: ConsentReader
    public let gate: HealthGate
    public let sources: [String: PackSource]
    public let clock: @Sendable () -> Date
    public let timeZone: TimeZone
    public let zoneName: String
    public let region: String
    public let name: String
    public let timeout: Double
    public let newNonce: @Sendable () -> String

    public init(model: ChatModel?, consent: ConsentReader, gate: HealthGate, sources: [String: PackSource],
                clock: @escaping @Sendable () -> Date = { Date() }, timeZone: TimeZone = .current, zoneName: String? = nil,
                region: String = "IN", name: String = "Jarvis", timeout: Double = 150.0,
                newNonce: @escaping @Sendable () -> String = { Injection.newNonce() }) {
        self.model = model; self.consent = consent; self.gate = gate; self.sources = sources; self.clock = clock
        self.timeZone = timeZone; self.zoneName = zoneName ?? timeZone.abbreviation() ?? "local time"; self.region = region
        self.name = name; self.timeout = timeout; self.newNonce = newNonce
    }

    func stamp(_ now: Date) -> String { WallClock(date: now, timeZone: timeZone).longStamp }

    public func systemPrompt(now: Date, voice: Bool) -> String {
        let length = voice ? RuleData.Prompt.LENGTH_VOICE : RuleData.Prompt.LENGTH_TEXT
        let base = Py.replace(Py.replace(RuleData.Prompt.ADVICE_PROMPT, "{name}", name), "{length}", length)
        return base + "\nCurrent date and time: \(stamp(now)) (\(zoneName)).\n"
    }

    func messages(_ req: AdviceRequest, _ pack: Pack, _ nonce: String, _ now: Date) -> [ChatMessage] {
        var msgs = [ChatMessage(role: "system", content: systemPrompt(now: now, voice: req.voice))]
        for h in req.history.suffix(RuleData.Advise.MAX_HISTORY) {
            let role = h.role == "assistant" ? "assistant" : "user"
            let content = Py.prefix(Py.flat(h.content), RuleData.Advise.HISTORY_CHARS)
            if !content.isEmpty { msgs.append(ChatMessage(role: role, content: content)) }
        }
        if let last = msgs.last, last.role == "user", last.content == Py.prefix(Py.flat(req.text), RuleData.Advise.HISTORY_CHARS) { msgs.removeLast() }
        msgs.append(ChatMessage(role: "user", content: "\(ContextPack.renderForModel(pack, nonce: nonce))\n\nThe owner says: \(req.text)"))
        return msgs
    }

    /// One model request with no tools. `truncated` is true when the model stopped at its output cap (never shown).
    func call(_ msgs: [ChatMessage], _ res: inout AdviceResult) async -> (text: String, truncated: Bool) {
        res.modelCalls += 1
        guard let model = model else { return ("", false) }
        do {
            return (try await withTimeout(timeout) { try await model.complete(msgs, params: .advice) }, false)
        } catch is ChatTruncated {
            return ("", true)
        } catch { return ("", false) }
    }

    func thinLine(_ pack: Pack) -> String {
        guard pack.thin else { return "" }
        let days = Set(pack.items.compactMap { $0.ts }.filter { $0 != 0 }.map {
            WallClock(date: Date(timeIntervalSince1970: TimeInterval($0)), timeZone: timeZone).date.iso
        })
        if !days.isEmpty { return "I only have \(days.count) day\(days.count == 1 ? "" : "s") of data." }
        return "I only have \(pack.items.count) item\(pack.items.count == 1 ? "" : "s") of data."
    }

    /// Local deterministic checks on one model answer. Sets `res` to fixed text when the answer must not be shown.
    func check(_ raw: String, _ valid: Set<String>, _ voice: Bool, _ res: inout AdviceResult) -> String {
        if let hit = HealthGate.localOutputHit(AnswerChecks.cite.sub(raw, with: "")) {
            res.text = gate.fixedText("lint_refusal"); res.kind = "fixed"
            res.flags.append("local_rule:\(hit)")
            res.visibility.record("health", "health_gate", hit, included: false, reason: "local_output_rule")
            return ""
        }
        let (text, dropped) = AnswerChecks.stripCites(AnswerChecks.sanitize(raw, voice: voice), valid: valid)
        if dropped > 0 { res.flags.append("stripped_cites:\(dropped)") }
        return text
    }

    func tailLines(_ pack: Pack, _ answer: String) -> [String] {
        var tail: [String] = []
        if !pack.stale.isEmpty && AnswerChecks.oldWords.search(answer) == nil { tail.append("Some of this is more than a week old.") }
        if !pack.withheldCounts.isEmpty {
            let n = pack.withheldCounts.reduce(0) { $0 + $1.1 }
            tail.append("I left out \(n) private item\(n == 1 ? "" : "s") because of your privacy settings.")
        }
        return tail
    }

    public func advise(_ req: AdviceRequest) async -> AdviceResult {
        var res = AdviceResult(visibility: ModelVisibility(turnID: req.turnID))
        let text = req.text

        // (a) safety before any context is gathered
        if Crisis.isCrisis(text) {
            res.text = Py.flat(gate.fixedText("crisis")); res.kind = "fixed"
            return res
        }
        // a turn over 8 KiB is refused with a fixed line and no model call (after the crisis check, never before it)
        if let refusal = TurnCap.refusal(for: text) {
            res.text = refusal; res.kind = "fixed"; res.flags.append("too_long")
            return res
        }
        let gin = await gate.checkInput(text, audit: res.visibility)
        if case let .blocked(verdict, _, _, fixed, _) = gin {
            res.text = fixed; res.kind = "fixed"; res.flags.append("gate_input:\(verdict)")
            return res
        }
        let stored = consent.effective()
        var cons = stored
        var notice: String? = nil
        let healthQ = !Set(req.sensitivities).isDisjoint(with: ["health", "mental_health"])
            || AnswerChecks.healthWords.search(text) != nil || HealthGate.healthFlavoured(text)
        switch gin {
        case .unavailable:
            res.healthWithheld = true
            cons["health"] = false
            res.flags.append("gate_unavailable")
            if healthQ { res.text = gate.unavailableLine; res.kind = "fixed"; return res }
        case let .allowed(_, n): notice = n
        case .blocked: break
        }

        // (b) the pack
        let now = clock()
        var pack = await ContextPack.buildPack(domains: req.domains, text: text, consent: cons, now: now, sources: sources, audit: res.visibility)
        pack = AnswerChecks.keepCids(req.priorPack, pack)
        res.pack = pack
        res.categories = Set(pack.items.map { $0.category }).sorted(by: Py.less)
        var prefix = [AnswerChecks.downLines(pack)]
        if res.healthWithheld && ((stored["health"] ?? false) || healthQ) { prefix.append(gate.unavailableLine) }
        let modelDown = RuleData.Advise.MODEL_DOWN_LINE
        if model == nil || (pack.items.isEmpty && !pack.down.isEmpty) {
            res.kind = "rules_only"
            res.text = AnswerChecks.join(prefix + [model != nil ? "" : modelDown, AnswerChecks.renderRulesOnly(pack)])
            return res
        }

        // (c) one model call, no tools
        let nonce = newNonce()
        let msgs = messages(req, pack, nonce, now)
        let raw: String, cut: Bool
        switch await stream(req, pack, msgs, lead: AnswerChecks.join(prefix + [thinLine(pack)]), clock: stamp(now), healthQuestion: healthQ || !(notice ?? "").isEmpty, &res) {
        case .done: return res
        case let .whole(text, truncated): raw = text; cut = truncated
        case .notStreamed: (raw, cut) = await call(msgs, &res)
        }
        if cut {  // cut off at the output cap: an incomplete answer is never shown, the data speaks instead
            res.kind = "rules_only"; res.flags.append("truncated")
            res.text = AnswerChecks.join(prefix + [RuleData.Advise.TRUNCATED_LINE, AnswerChecks.renderRulesOnly(pack)])
            return res
        }
        if Py.strip(raw).isEmpty {
            res.kind = "rules_only"; res.flags.append("model_down")
            res.text = AnswerChecks.join(prefix + [modelDown, AnswerChecks.renderRulesOnly(pack)])
            return res
        }

        // (d) checks
        let valid = Set(pack.items.map { $0.cid })
        let byCid = Dictionary(pack.items.map { ($0.cid, $0.text) }, uniquingKeysWith: { a, _ in a })
        let clockLine = stamp(now)
        var answer = check(raw, valid, req.voice, &res)
        if res.kind == "fixed" { return res }
        var bad = AnswerChecks.ungroundedNumberSentences(answer, items: byCid, question: text, clock: clockLine)
        if !bad.isEmpty && AnswerChecks.hasKeptSentence(answer, bad) {
            // replace the ungrounded sentences deterministically: a second model call would double the turn time
            res.flags.append("number_replaced")
            answer = AnswerChecks.replaceSentences(answer, bad: bad)
            bad = []
        }
        if !bad.isEmpty {  // nothing would be left: regenerate once, then replace what is still ungrounded
            res.retried = true; res.flags.append("number_retry")
            let nums = Set(bad.flatMap { Grounding.statedNumbers(AnswerChecks.uncited($0)) }).sorted()
            let shown = nums.prefix(6).map { Py.formatG($0) }.joined(separator: ", ")
            let retry = msgs + [
                ChatMessage(role: "assistant", content: Py.prefix(raw, 2000)),
                ChatMessage(role: "user", content: "Some numbers in your answer (\(shown)) are not in the item you cited next to them, or in my "
                    + "question. Answer again: put the [cN] of the item a number comes from right next to it, and use no number "
                    + "that item or my question does not give. If you need one you do not have, say you don't have a number for it."),
            ]
            let (raw2, cut2) = await call(retry, &res)
            if cut2 { res.flags.append("truncated") }
            if !Py.strip(raw2).isEmpty {
                answer = check(raw2, valid, req.voice, &res)
                if res.kind == "fixed" { return res }
            }
            bad = AnswerChecks.ungroundedNumberSentences(answer, items: byCid, question: text, clock: clockLine)
            if !bad.isEmpty { res.flags.append("number_replaced"); answer = AnswerChecks.replaceSentences(answer, bad: bad) }
        }
        if Py.strip(answer).isEmpty { answer = AnswerChecks.noNumber }

        // Vitalis' output gate (the local regex already ran in check)
        let gout = await gate.checkOutput(AnswerChecks.cite.sub(answer, with: ""), audit: res.visibility)
        switch gout {
        case let .blocked(verdict, _, _, fixed, _):
            res.text = fixed; res.kind = "fixed"; res.flags.append("gate_output:\(verdict)")
            return res
        case .unavailable:
            if res.categories.contains("health") || healthQ || HealthGate.healthFlavoured(answer) {
                res.text = gate.unavailableLine; res.kind = "fixed"; res.flags.append("gate_output_unavailable")
                return res
            }
        case let .allowed(_, n):
            if let n = n, !n.isEmpty, notice == nil || notice!.isEmpty { notice = n }
        }

        // (e) the lines the code adds around the answer
        var tail = tailLines(pack, answer)
        if let n = notice, !n.isEmpty { tail.append(n) }
        res.cited = AnswerChecks.cited(answer)
        res.text = AnswerChecks.join(prefix + [thinLine(pack), answer] + tail)
        return res
    }
}
