import Foundation

public struct Pat: Sendable {
    public let pattern: String
    public let ci: Bool
    public init(_ pattern: String, ci: Bool = false) { self.pattern = pattern; self.ci = ci }
}

/// One regex match. Offsets are UTF-16 offsets into `source`.
public struct RxMatch {
    let result: NSTextCheckingResult
    let source: NSString
    let names: [String: Int]

    public var range: NSRange { result.range }
    public var start: Int { result.range.location }
    public var end: Int { result.range.location + result.range.length }
    public var text: String { source.substring(with: result.range) }

    public func group(_ i: Int) -> String? {
        guard i < result.numberOfRanges else { return nil }
        let r = result.range(at: i)
        return r.location == NSNotFound ? nil : source.substring(with: r)
    }

    public func group(_ name: String) -> String? {
        guard let i = names[name] else { return nil }
        return group(i)
    }
}

/// A compiled pattern with Python `re` style methods.
public final class Rx: @unchecked Sendable {
    public let regex: NSRegularExpression
    let full: NSRegularExpression
    let names: [String: Int]
    let ci: Bool

    /// Python's re.IGNORECASE also treats U+0131 (dotless i) and U+0130 (dotted I) as "i"; ICU does not. A case-insensitive
    /// pattern is matched against the subject with those two folded to "i" (same UTF-16 length, so offsets still index the
    /// original text, which is what matches and substitutions return).
    static func foldDottedI(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0.value == 0x131 || $0.value == 0x130 }) else { return s }
        return Py.string(s.unicodeScalars.map { ($0.value == 0x131 || $0.value == 0x130) ? "i" : $0 })
    }
    func subject(_ s: String) -> String { ci ? Rx.foldDottedI(s) : s }

    public init(_ pattern: String, ci: Bool = false) {
        self.ci = ci
        let p = Rx.pyCompat(Rx.sharedBoundary(pattern.replacingOccurrences(of: "(?P<", with: "(?<")))
        let opts: NSRegularExpression.Options = ci ? [.caseInsensitive] : []
        do {
            regex = try NSRegularExpression(pattern: p, options: opts)
            full = try NSRegularExpression(pattern: "(?:" + p + ")\\z", options: opts)
        } catch {
            fatalError("KitAdvice: a Linux regex does not compile with ICU: \(error) :: \(String(p.prefix(160)))")
        }
        names = Rx.groupNames(p)
    }

    public convenience init(_ p: Pat) { self.init(p.pattern, ci: p.ci) }

    static func pyCompat(_ p: String) -> String {
        guard p.contains("\\") else { return p }
        let w = "\\p{L}\\p{N}_"
        let s = Array(p.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0, inClass = false
        func add(_ t: String) { out.append(contentsOf: t.unicodeScalars) }
        while i < s.count {
            let c = s[i]
            if c == "\\", i + 1 < s.count {
                let n = s[i + 1]
                switch n {
                case "s": add(inClass ? "\\s\\x1c-\\x1f" : "[\\s\\x1c-\\x1f]"); i += 2; continue
                case "S" where !inClass: add("[^\\s\\x1c-\\x1f]"); i += 2; continue
                case "w": add(inClass ? w : "[\(w)]"); i += 2; continue
                case "W": add("[^\(w)]"); i += 2; continue
                case "b" where !inClass: add("(?:(?<=[\(w)])(?![\(w)])|(?<![\(w)])(?=[\(w)]))"); i += 2; continue
                case "B" where !inClass: add("(?:(?<=[\(w)])(?=[\(w)])|(?<![\(w)])(?![\(w)]))"); i += 2; continue
                default: out.append(c); out.append(n); i += 2; continue
                }
            }
            if inClass {
                if c == "]" { inClass = false }
                out.append(c); i += 1; continue
            }
            if c == "[" {
                inClass = true; out.append(c); i += 1
                if i < s.count, s[i] == "^" { out.append(s[i]); i += 1 }
                if i < s.count, s[i] == "]" { out.append(s[i]); i += 1 }
                continue
            }
            out.append(c); i += 1
        }
        return String(out)
    }

    /// `\ba|\bb|c` -> `\b(?:a|b)|c`: neighbouring top-level alternatives that all begin with `\b` test it once per position, not
    /// once each. Same matches, same order, same group numbers; only quicker, because most positions are inside a word.
    /// A pattern with an inline flag such as `(?i)` is left as it is: the flag's reach would change.
    static func sharedBoundary(_ p: String) -> String {
        guard p.range(of: "\\(\\?[a-zA-Z-]", options: .regularExpression) == nil else { return p }
        let s = Array(p.unicodeScalars)
        var parts: [String] = [], cur = String.UnicodeScalarView()
        var i = 0, depth = 0, inClass = false
        while i < s.count {
            let c = s[i]
            if c == "\\", i + 1 < s.count { cur.append(c); cur.append(s[i + 1]); i += 2; continue }
            if inClass {
                if c == "]" { inClass = false }
            } else if c == "[" {
                inClass = true
                cur.append(c); i += 1
                if i < s.count, s[i] == "^" { cur.append(s[i]); i += 1 }
                if i < s.count, s[i] == "]" { cur.append(s[i]); i += 1 }
                continue
            } else if c == "(" { depth += 1 } else if c == ")" { depth -= 1 } else if c == "|", depth == 0 {
                parts.append(String(cur)); cur = String.UnicodeScalarView(); i += 1; continue
            }
            cur.append(c); i += 1
        }
        parts.append(String(cur))
        func shares(_ t: String) -> Bool { t.hasPrefix("\\b") && !["?", "*", "+", "{"].contains(t.dropFirst(2).first ?? " ") }
        var out: [String] = [], run: [String] = []
        func close() {
            if run.count > 1 { out.append("\\b(?:" + run.map { String($0.dropFirst(2)) }.joined(separator: "|") + ")") } else { out += run }
            run = []
        }
        for t in parts { if shares(t) { run.append(t) } else { close(); out.append(t) } }
        close()
        return out.joined(separator: "|")
    }

    /// Named groups in order of their opening parenthesis (does not rely on NSTextCheckingResult.range(withName:)).
    static func groupNames(_ p: String) -> [String: Int] {
        var out: [String: Int] = [:]
        let s = Array(p.unicodeScalars)
        var i = 0, n = 0, inClass = false
        while i < s.count {
            let c = s[i]
            if c == "\\" { i += 2; continue }
            if inClass { if c == "]" { inClass = false }; i += 1; continue }
            if c == "[" { inClass = true; i += 1; if i < s.count, s[i] == "^" { i += 1 }; if i < s.count, s[i] == "]" { i += 1 }; continue }
            if c == "(" {
                if i + 1 < s.count, s[i + 1] == "?" {
                    if i + 2 < s.count, s[i + 2] == "<", i + 3 < s.count, s[i + 3] != "=", s[i + 3] != "!" {
                        n += 1
                        var j = i + 3, name = ""
                        while j < s.count, s[j] != ">" { name.unicodeScalars.append(s[j]); j += 1 }
                        out[name] = n
                    }
                } else {
                    n += 1
                }
            }
            i += 1
        }
        return out
    }

    private func wrap(_ r: NSTextCheckingResult?, _ ns: NSString) -> RxMatch? {
        guard let r = r, r.range.location != NSNotFound else { return nil }
        return RxMatch(result: r, source: ns, names: names)
    }

    /// re.search
    public func search(_ s: String) -> RxMatch? {
        let ns = s as NSString
        return wrap(regex.firstMatch(in: subject(s), options: [], range: NSRange(location: 0, length: ns.length)), ns)
    }

    /// re.match (anchored at the start)
    public func match(_ s: String) -> RxMatch? {
        let ns = s as NSString
        return wrap(regex.firstMatch(in: subject(s), options: [.anchored], range: NSRange(location: 0, length: ns.length)), ns)
    }

    /// re.fullmatch
    public func fullmatch(_ s: String) -> RxMatch? {
        let ns = s as NSString
        return wrap(full.firstMatch(in: subject(s), options: [.anchored], range: NSRange(location: 0, length: ns.length)), ns)
    }

    public func finditer(_ s: String) -> [RxMatch] {
        let ns = s as NSString
        return regex.matches(in: subject(s), options: [], range: NSRange(location: 0, length: ns.length)).compactMap { wrap($0, ns) }
    }

    /// re.findall for a pattern with no groups (whole matches) or one group (that group, "" when it did not take part).
    public func findall(_ s: String) -> [String] {
        finditer(s).map { m in m.result.numberOfRanges > 1 ? (m.group(1) ?? "") : m.text }
    }

    /// re.sub with a function. count 0 = all.
    public func sub(_ s: String, count: Int = 0, _ repl: (RxMatch) -> String) -> String {
        let ns = s as NSString
        var out = ""
        var last = 0
        var done = 0
        for m in finditer(s) {
            if count > 0 && done >= count { break }
            out += ns.substring(with: NSRange(location: last, length: m.start - last))
            out += repl(m)
            last = m.end
            done += 1
        }
        out += ns.substring(from: last)
        return out
    }

    /// re.sub with a fixed replacement (no backreferences).
    public func sub(_ s: String, with fixed: String, count: Int = 0) -> String { sub(s, count: count) { _ in fixed } }

    /// re.split for a pattern without groups.
    public func split(_ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = []
        var last = 0
        for m in finditer(s) {
            if m.end == m.start && m.start == last && m.start != 0 { continue }
            out.append(ns.substring(with: NSRange(location: last, length: m.start - last)))
            last = m.end
        }
        out.append(ns.substring(from: last))
        return out
    }
}

/// Python string semantics on Unicode scalars.
public enum Py {
    /// str.isspace for one code point (Python's whitespace set, which includes \x1c-\x1f).
    public static func isSpace(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x09...0x0D, 0x1C...0x1F, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }

    public static func scalars(_ s: String) -> [Unicode.Scalar] { Array(s.unicodeScalars) }

    public static func string<S: Sequence>(_ sc: S) -> String where S.Element == Unicode.Scalar {
        var v = String.UnicodeScalarView()
        v.append(contentsOf: sc)
        return String(v)
    }

    /// len(s)
    public static func len(_ s: String) -> Int { s.unicodeScalars.count }

    /// s[a:b] with Python's clamping (negative indices count from the end).
    public static func slice(_ s: String, _ a: Int? = nil, _ b: Int? = nil) -> String {
        let sc = scalars(s)
        let n = sc.count
        func norm(_ x: Int?, _ dflt: Int) -> Int {
            guard var v = x else { return dflt }
            if v < 0 { v += n }
            return min(max(v, 0), n)
        }
        let lo = norm(a, 0), hi = norm(b, n)
        return lo >= hi ? "" : string(sc[lo..<hi])
    }

    /// s[:n]
    public static func prefix(_ s: String, _ n: Int) -> String { slice(s, nil, n) }

    /// str.strip() / str.strip(chars)
    public static func strip(_ s: String, _ chars: String? = nil) -> String { rstrip(lstrip(s, chars), chars) }

    public static func lstrip(_ s: String, _ chars: String? = nil) -> String {
        let set = chars.map { Set($0.unicodeScalars) }
        let sc = scalars(s)
        var i = 0
        while i < sc.count, set.map({ $0.contains(sc[i]) }) ?? isSpace(sc[i]) { i += 1 }
        return string(sc[i...])
    }

    public static func rstrip(_ s: String, _ chars: String? = nil) -> String {
        let set = chars.map { Set($0.unicodeScalars) }
        let sc = scalars(s)
        var j = sc.count
        while j > 0, set.map({ $0.contains(sc[j - 1]) }) ?? isSpace(sc[j - 1]) { j -= 1 }
        return string(sc[..<j])
    }

    /// str.split() with no arguments: runs of whitespace, no empty strings.
    public static func split(_ s: String) -> [String] {
        var out: [String] = []
        var cur = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            if isSpace(c) {
                if !cur.isEmpty { out.append(String(cur)); cur = String.UnicodeScalarView() }
            } else {
                cur.append(c)
            }
        }
        if !cur.isEmpty { out.append(String(cur)) }
        return out
    }

    /// str.split(sep) with a literal separator.
    public static func split(_ s: String, sep: String) -> [String] {
        let a = scalars(s), b = scalars(sep)
        guard !b.isEmpty else { return [s] }
        var out: [String] = []
        var cur = String.UnicodeScalarView()
        var i = 0
        while i < a.count {
            if i + b.count <= a.count, Array(a[i..<(i + b.count)]) == b {
                out.append(String(cur)); cur = String.UnicodeScalarView(); i += b.count
            } else {
                cur.append(a[i]); i += 1
            }
        }
        out.append(String(cur))
        return out
    }

    /// str.splitlines()
    public static func splitlines(_ s: String) -> [String] {
        var out: [String] = []
        var cur = String.UnicodeScalarView()
        let sc = scalars(s)
        var i = 0
        while i < sc.count {
            let c = sc[i]
            switch c.value {
            case 0x0A, 0x0B, 0x0C, 0x1C, 0x1D, 0x1E, 0x85, 0x2028, 0x2029:
                out.append(String(cur)); cur = String.UnicodeScalarView()
            case 0x0D:
                out.append(String(cur)); cur = String.UnicodeScalarView()
                if i + 1 < sc.count, sc[i + 1].value == 0x0A { i += 1 }
            default:
                cur.append(c)
            }
            i += 1
        }
        if !cur.isEmpty { out.append(String(cur)) }
        return out
    }

    /// str.replace(old, new): literal, code point by code point (Foundation's replacingOccurrences is not literal by default
    /// and treats a combining mark as part of its base character).
    public static func replace(_ s: String, _ old: String, _ new: String) -> String {
        let a = scalars(s), b = scalars(old)
        guard !b.isEmpty, a.count >= b.count else { return s }
        var out = String.UnicodeScalarView()
        var i = 0
        while i < a.count {
            if i + b.count <= a.count, a[i] == b[0], Array(a[i..<(i + b.count)]) == b {
                out.append(contentsOf: new.unicodeScalars)
                i += b.count
            } else {
                out.append(a[i])
                i += 1
            }
        }
        return String(out)
    }

    /// " ".join(s.split())
    public static func flat(_ s: String) -> String { split(s).joined(separator: " ") }

    /// str.lower()
    public static func lower(_ s: String) -> String { s.lowercased() }

    /// unicodedata.normalize("NFKC", s)
    public static func nfkc(_ s: String) -> String { s.precomposedStringWithCompatibilityMapping }

    /// str.rfind(sub) on code points; -1 when absent.
    public static func rfind(_ s: String, _ sub: String) -> Int {
        let a = scalars(s), b = scalars(sub)
        guard b.count <= a.count else { return -1 }
        var i = a.count - b.count
        while i >= 0 {
            if Array(a[i..<(i + b.count)]) == b { return i }
            i -= 1
        }
        return -1
    }

    /// Python's `<` on str (code point order).
    public static func less(_ a: String, _ b: String) -> Bool {
        let x = Array(a.unicodeScalars.map { $0.value }), y = Array(b.unicodeScalars.map { $0.value })
        return x.lexicographicallyPrecedes(y)
    }

    /// str.endswith(tuple)
    public static func endsWith(_ s: String, _ any: [String]) -> Bool { any.contains { s.unicodeScalars.suffix($0.unicodeScalars.count).elementsEqual($0.unicodeScalars) } }

    /// The bytes of s as UTF-8 cut at n bytes, decoded with errors="ignore" (a split character is dropped).
    public static func utf8Prefix(_ s: String, _ n: Int) -> String {
        let bytes = Array(s.utf8)
        if bytes.count <= n { return s }
        var cut = n
        // step back over continuation bytes of a split character
        while cut > 0 && (bytes[cut] & 0xC0) == 0x80 { cut -= 1 }
        return String(decoding: bytes[0..<cut], as: UTF8.self)
    }

    /// Stable sort (Python's sort is stable; Swift does not promise it).
    public static func stableSorted<T>(_ a: [T], by less: (T, T) -> Bool) -> [T] {
        a.enumerated().sorted { l, r in
            if less(l.element, r.element) { return true }
            if less(r.element, l.element) { return false }
            return l.offset < r.offset
        }.map { $0.element }
    }

    /// round(x, 4): Python rounds the exact binary value half-to-even; so does C's %.4f.
    public static func round4(_ x: Double) -> Double { Double(String(format: "%.4f", x)) ?? x }

    /// f"{x:g}"
    public static func formatG(_ x: Double) -> String { String(format: "%g", x) }

    /// Python repr of a float ("2.0", "0.5").
    public static func floatRepr(_ x: Double) -> String {
        if x.isNaN { return "nan" }
        if x.isInfinite { return x < 0 ? "-inf" : "inf" }
        if x == x.rounded(), abs(x) < 1e16 { return String(format: "%.1f", x) }
        return "\(x)"
    }

    /// Unicode general categories that intent.normalize drops (Cf, Cc, Cs, Co, Cn).
    public static func isDroppedCategory(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .format, .control, .surrogate, .privateUse, .unassigned: return true
        default: return false
        }
    }

    /// str.isdigit for ASCII-only checks used here.
    public static func isASCIIDigits(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 } }
}

/// Lazily built regexes from generated rule data, cached per pattern text.
enum RxCache {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Rx] = [:]

    static func get(_ p: Pat) -> Rx {
        let key = (p.ci ? "i:" : "c:") + p.pattern
        lock.lock()
        defer { lock.unlock() }
        if let r = cache[key] { return r }
        let r = Rx(p)
        cache[key] = r
        return r
    }

    static func get(_ pattern: String, ci: Bool = false) -> Rx { get(Pat(pattern, ci: ci)) }
}
