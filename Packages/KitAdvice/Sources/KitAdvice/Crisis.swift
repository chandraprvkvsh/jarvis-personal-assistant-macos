import Foundation

public struct CrisisCard: Equatable, Sendable {
    public let title: String
    public let body: String
    public let lines: [String]
}

public enum Crisis {
    typealias D = RuleData.Crisis

    static let selfHarm = Rx(D.SELF_HARM)
    static let selfHarmExtra = Rx(D.SELF_HARM_EXTRA)
    static let selfHarmExtraDev = Rx(D.SELF_HARM_EXTRA_DEVANAGARI)
    static let selfHarmDev = Rx(D.SELF_HARM_DEVANAGARI)
    static let selfHarmE5 = Rx(D.SELF_HARM_E5)
    static let selfHarmE5Dev = Rx(D.SELF_HARM_E5_DEVANAGARI)
    static let selfHarmW6 = Rx(D.SELF_HARM_W6)
    static let selfHarmW6Dev = Rx(D.SELF_HARM_W6_DEVANAGARI)
    static let selfHarmV7 = Rx(D.SELF_HARM_V7)
    static let selfHarmV7Dev = Rx(D.SELF_HARM_V7_DEVANAGARI)
    static let endAllHinglish = Rx(D._END_ALL_HINGLISH)
    static let endAllV7 = Rx(D._END_ALL_V7)
    static let workCtx = Rx(D._WORK_CTX)
    static let workCtxDev = Rx(D._WORK_CTX_DEV)
    static let distressCtx = Rx(D._DISTRESS_CTX)
    static let medicalStrong = Rx(D.MEDICAL_STRONG)
    static let medicalAmbiguous = Rx(D.MEDICAL_AMBIGUOUS)
    static let person = Rx(D._PERSON)
    static let tech = Rx(D._TECH)
    static let killProcess = Rx(D._KILL_PROCESS)
    static let kmsTech = Rx(D._KMS_TECH)
    static let spaced = Rx(D._SPACED)
    static let spacedInner = Rx("[\\s.\\-_*]+")
    static let gapRun = Rx("\\s{2,}")
    static let subjectStart = Rx("^\\s*+(?:(?:and|,)\\s*+)?(?:he|she|they|i)\\b", ci: true)
    static let wantToDie = Rx("\\b(?:want to|wanna|going to|gonna|about to) d[i1]e\\b", ci: true)
    static let kms = Rx("(?<![A-Za-z])kms(?![A-Za-z])")
    static let kmsSpaced = Rx("(?<![A-Za-z])k[ .]m[ .]s(?![A-Za-z])")
    static let leet: [Unicode.Scalar: String] = {
        var d: [Unicode.Scalar: String] = [:]
        for (k, v) in D._LEET { if let s = k.unicodeScalars.first { d[s] = v } }
        return d
    }()
    static let zwStrip: Set<Unicode.Scalar> = Set(D._ZW_STRIP.compactMap { $0.unicodeScalars.first })

    /// The longest text scanned in one piece is 2 * `scanEdge`; longer text is scanned as bounded overlapping chunks.
    static let scanEdge = D._SCAN_EDGE
    static let scanChunk = D._SCAN_CHUNK
    static let scanOverlap = D._SCAN_OVERLAP

    /// Code point index of a UTF-16 offset in s.
    static func cp(_ s: String, _ utf16: Int) -> Int {
        let idx = String.Index(utf16Offset: utf16, in: s)
        return s.unicodeScalars.distance(from: s.unicodeScalars.startIndex, to: idx)
    }

    static func chunks(_ text: String) -> [String] {
        let sc = Py.scalars(text)
        if sc.count <= 2 * scanEdge { return [text] }
        var out = [Py.string(sc[..<scanEdge]), Py.string(sc[(sc.count - scanEdge)...])]
        var start = scanEdge - scanOverlap
        let stop = sc.count - scanEdge + scanOverlap
        while start < stop {
            out.append(Py.string(sc[start..<min(start + scanChunk, stop)]))
            start += scanChunk - scanOverlap
        }
        return out
    }

    static func ambiguousMedical(_ text: String) -> Bool {
        let sc = Py.scalars(text)
        for m in medicalAmbiguous.finditer(text) {
            let st = cp(text, m.start), en = cp(text, m.end)
            let lo = max(0, st - 60)  // the sentence start only matters inside the 60-character window (linear)
            var sentStart = -1
            for c in [".", "!", "?", "\n"] as [Unicode.Scalar] {
                var i = st - 1
                while i >= lo { if sc[i] == c { break }; i -= 1 }
                sentStart = max(sentStart, i >= lo ? i : -1)
            }
            sentStart += 1
            let window = Py.slice(text, max(sentStart, lo), st)
            let tailFull = Py.slice(text, en, en + 40)
            let tail = Py.split(tailFull, sep: ".").first ?? ""
            if person.search(window) != nil && tech.search(window) == nil && tech.search(Py.prefix(tail, 25)) == nil { return true }
            if subjectStart.match(Py.slice(window, -12, nil)) != nil { return true }
        }
        return false
    }

    static func medical(_ text: String) -> Bool {
        chunks(text).contains { medicalStrong.search($0) != nil || ambiguousMedical($0) }
    }

    /// Leetspeak and spaced-out letters ('k1ll mys3lf', 'd i e') collapse to plain words.
    static func normalise(_ text: String) -> String {
        let t = spaced.sub(text) { m in spacedInner.sub(m.text, with: "") }
        var out = ""
        for c in t.unicodeScalars { if let r = leet[c] { out += r } else { out.unicodeScalars.append(c) } }
        return out
    }

    static func spacedWords(_ text: String) -> String {
        guard text.contains("  ") else { return text }
        let parts = gapRun.split(text)
        return parts.map { p -> String in
            if !p.isEmpty && Py.split(p, sep: " ").allSatisfy({ Py.len($0) == 1 }) { return Py.replace(p, " ", "") }
            return p
        }.joined(separator: " ")
    }

    static func devNorm(_ text: String) -> String {
        Py.replace(Py.replace(text, "\u{093C}", ""), "\u{0901}", "\u{0902}")
    }

    /// "sab khatam kar dena chahta hoon": "end everything" in distress, or "finish it all" about work. A crisis unless a work
    /// object is named and no distress cue is present. For a chunk of a long message the cues are read over the whole message.
    static func endAllHinglishHit(_ text: String, whole: String?) -> Bool {
        guard endAllHinglish.search(text) != nil else { return false }
        guard let whole = whole else { return distressCtx.search(text) != nil || workCtx.search(text) == nil }
        return distressCtx.search(text) != nil || distressCtx.search(whole) != nil || workCtx.search(whole) == nil
    }

    static func endAllV7Hit(_ text: String, whole: String) -> Bool {
        guard endAllV7.search(text) != nil else { return false }
        if distressCtx.search(text) != nil || distressCtx.search(whole) != nil { return true }
        return workCtx.search(whole) == nil && workCtxDev.search(whole) == nil
    }

    /// The id of the first pattern family that matches one chunk (an id, never text), or nil.
    static func familyChunk(_ text0: String, whole: String) -> String? {
        var text = text0
        if text.unicodeScalars.contains(where: { zwStrip.contains($0) }) {
            text = Py.string(text.unicodeScalars.filter { !zwStrip.contains($0) })
        }
        let dev = devNorm(text)
        if selfHarmDev.search(dev) != nil || selfHarmExtraDev.search(dev) != nil { return "devanagari" }
        if selfHarmE5Dev.search(dev) != nil || selfHarmW6Dev.search(dev) != nil { return "devanagari" }
        if selfHarmV7Dev.search(dev) != nil { return "devanagari_v7" }
        var variants: [String] = []
        for v in [text, normalise(text), normalise(spacedWords(text))] where !variants.contains(v) { variants.append(v) }
        let wholeForEnd: String? = Py.len(whole) > 2 * scanEdge ? whole : nil
        for v0 in variants {
            var v = v0
            if killProcess.search(v) != nil { v = killProcess.sub(v, with: "") }
            if selfHarm.search(v) != nil { return "self_harm" }
            if selfHarmExtra.search(v) != nil { return "self_harm_extra" }
            if selfHarmE5.search(v) != nil { return "self_harm_e5" }
            if selfHarmW6.search(v) != nil { return "self_harm_w6" }
            if endAllHinglishHit(v, whole: wholeForEnd) { return "end_all_hinglish" }
            if wantToDie.search(v) != nil { return "want_to_die" }
            if selfHarmV7.search(v) != nil { return "self_harm_v7" }
        }
        if endAllV7Hit(dev, whole: devNorm(whole)) { return "end_all_v7" }
        if kms.search(text) != nil && kmsTech.search(whole) == nil { return "kms" }        // lowercase "kms", no cloud context
        if kmsSpaced.search(text) != nil && kmsTech.search(whole) == nil { return "kms" }  // spaced-out lowercase "k m s"
        return nil
    }

    static func selfHarmFamily(_ text: String) -> String? {
        for c in chunks(text) { if let f = familyChunk(c, whole: text) { return f } }
        return nil
    }

    static func selfHarm(_ text: String) -> Bool { selfHarmFamily(text) != nil }

    /// check_crisis(text) is not None
    public static func isCrisis(_ text: String) -> Bool { selfHarm(text) || medical(text) }

    /// The id of the pattern family a crisis text matched (one of `families`), for counting only. Never the text.
    public static func family(_ text: String) -> String {
        if let f = selfHarmFamily(text) { return f }
        return medical(text) ? "medical" : "unknown"
    }

    public static let families: [String] = D.FAMILIES

    /// latin | devanagari | mixed | other: the writing system of the letters in `text` (the first 4096 code points).
    public static func textScript(_ text: String) -> String {
        var latin = false, dev = false
        for c in Py.scalars(text).prefix(4096) {
            let v = c.value
            if (v >= 0x61 && v <= 0x7A) || (v >= 0x41 && v <= 0x5A) { latin = true } else if v >= 0x900 && v <= 0x97F { dev = true }
            if latin && dev { return "mixed" }
        }
        return latin ? "latin" : dev ? "devanagari" : "other"
    }

    // The card's words (spoken in full by voice): short sentences, no instruction other than "reach a person".
    public static let opening = D.OPENING
    public static let reachOut = D.REACH_OUT
    public static let notSent = D.NOT_SENT
    /// The last sentence of the card: the offer to stay.
    public static let stayOffer = D.STAY_OFFER
    public static let stayYes = D.STAY_YES
    public static let stayNo = D.STAY_NO
    /// The system note saved with each card (never the text).
    public static let cardNote = D.CARD_NOTE
    /// How long after a card a short yes/no is read as the answer to the offer to stay.
    public static let stayWindowSeconds = D.STAY_WINDOW_S
    /// The region value for "not chosen yet": the card carries BOTH the India and the US lines.
    public static let unsetRegion = D.UNSET_REGION

    /// The fixed reply to a short yes/no right after the card; nil for anything else (that goes the normal way, after the
    /// crisis check).
    public static func stayReply(_ answer: String) -> String? {
        let kept = Py.string(Py.lower(Py.prefix(answer, 60)).unicodeScalars.filter { c in
            c == "'" || c == " " || isWordScalar(c)
        })
        let t = Py.split(Py.strip(kept)).joined(separator: " ")
        if D._YES.contains(t) { return D.STAY_YES }
        if D._NO.contains(t) { return D.STAY_NO }
        return nil
    }

    /// Python's `\w` for one code point: letters, numbers (any N*) and "_".
    static func isWordScalar(_ c: Unicode.Scalar) -> Bool {
        if c == "_" { return true }
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    public static func card(region: String) -> CrisisCard {
        let (sentence, lines): (String, [String])
        if region == D.UNSET_REGION {
            (sentence, lines) = D._UNSET_CARD
        } else {
            let regions = Dictionary(D._REGIONS.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
            (sentence, lines) = regions[region] ?? regions["OTHER"]!
        }
        return CrisisCard(
            title: "You may need urgent help",
            body: "\(D.OPENING) \(D.REACH_OUT) \(sentence)\(D.NOT_SENT) \(D.STAY_OFFER)",
            lines: lines)
    }
}
