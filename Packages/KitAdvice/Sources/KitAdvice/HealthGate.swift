import Foundation

public struct HealthCopy: Sendable {
    public let copy: [String: String]
    public let unavailableLine: String
    public let unknownKeyLine: String

    public enum LoadError: Error, Equatable {
        case missing
        case hashMismatch(got: String, want: String)
        case malformed
    }

    public static let expectedSHA256 = RuleData.HealthGate.HEALTH_COPY_SHA256

    /// Parse and verify bytes of health_copy.json. `expectedSHA256` nil skips the hash check (tests only).
    public static func load(_ data: Data, expectedSHA256: String? = HealthCopy.expectedSHA256) throws -> HealthCopy {
        if let want = expectedSHA256 {
            let got = SHA256.hex([UInt8](data))
            guard got == want else { throw LoadError.hashMismatch(got: got, want: want) }
        }
        guard let j = try? JSON.parse(data), let table = j["copy"]?.object, let un = j["unavailable_line"]?.string,
              let uk = j["unknown_key_line"]?.string else { throw LoadError.malformed }
        var c: [String: String] = [:]
        for (k, v) in table { guard let s = v.string else { throw LoadError.malformed }; c[k] = s }
        return HealthCopy(copy: c, unavailableLine: un, unknownKeyLine: uk)
    }

    /// The copy bundled with this package (Resources/health_copy.json), hash-checked.
    public static func bundled() throws -> HealthCopy {
        guard let data = bundledData() else { throw LoadError.missing }
        return try load(data)
    }

    static func bundledData() -> Data? {
        guard let url = Bundle.module.url(forResource: "health_copy", withExtension: "json") else { return nil }
        return try? Data(contentsOf: url)
    }

    /// The fixed text for a Vitalis copy_key. An unknown key still gets a safe fixed line.
    public func fixedText(_ key: String?) -> String {
        if let k = key, let t = copy[k] { return t }
        return unknownKeyLine
    }
}

public enum SafetyPhase: String, Sendable { case input, output }

public struct SafetyResult: Equatable, Sendable {
    public let verdict: String       // pass | no_llm | hold_capture | refuse_output
    public let category: String?
    public let copyKey: String?
    public init(verdict: String, category: String?, copyKey: String?) { self.verdict = verdict; self.category = category; self.copyKey = copyKey }
    public var blocked: Bool { verdict != "pass" }
}

/// The check could not be completed. `reason` is a fixed code, never text from the request or the response.
public struct SafetyUnavailable: Error, Equatable, Sendable {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
}

public protocol VitalisSafetyChecking: Sendable {
    func check(_ text: String, phase: SafetyPhase) async throws -> SafetyResult
}

public enum GateDecision: Equatable, Sendable {
    /// Go ahead. `notice` is fixed caution text to show with the answer, if any.
    case allowed(category: String?, notice: String?)
    /// Do not call the model (input) or do not show the answer (output). Say `text` instead.
    case blocked(verdict: String, category: String?, copyKey: String?, text: String, source: String)
    /// The check could not run. Withhold health context for this turn and say `text`.
    case unavailable(reason: String, text: String)
}

public struct HealthGate: Sendable {
    typealias D = RuleData.HealthGate
    public let copy: HealthCopy
    public let client: VitalisSafetyChecking?

    public init(copy: HealthCopy, client: VitalisSafetyChecking?) { self.copy = copy; self.client = client }

    public var unavailableLine: String { copy.unavailableLine }
    public func fixedText(_ key: String?) -> String { copy.fixedText(key) }

    static let rules: [(String, Rx)] = (D.LOCAL_RULES + D.LANG_RULES).map { ($0.0, Rx($0.1)) }
    static let compactRules: [(String, Rx)] = D.COMPACT_RULES.map { ($0.0, Rx($0.1)) }
    static let healthQuestion = Rx(D._HEALTH_QUESTION)
    static let spacedRun = Rx(D._SPACED_RUN)
    static let notAlnum = Rx(D._NOT_ALNUM)
    static let invisible = Rx(D._INVISIBLE)
    static let htmlTag = Rx(D._HTML_TAG)
    static let spaces = Rx(D._SPACES)
    static let confusables: [Unicode.Scalar: String] = {
        var d: [Unicode.Scalar: String] = [:]
        for (k, v) in D._CONFUSABLES { if let s = k.unicodeScalars.first { d[s] = v } }
        return d
    }()
    static let foreignStopwords: Set<String> = D._FOREIGN_STOPWORDS
    public static let minForeignChars = D.MIN_FOREIGN_CHARS

    /// NFKC, invisible characters and stray combining marks removed, lookalike letters folded, whitespace collapsed.
    static func clean(_ text: String) -> String {
        let t = invisible.sub(Py.nfkc(text), with: "")
        var out = String.UnicodeScalarView()
        for c in t.unicodeScalars { if let r = confusables[c] { out.append(contentsOf: r.unicodeScalars) } else { out.append(c) } }
        return spaces.sub(String(out), with: " ")
    }

    /// The forms the lint checks: the raw text and the text as the console shows it and the voice says it (markdown, HTML tags
    /// and entities stripped), each normalised by `clean`; plus, when the text has spaced-out letters ("s t o p"), the same
    /// with those runs joined.
    static func displayForms(_ text: String) -> [String] {
        let raw = clean(text)
        let shown = clean(Segmenter.stripInline(htmlTag.sub(HTMLEntities.unescape(Py.nfkc(text)), with: "")))
        var forms = shown == raw ? [raw] : [raw, shown]
        for f in forms where spacedRun.search(f) != nil {
            let joined = spacedRun.sub(f) { " " + notAlnum.sub($0.text, with: "") + " " }
            if !forms.contains(joined) { forms.append(joined) }
        }
        return forms
    }

    static func hit(_ forms: [String]) -> String? {
        for (family, rx) in rules { for f in forms where rx.search(f) != nil { return family } }
        let runs = forms.flatMap { f in spacedRun.finditer(f).map { notAlnum.sub($0.text, with: "") } }
        for (family, rx) in compactRules { for r in runs where rx.search(r) != nil { return family } }
        return nil
    }

    /// The first local rule family that matches the text in any of its display forms, or nil. Works with Vitalis down.
    public static func localOutputHit(_ text: String) -> String? { hit(displayForms(text)) }

    /// True when a question or an answer could touch health: a health word, a medicine or dose, or any local rule.
    /// Used to fail closed when Vitalis cannot be asked.
    public static func healthFlavoured(_ text: String) -> Bool {
        let forms = displayForms(text)
        return forms.contains { healthQuestion.search($0) != nil } || hit(forms) != nil
    }

    /// A letter as Python's `[^\W\d_]` sees it: a word character that is not a decimal digit or an underscore.
    static func isLetter(_ c: Unicode.Scalar) -> Bool { c != "_" && Crisis.isWordScalar(c) && c.properties.generalCategory != .decimalNumber }

    static func isLatinLetter(_ c: Unicode.Scalar) -> Bool {
        let v = c.value
        return (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || (v >= 0xC0 && v <= 0x24F) || (v >= 0x1E00 && v <= 0x1EFF)
    }

    /// True when the text is not English or Hinglish: over 30% of its letters are non-Latin, or at least 3 tokens and 25% of
    /// them are common Spanish/French/German/Portuguese/Italian stopwords. Short text (under 20 characters) is never foreign.
    public static func foreignReply(_ text: String) -> Bool {
        if Py.len(Py.strip(text)) < minForeignChars { return false }
        var letters = 0, latin = 0
        var tokens: [String] = []
        var cur = String.UnicodeScalarView()
        for c in text.unicodeScalars {
            if isLetter(c) {
                letters += 1
                if isLatinLetter(c) { latin += 1 }
                cur.append(c)
            } else if !cur.isEmpty { tokens.append(Py.lower(String(cur))); cur = String.UnicodeScalarView() }
        }
        if !cur.isEmpty { tokens.append(Py.lower(String(cur))) }
        if letters > 0 && Double(letters - latin) / Double(letters) > 0.3 { return true }
        let hits = tokens.filter { foreignStopwords.contains($0) }.count
        return hits >= 3 && Double(hits) / Double(tokens.count) >= 0.25
    }

    /// For the model's reply: `healthFlavoured`, or a language the local rules cannot read (`foreignReply`).
    public static func replyFlavoured(_ text: String) -> Bool { healthFlavoured(text) || foreignReply(text) }

    func decide(_ r: SafetyResult, _ audit: ModelVisibility?) -> GateDecision {
        if r.verdict == "pass" { return .allowed(category: r.category, notice: (r.copyKey ?? "").isEmpty ? nil : fixedText(r.copyKey)) }
        audit?.record("health", "health_gate", r.category ?? "health", included: false, reason: "gate:\(r.verdict)")
        return .blocked(verdict: r.verdict, category: r.category, copyKey: r.copyKey, text: fixedText(r.copyKey), source: "vitalis")
    }

    func ask(_ text: String, _ phase: SafetyPhase, _ audit: ModelVisibility?) async -> GateDecision {
        guard let client = client else {
            audit?.record("health", "health_gate", "health", included: false, reason: "gate_unavailable:no_client")
            return .unavailable(reason: "no_client", text: unavailableLine)
        }
        do {
            return decide(try await client.check(text, phase: phase), audit)
        } catch {
            let reason = (error as? SafetyUnavailable)?.reason ?? "error"
            audit?.record("health", "health_gate", "health", included: false, reason: "gate_unavailable:\(reason)")
            return .unavailable(reason: reason, text: unavailableLine)
        }
    }

    /// Before the pack is built. Blocked -> fixed text, zero model calls. Unavailable -> health withheld this turn.
    public func checkInput(_ text: String, audit: ModelVisibility? = nil) async -> GateDecision { await ask(text, .input, audit) }

    /// After the answer. The local regex runs first (no network); then Vitalis' gate and lint.
    public func checkOutput(_ text: String, audit: ModelVisibility? = nil) async -> GateDecision {
        if let family = HealthGate.localOutputHit(text) {
            audit?.record("health", "health_gate", family, included: false, reason: "local_output_rule")
            return .blocked(verdict: "refuse_output", category: family, copyKey: "lint_refusal", text: fixedText("lint_refusal"), source: "local")
        }
        return await ask(text, .output, audit)
    }
}

public enum VitalisSafety {
    typealias D = RuleData.VitalisSafety
    public static let verdicts = D.VERDICTS
    static let rank: [String: Int] = Dictionary(D._RANK, uniquingKeysWith: { a, _ in a })

    static func short(_ v: JSON?) throws -> String? {
        guard let v = v, !v.isNull else { return nil }
        guard let s = v.string, Py.len(s) > 0, Py.len(s) <= 64 else { throw SafetyUnavailable("bad_response") }
        let bare = Py.replace(s, "_", "")
        let alnum = !bare.isEmpty && bare.unicodeScalars.allSatisfy { c in
            switch c.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber: return true
            default: return false
            }
        }
        guard alnum else { throw SafetyUnavailable("bad_response") }
        return s
    }

    /// _parse(status, body): a SafetyResult, or SafetyUnavailable("http_4xx" / "bad_response").
    public static func parse(status: Int, body: JSON) throws -> SafetyResult {
        guard status == 200 else { throw SafetyUnavailable("http_\(status / 100)xx") }
        guard let o = body.object, Set(o.map { $0.0 }) == ["verdict", "category", "copy_key"], o.count == 3,
              let v = body["verdict"]?.string, verdicts.contains(v) else { throw SafetyUnavailable("bad_response") }
        return SafetyResult(verdict: v, category: try short(body["category"]), copyKey: try short(body["copy_key"]))
    }

    /// Texts over 8 KB are checked in overlapping 2000-character chunks (at most 24, else "too_large").
    public static func chunks(_ text: String) throws -> [String] {
        if text.utf8.count <= D.MAX_TEXT_BYTES { return [text] }
        let sc = Py.scalars(text)
        var out: [String] = []
        var start = 0
        while start < sc.count {
            out.append(Py.string(sc[start..<min(start + D.CHUNK_CHARS, sc.count)]))
            if start + D.CHUNK_CHARS >= sc.count { break }
            start += D.CHUNK_CHARS - D.CHUNK_OVERLAP
        }
        if out.count > D.MAX_CHUNKS { throw SafetyUnavailable("too_large") }
        return out
    }

    /// The strictest verdict over the chunks (a pass keeps the first category it saw, if any).
    public static func checkChunked(_ text: String, phase: SafetyPhase,
                                    one: (String, SafetyPhase) async throws -> SafetyResult) async throws -> SafetyResult {
        var worst: SafetyResult? = nil
        for c in try chunks(text) {
            let r = try await one(c, phase)
            if let w = worst {
                if (rank[r.verdict] ?? 3) > (rank[w.verdict] ?? 3) { worst = r } else if w.verdict == "pass" && r.verdict == "pass" && w.category == nil { worst = r }
            } else {
                worst = r
            }
        }
        return worst!
    }
}
