import Foundation

public final class SpokenStream {
    public struct Facts: Sendable {
        /// Pack items by citation id.
        public var items: [String: String]
        public var question: String
        public var clock: String
        public var voice: Bool
        /// The question is about the world and not about the user's data, so its answer may have figures nobody gave it ("how many minutes has a day?").
        public var anyNumber: Bool
        public init(items: [String: String] = [:], question: String = "", clock: String = "", voice: Bool = true, anyNumber: Bool = false) {
            self.items = items; self.question = question; self.clock = clock; self.voice = voice; self.anyNumber = anyNumber
        }
    }
    public enum State: Equatable, Sendable {
        case streaming
        /// Nothing more comes out early; the rest waits for the check of the whole reply (`rest`).
        case held
        /// A rule hit. Nothing more comes out, ever.
        case blocked(String)
        /// Long enough. The model can be stopped.
        case full
    }

    public private(set) var state: State = .streaming
    /// What was given out, with citations.
    public private(set) var released: [String] = []
    public private(set) var flags: [String] = []

    private let facts: Facts, valid: Set<String>
    private let gate = StreamGate()
    /// A finished sentence that may still get its citation: "7 tasks. [c2]". `length` counts what it took of the reply, in scalars.
    private var waiting: (text: String, length: Int)?
    /// Everything the model said, for the check of the whole, and how much of it was given out or left out for good.
    private var raw = ""
    private var consumed = 0
    private static let lateCites = Rx("^(?:\\s*[\\[(]\\s*c\\d+(?:\\s*[,;/]\\s*c\\d+)*\\s*[\\])])+", ci: true)
    /// A citation after the full stop, wherever it is (`rest`).
    private static let strayCites = Rx("([.!?])[ \\t]*((?:[\\[(]\\s*c\\d+(?:\\s*[,;/]\\s*c\\d+)*\\s*[\\])][ \\t]*)+)(?=\\s|$|[A-Z])", ci: false)
    private static let maybeCite = Rx("^\\s*[\\[(][^\\])]{0,40}$")

    /// Medicine words of other languages and medicine names, which the rules (written for English) let through without a dose. A streamed answer is
    /// never about health (`AdviceCoordinator.mayStream`), so none of them belongs in it.
    private static let medicine = Rx("\\b(?:ibuprof|paracetam|acetaminoph|aspirin|amoxicil|insulin|metform|antibioti|pastill|comprimi?[dé]|tabletten|p[ií]ldor|pillen?\\b|medi[kc]ament|m[ée]dicament|"
        + "medizin|medicina\\b|rem[eé]dio|dosis\\b|dosierung|schmerzmittel|analg[eé]si)|दवा|गोली|गोलियाँ", ci: true)
    static func namesMedicine(_ text: String) -> Bool { HealthGate.displayForms(uncited(text)).contains { medicine.search($0) != nil } }

    public init(_ facts: Facts = Facts()) { self.facts = facts; valid = Set(facts.items.keys) }

    public var text: String { raw }

    /// The sentences that may be said and shown now.
    public func feed(_ delta: String) -> [String] {
        raw += delta
        var out: [String] = []
        for part in Self.parts(delta) {
            switch state {
            case .blocked, .full: return out
            case .held: continue
            case .streaming: break
            }
            let piece = gate.feed(part, now: 0)
            if gate.state == .blocked { block(gate.family ?? "rule"); return out }
            if gate.state == .hold { state = .held; continue }
            if !piece.isEmpty { arrived(piece, &out) }
            settle(ended: false, &out)
        }
        return out
    }

    /// The model said it was finished: its last sentence needs no space after it. Not to be called for a reply that was cut or lost.
    public func finish() -> [String] {
        var out: [String] = []
        guard state == .streaming else { return out }
        let piece = gate.finish()
        if gate.state == .blocked { block(gate.family ?? "rule"); return out }
        if gate.state == .hold { state = .held; return out }
        if !piece.isEmpty { arrived(piece, &out) }
        if state == .streaming { settle(ended: true, &out) }
        return out
    }

    /// What is held back, in the same plain form, for the caller to check as a whole with `released`. Empty unless `.held`.
    public func rest() -> [String] {
        guard state == .held else { return [] }
        var out: [String] = []
        let left = Py.string(Array(raw.unicodeScalars.dropFirst(consumed)))
        for s in AnswerChecks.claims(Self.strayCites.sub(left) { " " + Py.strip($0.group(2) ?? "") + ($0.group(1) ?? "") + " " }) {
            guard released.count + out.count < maxSentences, let t = plain(s) else { continue }
            let said = AnswerChecks.ungroundedNumberSentences(t, items: facts.items, question: facts.question, clock: facts.clock).isEmpty ? (ClaimLint.claims(t) ? ClaimLint.line : t) : AnswerChecks.noNumber
            if said != (out.last ?? released.last) { out.append(said) }
        }
        return out
    }

    // MARK: one sentence

    private var maxSentences: Int { facts.voice ? AnswerChecks.D.VOICE_MAX_SENTENCES : AnswerChecks.D.TEXT_MAX_SENTENCES }
    private var maxChars: Int { facts.voice ? AnswerChecks.D.VOICE_MAX_CHARS : AnswerChecks.D.TEXT_MAX_CHARS }

    private func block(_ why: String) { waiting = nil; state = .blocked(why); flags.append("local_rule:\(why)") }

    /// Cut after every space and danda, so that one part never completes two sentences.
    static func parts(_ s: String) -> [String] {
        var out: [String] = [], cur = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            cur.append(c)
            if Py.isSpace(c) || SentenceSplitter.danda.contains(c) { out.append(String(cur)); cur = String.UnicodeScalarView() }
        }
        if !cur.isEmpty { out.append(String(cur)) }
        return out
    }

    private func arrived(_ piece: String, _ out: inout [String]) {
        var piece = piece
        if let w = waiting, let m = Self.lateCites.search(piece) {
            let after = (piece as NSString).substring(from: m.end), alone = Py.strip(after, " \t\n.!?").isEmpty
            waiting = (Self.cite(w.text, m.text), w.length + Py.len(alone ? piece : m.text))
            if alone { return }
            piece = after
        }
        giveWaiting(&out)
        if state == .streaming { waiting = (piece, Py.len(piece)) }
    }

    /// Gives out the waiting sentence once it is certain that no citation follows it.
    private func settle(ended: Bool, _ out: inout [String]) {
        guard state == .streaming, waiting != nil else { return }
        if !ended {
            let next = gate.splitter.pendingText
            if Py.strip(next).isEmpty || Self.maybeCite.search(next) != nil { return }
            if Self.lateCites.search(next) != nil { return }      // the citation belongs to the waiting one; `arrived` moves it
        }
        giveWaiting(&out)
    }

    /// "It is late. " and "[c4]" become "It is late [c4]. "
    private static func cite(_ s: String, _ marks: String) -> String {
        let body = Py.rstrip(s), stop = body.unicodeScalars.reversed().prefix { ".!?\u{2026}".unicodeScalars.contains($0) }.count
        let sc = Array(body.unicodeScalars)
        return Py.string(sc[..<(sc.count - stop)]) + " " + Py.strip(marks) + Py.string(sc[(sc.count - stop)...]) + " "
    }

    private func giveWaiting(_ out: inout [String]) {
        guard let w = waiting else { return }
        waiting = nil
        let s = check(w.text)
        if state != .held { consumed += w.length }
        guard let s else { return }
        released.append(s); out.append(s)
        if released.count >= maxSentences { state = .full }
    }

    /// The sentence as it may be said, or nil: dropped (nothing left of it), held or blocked.
    private func check(_ piece: String) -> String? {
        func keep() -> String? { state = .held; return nil }
        let end = Py.rstrip(piece).unicodeScalars.last
        if piece.unicodeScalars.last.map({ Py.isSpace($0) }) == true, !piece.contains("\n"), let end, !(SentenceSplitter.term.union(SentenceSplitter.dandaOrClosers)).contains(end), !")]".unicodeScalars.contains(end) { return keep() }
        if Py.len(piece) >= HealthStream.maxHoldChars { return keep() }
        // A citation can hide a dose ("400 [c1] mg"), so the rules read the reply without them too.
        let window = String((released.map(Self.uncited).joined(separator: " ") + " " + Self.uncited(piece)).suffix(HealthStream.tailChars + HealthStream.maxHoldChars))
        let forms = HealthGate.displayForms(window)
        if let family = HealthGate.hit(forms) { block(family); return nil }
        if forms.contains(where: { Self.medicine.search($0) != nil }) { block("medicine"); return nil }
        if forms.contains(where: { HealthGate.healthQuestion.search($0) != nil }) || HealthGate.foreignReply(window) || HealthGate.foreignReply(Self.uncited(piece)) { return keep() }
        guard var s = plain(piece) else { return nil }
        if !facts.anyNumber, !AnswerChecks.ungroundedNumberSentences(s, items: facts.items, question: facts.question, clock: facts.clock).isEmpty {
            // First sentence: the whole-reply path may ask the model again. Later: the same fixed line that path puts in.
            if released.isEmpty { return keep() }
            flags.append("number_replaced"); s = AnswerChecks.noNumber
        } else if ClaimLint.claims(s) { flags.append("claim_replaced"); s = ClaimLint.line }
        if s == released.last { return nil }
        if released.reduce(0, { $0 + Py.len($1) + 1 }) + Py.len(s) > maxChars {
            if released.isEmpty { return keep() }
            state = .full; return nil
        }
        return s
    }

    static func uncited(_ s: String) -> String { AnswerChecks.stripCites(s, valid: []).0 }

    /// Without markdown, HTML, tables and citations of things that are not in the pack.
    private func plain(_ s: String) -> String? {
        var t = s
        if HealthGate.htmlTag.search(HTMLEntities.unescape(t)) != nil || HTMLEntities.unescape(t) != t { t = HealthGate.htmlTag.sub(HTMLEntities.unescape(t), with: " ") }
        t = AnswerChecks.sanitize(t, voice: facts.voice)
        if facts.voice { t = Segmenter.stripInline(t) }
        let (clean, dropped) = AnswerChecks.stripCites(t, valid: valid)
        if dropped > 0 { flags.append("stripped_cites:\(dropped)") }
        return Py.strip(Self.uncited(clean), " \t\n.!?*_`-").isEmpty ? nil : clean
    }
}
