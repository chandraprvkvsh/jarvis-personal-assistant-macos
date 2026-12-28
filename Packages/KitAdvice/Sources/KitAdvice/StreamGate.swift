import Foundation

public enum HealthStream {
    typealias D = RuleData.HealthGate
    public static let correctionLine = D.CORRECTION_LINE
    public static let truncationLine = D.TRUNCATION_LINE
    public static let maxHoldChars = D.MAX_HOLD_CHARS
    public static let maxHoldSeconds = D.MAX_HOLD_S
    public static let tailChars = D.TAIL_CHARS
    public static let streamReleaseMax = D.STREAM_RELEASE_MAX
    public static let replyHardCap = D.REPLY_HARD_CAP
}

/// Incremental splitter. `feed`/`tick` return finished pieces; joining every piece (and `flush`) gives the input back verbatim.
/// A boundary is [.!?…] (plus closing quotes/brackets) followed by whitespace, a danda, or a newline; not after an abbreviation,
/// an initial or a list number. No boundary within `maxChars`: cut at the last space. Text held `maxHoldSeconds` with no
/// boundary: `tick` releases up to the last space (whole words only).
public final class SentenceSplitter {
    typealias D = RuleData.HealthGate
    static let term: Set<Unicode.Scalar> = Set(D._TERM.unicodeScalars)
    static let danda: Set<Unicode.Scalar> = Set(D._DANDA.unicodeScalars)
    static let closers: Set<Unicode.Scalar> = Set(D._CLOSERS.unicodeScalars)
    static let dandaOrClosers: Set<Unicode.Scalar> = danda.union(closers)
    static let abbrev: Set<String> = D._ABBREV
    static let tokenLead: Set<Unicode.Scalar> = Set("\"'(*_[`\u{201C}\u{2018}".unicodeScalars)

    let maxChars: Int
    let maxHoldS: Double
    var pending: [Unicode.Scalar] = []
    var since: Double?

    public init(maxChars: Int = HealthStream.maxHoldChars, maxHoldSeconds: Double = HealthStream.maxHoldSeconds) {
        self.maxChars = maxChars; self.maxHoldS = maxHoldSeconds
    }

    public var pendingText: String { Py.string(pending) }

    static func isBlank(_ s: ArraySlice<Unicode.Scalar>) -> Bool { s.allSatisfy { Py.isSpace($0) } }

    func lastSpace(_ s: ArraySlice<Unicode.Scalar>) -> Int {
        var i = s.endIndex - 1
        while i >= s.startIndex { if s[i] == " " || s[i] == "\n" || s[i] == "\t" { return i - s.startIndex }; i -= 1 }
        return -1
    }

    public func feed(_ chunk: String, now: Double) -> [String] {
        if !chunk.isEmpty && since == nil { since = now }
        pending.append(contentsOf: chunk.unicodeScalars)
        var out = boundaries()
        while pending.count >= maxChars {
            let i = lastSpace(pending[0..<maxChars])
            let cut = i > 0 ? i + 1 : maxChars
            out.append(Py.string(pending[0..<cut]))
            pending.removeFirst(cut)
        }
        if !out.isEmpty { since = pending.isEmpty ? nil : now }
        return out
    }

    public func tick(now: Double) -> [String] {
        guard let s = since, now - s >= maxHoldS else { return [] }
        let i = lastSpace(pending[...])
        if i <= 0 || SentenceSplitter.isBlank(pending[0...i]) { return [] }
        let piece = Py.string(pending[0...i])
        pending.removeFirst(i + 1)
        since = pending.isEmpty ? nil : now
        return [piece]
    }

    public func flush() -> [String] {
        let rest = pending
        pending = []; since = nil
        return rest.isEmpty ? [] : [Py.string(rest)]
    }

    func boundaries() -> [String] {
        var out: [String] = []
        var start = 0
        while true {
            let j = SentenceSplitter.find(pending, start)
            if j < 0 { return out }
            if SentenceSplitter.isBlank(pending[0..<j]) { start = j; continue }  // only whitespace so far: it stays with the next sentence
            out.append(Py.string(pending[0..<j]))
            pending.removeFirst(j)
            start = 0
        }
    }

    /// Index just after the first sentence end at or after `start`, or -1 when none is certain yet.
    static func find(_ text: [Unicode.Scalar], _ start: Int) -> Int {
        var i = start
        let n = text.count
        while i < n {
            let c = text[i]
            if c == "\n" { return i + 1 }
            if danda.contains(c) {
                var k = i + 1
                while k < n && dandaOrClosers.contains(text[k]) { k += 1 }
                return k
            }
            if term.contains(c) {
                var k = i + 1
                while k < n && term.contains(text[k]) { k += 1 }
                while k < n && closers.contains(text[k]) { k += 1 }
                if k >= n { return -1 }  // the next character decides
                if Py.isSpace(text[k]) && !(c == "." && notAnEnd(text, i)) { return k + 1 }
                i = k
                continue
            }
            i += 1
        }
        return -1
    }

    static func notAnEnd(_ text: [Unicode.Scalar], _ dot: Int) -> Bool {
        var j = dot
        while j > 0 && !Py.isSpace(text[j - 1]) { j -= 1 }
        let tokenFull = Array(text[j..<dot])
        var lead = 0
        while lead < tokenFull.count && tokenLead.contains(tokenFull[lead]) { lead += 1 }
        let token = Array(tokenFull[lead...])
        var low = Py.string(token).lowercased()
        while low.hasSuffix(".") { low.removeLast() }
        if abbrev.contains(low) { return true }
        if token.count == 1 && isAlpha(token[0]) && token[0].properties.isUppercase { return true }  // an initial: "J. K. Rowling"
        if !token.isEmpty && token.allSatisfy({ isDigit($0) }) {  // "1." at the start of a line is a list number
            var ls = j
            while ls > 0 && text[ls - 1] != "\n" { ls -= 1 }
            return isBlank(text[ls..<j])
        }
        return false
    }

    static func isAlpha(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    static func isDigit(_ c: Unicode.Scalar) -> Bool { c.properties.numericType == .decimal || c.properties.numericType == .digit }
}

/// The release decision for one streamed reply. `feed`/`tick`/`finish` return the text cleared for release now.
///
/// state `.stream`: sentences are released while the reply so far has no local-lint hit and is not health-flavoured; `.hold`: the
/// rest is kept (`held`) for the caller's whole-reply check; `.blocked`: a lint rule hit (`family`), nothing more is released.
/// `prior` is what earlier steps of the same turn already showed (linted with this step's start).
public final class StreamGate {
    public enum State: String, Sendable { case stream, hold, blocked }

    let splitter: SentenceSplitter
    let priorTail: [Unicode.Scalar]
    public private(set) var released: [Unicode.Scalar] = []
    var heldPieces: [String] = []
    var size = 0
    public private(set) var state: State = .stream
    public private(set) var family: String?
    public private(set) var truncated = false
    var lineAdded = false

    public init(maxChars: Int = HealthStream.maxHoldChars, maxHoldSeconds: Double = HealthStream.maxHoldSeconds, prior: String = "") {
        splitter = SentenceSplitter(maxChars: maxChars, maxHoldSeconds: maxHoldSeconds)
        priorTail = Array(Py.scalars(prior).suffix(HealthStream.tailChars))
    }

    public var releasedText: String { Py.string(released) }
    public var held: String { heldPieces.joined() }

    /// Everything the model said in this reply (released + held), capped, with the truncation line when cut.
    public var text: String { Py.string(released) + held + splitter.pendingText }

    public func hold() { if state == .stream { state = .hold } }

    public func feed(_ chunk0: String, now: Double) -> String {
        let chunk = cap(chunk0)
        if state != .stream {  // nothing more is released: keep it all, in order, without splitting
            heldPieces.append(contentsOf: splitter.flush())
            if !chunk.isEmpty { heldPieces.append(chunk) }
            truncateLine()
            return ""
        }
        let out = consider(splitter.feed(chunk, now: now))
        truncateLine()
        return out
    }

    public func tick(now: Double) -> String {
        state != .stream ? "" : consider(splitter.tick(now: now))
    }

    public func finish() -> String { consider(splitter.flush()) }

    func cap(_ chunk: String) -> String {
        let room = HealthStream.replyHardCap - size
        var sc = Py.scalars(chunk)
        if sc.count > room {
            sc = Array(sc.prefix(max(room, 0)))
            truncated = true
        }
        size += sc.count
        return Py.string(sc)
    }

    func truncateLine() {
        if truncated && !lineAdded && state != .blocked {
            lineAdded = true
            hold()
            heldPieces.append(contentsOf: splitter.flush())
            heldPieces.append("\n" + HealthStream.truncationLine)
            size = HealthStream.replyHardCap + 1  // nothing more is accepted
        }
    }

    func consider(_ pieces: [String]) -> String {
        var out = ""
        for piece in pieces {
            if state != .stream { heldPieces.append(piece); continue }
            let tail = Array((priorTail + released.suffix(HealthStream.tailChars)).suffix(HealthStream.tailChars))
            let window = Py.string(tail) + piece
            let forms = HealthGate.displayForms(window)
            if let fam = HealthGate.hit(forms) {
                state = .blocked; family = fam
                heldPieces.append(piece)
                continue
            }
            if forms.contains(where: { HealthGate.healthQuestion.search($0) != nil }) || HealthGate.foreignReply(window) {
                state = .hold  // sticky: a health-flavoured reply is never released early again
                heldPieces.append(piece)
                continue
            }
            if released.count + Py.len(piece) > HealthStream.streamReleaseMax {
                state = .hold
                heldPieces.append(piece)
                continue
            }
            released.append(contentsOf: piece.unicodeScalars)
            out += piece
        }
        return out
    }
}
