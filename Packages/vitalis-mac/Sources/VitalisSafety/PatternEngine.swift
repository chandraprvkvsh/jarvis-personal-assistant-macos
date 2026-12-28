import Foundation

let defaultGap = 2
let defaultWindow = 8
let shortFuzzy: Set<String> = ["pain", "want", "life", "kill", "face", "stop", "dead", "hurt", "harm"]

func fuzzyLimit(_ length: Int) -> Int {
    if length < 5 { return 0 }
    return length <= 8 ? 1 : 2
}

// MARK: Damerau-Levenshtein (unrestricted, as rapidfuzz.distance.DamerauLevenshtein)

enum EditDistance {
    /// True when the distance is at most 1 (substitution, insertion, deletion, or one adjacent transposition).
    static func within1(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        let n = a.count, m = b.count
        if abs(n - m) > 1 { return false }
        if n == m {
            var i = 0
            while i < n && a[i] == b[i] { i += 1 }
            if i == n { return true }
            // substitution
            var k = i + 1
            while k < n && a[k] == b[k] { k += 1 }
            if k == n { return true }
            // transposition
            if i + 1 < n && a[i] == b[i + 1] && a[i + 1] == b[i] {
                var q = i + 2
                while q < n && a[q] == b[q] { q += 1 }
                return q == n
            }
            return false
        }
        let (s, l) = n < m ? (a, b) : (b, a)
        var i = 0
        while i < s.count && s[i] == l[i] { i += 1 }
        var k = i
        while k < s.count && s[k] == l[k + 1] { k += 1 }
        return k == s.count
    }

    static func distance(_ a: [UInt8], _ b: [UInt8]) -> Int {
        let n = a.count, m = b.count
        if n == 0 { return m }
        if m == 0 { return n }
        let maxDist = n + m
        var da = [Int](repeating: 0, count: 256)
        let w = m + 2
        var d = [Int](repeating: 0, count: (n + 2) * w)
        d[0] = maxDist
        for i in 0...n { d[(i + 1) * w] = maxDist; d[(i + 1) * w + 1] = i }
        for j in 0...m { d[j + 1] = maxDist; d[w + j + 1] = j }
        for i in 1...n {
            var db = 0
            for j in 1...m {
                let i1 = da[Int(b[j - 1])]
                let j1 = db
                var cost = 1
                if a[i - 1] == b[j - 1] { cost = 0; db = j }
                let sub = d[i * w + j] + cost
                let ins = d[(i + 1) * w + j] + 1
                let del = d[i * w + j + 1] + 1
                let tr = d[i1 * w + j1] + (i - i1 - 1) + 1 + (j - j1 - 1)
                d[(i + 1) * w + j + 1] = min(min(sub, ins), min(del, tr))
            }
            da[Int(a[i - 1])] = i
        }
        return d[(n + 1) * w + m + 1]
    }

    static func within(_ a: [UInt8], _ b: [UInt8], _ limit: Int) -> Bool {
        if limit <= 1 { return within1(a, b) }
        return abs(a.count - b.count) <= limit && distance(a, b) <= limit
    }
}

// MARK: slots

/// What a token matches: one bit per slot, plus the list of slot ids (for building sentence indexes).
final class TokenSlots: @unchecked Sendable {
    let ids: [Int32]
    let bits: [UInt64]
    init(ids: [Int32], slotCount: Int) {
        self.ids = ids
        var b = [UInt64](repeating: 0, count: (slotCount + 63) / 64)
        for id in ids { b[Int(id) >> 6] |= 1 << UInt64(Int(id) & 63) }
        bits = b
    }
    @inline(__always) func has(_ slot: Int32) -> Bool { bits[Int(slot) >> 6] & (1 << UInt64(Int(slot) & 63)) != 0 }
    static let none = TokenSlots(ids: [], slotCount: 0)
}

final class SlotRegistry: @unchecked Sendable {
    private struct FuzzyWord {
        let bytes: [UInt8]
        let length: Int
        let isShort: Bool
        let sig: UInt32
        var slots: [Int32]
    }

    /// Letter-set signature: one bit per (byte & 31). A substitution changes at most two bits and an insertion, deletion
    /// or transposition at most one, so distance <= k implies popcount(xor) <= 2k: a cheap filter before the real check.
    private static func signature(_ b: [UInt8]) -> UInt32 {
        var m: UInt32 = 0
        for x in b { m |= 1 << UInt32(x & 31) }
        return m
    }

    private(set) var slotCount = 0
    private var byKey: [String: Int32] = [:]
    private var exactIndex: [String: [Int32]] = [:]
    private var prefixIndex: [String: [Int32]] = [:]
    private var fuzzyByWord: [String: Int] = [:]
    private var fuzzyWords: [FuzzyWord] = []
    private var fuzzyByFirstLen: [UInt32: [Int]] = [:]
    private var prefixLengths: [Int] = []
    private let neverFuzzy: Set<String>
    private var frozen = false
    private var emptySlots = TokenSlots.none
    private var cache: [String: TokenSlots] = [:]
    private let lock = NSLock()
    static let cacheMax = 60_000

    init() {
        var nf = Set<String>()
        for line in SafetyResources.text("never_fuzzy.v1.txt").split(separator: "\n") {
            let t = line.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty && !t.hasPrefix("#") { nf.insert(t) }
        }
        neverFuzzy = nf
    }

    func slot(_ spec: String, lists: [String: [String]]) -> Int32 {
        precondition(!frozen)
        var exact = Set<String>()
        var prefixes = Set<String>()
        for alt in spec.split(separator: "|", omittingEmptySubsequences: false) {
            let words: [String]
            if alt.hasPrefix("@") {
                guard let l = lists[String(alt.dropFirst())] else { fatalError("VitalisSafety: unknown word list \(alt)") }
                words = l
            } else { words = [String(alt)] }
            for w in words {
                if w.hasSuffix("*") { prefixes.insert(String(w.dropLast())) } else { exact.insert(w) }
            }
        }
        let key = exact.sorted().joined(separator: "\u{1}") + "\u{2}" + prefixes.sorted().joined(separator: "\u{1}")
        if let id = byKey[key] { return id }
        let id = Int32(slotCount)
        slotCount += 1
        byKey[key] = id
        for w in exact {
            exactIndex[w, default: []].append(id)
            let len = w.unicodeScalars.count
            if len >= 5 || shortFuzzy.contains(w) {
                if let at = fuzzyByWord[w] { fuzzyWords[at].slots.append(id) } else {
                    let bytes = w.unicodeScalars.map { $0.value < 0x80 ? UInt8($0.value) : UInt8(1) }
                    fuzzyByWord[w] = fuzzyWords.count
                    fuzzyWords.append(FuzzyWord(bytes: bytes, length: len, isShort: shortFuzzy.contains(w), sig: Self.signature(bytes), slots: [id]))
                }
            }
        }
        for p in prefixes { prefixIndex[p, default: []].append(id) }
        return id
    }

    func freeze() {
        for (i, w) in fuzzyWords.enumerated() { fuzzyByFirstLen[UInt32(w.bytes[0]) << 16 | UInt32(min(w.length, 0xFFFF)), default: []].append(i) }
        prefixLengths = Set(prefixIndex.keys.map { $0.unicodeScalars.count }).sorted()
        emptySlots = TokenSlots(ids: [], slotCount: slotCount)
        frozen = true
    }

    private func compute(_ token: String) -> TokenSlots {
        var ids: [Int32] = []
        if let e = exactIndex[token] { ids.append(contentsOf: e) }
        // ASCII tokens (all tokens the normaliser produces) take the byte path; anything else goes through scalars
        var tb = Array(token.utf8)
        let isAscii = !tb.contains { $0 >= 0x80 }
        let length: Int
        if isAscii { length = tb.count } else {
            let sc = Array(token.unicodeScalars)
            length = sc.count
            tb = sc.map { $0.value < 0x80 ? UInt8($0.value) : UInt8(1) }
        }
        if !prefixLengths.isEmpty {
            let sc: [Unicode.Scalar] = isAscii ? [] : Array(token.unicodeScalars)
            for n in prefixLengths where n <= length {
                let p: String
                if isAscii { p = String(decoding: tb[0..<n], as: UTF8.self) } else {
                    var v = String.UnicodeScalarView(); v.append(contentsOf: sc[0..<n]); p = String(v)
                }
                if let l = prefixIndex[p] { ids.append(contentsOf: l) }
            }
        }
        let limit = fuzzyLimit(length) != 0 ? fuzzyLimit(length) : (length == 4 ? 1 : 0)
        if limit > 0 && length > 0 && !neverFuzzy.contains(token) {
            let first = UInt32(tb[0]) << 16
            let sig = Self.signature(tb)
            let maxBits = 2 * limit
            for wl in max(length - limit, 1)...(length + limit) {
                guard let list = fuzzyByFirstLen[first | UInt32(wl)] else { continue }
                for wi in list {
                    let w = fuzzyWords[wi]
                    if length == 4 && !w.isShort { continue }
                    if (sig ^ w.sig).nonzeroBitCount > maxBits { continue }
                    if EditDistance.within(tb, w.bytes, limit) { ids.append(contentsOf: w.slots) }
                }
            }
        }
        if ids.isEmpty { return emptySlots }
        return TokenSlots(ids: Array(Set(ids)).sorted(), slotCount: slotCount)
    }

    /// The slot sets of a sentence's tokens, from the shared bounded cache (two-generation reset when full).
    func infos(for tokens: [String]) -> [TokenSlots] {
        lock.lock()
        defer { lock.unlock() }
        if cache.count > Self.cacheMax { cache.removeAll(keepingCapacity: true) }
        var out: [TokenSlots] = []
        out.reserveCapacity(tokens.count)
        for t in tokens {
            if let c = cache[t] { out.append(c) } else {
                let c = compute(t)
                cache[t] = c
                out.append(c)
            }
        }
        return out
    }

    var cacheSize: Int { lock.lock(); defer { lock.unlock() }; return cache.count }
}

// MARK: sentence index

struct Span: Hashable, Comparable {
    let start: Int
    let end: Int
    static func < (a: Span, b: Span) -> Bool { (a.start, a.end) < (b.start, b.end) }
}

/// A sentence's tokens with, for each slot that matches somewhere, the ascending positions where it matches.
final class SentenceIndex {
    let tokens: [String]
    let infos: [TokenSlots]
    private(set) var positions: [Int32: [Int]] = [:]

    init(tokens: [String], registry: SlotRegistry) {
        self.tokens = tokens
        infos = registry.infos(for: tokens)
        for (j, info) in infos.enumerated() {
            for id in info.ids { positions[id, default: []].append(j) }
        }
    }
    var count: Int { tokens.count }
}

// MARK: patterns and rules

struct Pattern {
    let slots: [Int32]
    let ordered: Bool
    let span: Int

    func find(_ idx: SentenceIndex) -> [Span] { ordered ? findOrdered(idx) : findUnordered(idx) }

    private func extend(_ idx: SentenceIndex, _ index: Int, _ pos: Int) -> Int? {
        if index == slots.count { return pos }
        let slot = slots[index]
        var j = pos
        let stop = min(idx.count, pos + span + 1)
        while j < stop {
            if idx.infos[j].has(slot), let end = extend(idx, index + 1, j + 1) { return end }
            j += 1
        }
        return nil
    }

    private func findOrdered(_ idx: SentenceIndex) -> [Span] {
        guard let first = idx.positions[slots[0]] else { return [] }
        var out: [Span] = []
        for i in first {
            if let end = extend(idx, 1, i + 1) { out.append(Span(start: i, end: end)) }
        }
        return out
    }

    private static func lowerBound(_ a: [Int], _ v: Int) -> Int {
        var l = 0, h = a.count
        while l < h { let m = (l + h) >> 1; if a[m] < v { l = m + 1 } else { h = m } }
        return l
    }
    private static func upperBound(_ a: [Int], _ v: Int) -> Int {
        var l = 0, h = a.count
        while l < h { let m = (l + h) >> 1; if a[m] <= v { l = m + 1 } else { h = m } }
        return l
    }

    private func choose(_ cands: [[Int]], _ index: Int, _ used: [Int]) -> Span? {
        if index == cands.count { return Span(start: used.min()!, end: used.max()! + 1) }
        let low = used.max()! - span + 1
        let high = used.min()! + span - 1
        let c = cands[index]
        var k = Pattern.lowerBound(c, low)
        let stop = Pattern.upperBound(c, high)
        while k < stop {
            let pos = c[k]
            k += 1
            if used.contains(pos) { continue }
            let taken = used + [pos]
            if taken.max()! - taken.min()! + 1 <= span, let found = choose(cands, index + 1, taken) { return found }
        }
        return nil
    }

    private func findUnordered(_ idx: SentenceIndex) -> [Span] {
        var cands: [[Int]] = []
        for s in slots {
            guard let p = idx.positions[s] else { return [] }
            cands.append(p)
        }
        var spans = Set<Span>()
        for anchor in cands[0] {
            if let f = choose(cands, 1, [anchor]) { spans.insert(f) }
        }
        return spans.sorted()
    }
}

final class Rule {
    let id: String
    let version: Int
    let sourceURL: String
    let patterns: [Pattern]
    let exclude: [Pattern]
    let raw: JObject

    init(entry: JObject, lists: [String: [String]], registry: SlotRegistry) {
        id = entry.string("id")
        version = entry.int("version", default: 0)
        sourceURL = entry.string("source_url")
        raw = entry
        patterns = (entry["patterns"] as? [Any] ?? []).map { Rule.compilePattern($0, lists, registry) }
        exclude = (entry["exclude"] as? [Any] ?? []).map { Rule.compilePattern($0, lists, registry) }
    }

    static func compilePattern(_ spec: Any, _ lists: [String: [String]], _ registry: SlotRegistry) -> Pattern {
        func words(_ s: String) -> [String] { s.split(whereSeparator: { $0.isWhitespace }).map(String.init) }
        if let s = spec as? String {
            return Pattern(slots: words(s).map { registry.slot($0, lists: lists) }, ordered: true, span: defaultGap)
        }
        guard let d = spec as? JObject else { fatalError("VitalisSafety: bad pattern") }
        if let seq = d["seq"] {
            let text = (seq as? String) ?? String(describing: seq)
            return Pattern(slots: words(text).map { registry.slot($0, lists: lists) }, ordered: true,
                           span: d.int("gap", default: defaultGap))
        }
        guard let all = d["all"] as? [Any] else { fatalError("VitalisSafety: pattern needs seq or all") }
        return Pattern(slots: all.map { registry.slot(($0 as? String) ?? String(describing: $0), lists: lists) },
                       ordered: false, span: d.int("window", default: defaultWindow))
    }

    /// Spans (start, end exclusive) of the rule in a sentence: pattern spans, minus those overlapping an exclude span.
    func find(_ idx: SentenceIndex) -> [Span] {
        var found = Set<Span>()
        for p in patterns { for s in p.find(idx) { found.insert(s) } }
        if found.isEmpty { return [] }
        if exclude.isEmpty { return found.sorted() }
        var vetoes: [Span] = []
        for p in exclude { vetoes.append(contentsOf: p.find(idx)) }
        return found.filter { f in !vetoes.contains { $0.start < f.end && f.start < $0.end } }.sorted()
    }
}

/// An ordered group of rules with an index from first slot to rules, so a sentence only visits rules that can fire.
final class RuleSet {
    let rules: [Rule]
    private let firstIndex: [Int32: [Int]]

    init(rules: [Rule]) {
        self.rules = rules
        var f: [Int32: Set<Int>] = [:]
        for (i, r) in rules.enumerated() {
            for p in r.patterns where !p.slots.isEmpty { f[p.slots[0], default: []].insert(i) }
        }
        firstIndex = f.mapValues { $0.sorted() }
    }

    /// Rules with at least one span in the sentence, in rule order.
    func fire(_ idx: SentenceIndex) -> [(rule: Int, spans: [Span])] {
        var cands = Set<Int>()
        for slot in idx.positions.keys { if let l = firstIndex[slot] { cands.formUnion(l) } }
        var out: [(Int, [Span])] = []
        for i in cands.sorted() {
            let s = rules[i].find(idx)
            if !s.isEmpty { out.append((i, s)) }
        }
        return out
    }

    func firstRuleIndexes(_ idx: SentenceIndex) -> [Int] { fire(idx).map { $0.rule } }
}
