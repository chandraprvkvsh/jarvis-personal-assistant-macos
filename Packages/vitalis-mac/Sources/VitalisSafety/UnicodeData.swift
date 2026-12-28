import Foundation

/// General categories the normaliser needs. Everything else is `.other`.
enum GeneralCategory: UInt8 {
    case cc, cf, cs, co, cn, zl, zp, zs, mn, nd, other
}

final class UnicodeTables: @unchecked Sendable {
    static let shared = UnicodeTables()

    private var lo: [UInt32] = []
    private var hi: [UInt32] = []
    private var cat: [GeneralCategory] = []
    private var ascii = [GeneralCategory](repeating: .other, count: 128)
    private(set) var casefold: [UInt32: [UInt32]] = [:]
    private(set) var confusables: [UInt32: [UInt32]] = [:]
    private var nfd: [UInt32: [UInt32]] = [:]
    private var nfkdExtra: [UInt32: [UInt32]] = [:]
    private var composition: [UInt64: UInt32] = [:]
    private var ccc: [UInt32: UInt8] = [:]
    private var ignorableLo: [UInt32] = []
    private var ignorableHi: [UInt32] = []

    static let zeroWidth: Set<UInt32> = [
        0x00AD, 0x061C, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180E, 0x200B, 0x200C, 0x200D, 0x200E, 0x200F,
        0x2060, 0x2061, 0x2062, 0x2063, 0x2800, 0x3164, 0xFEFF, 0xFFA0,
    ]

    private init() {
        for line in SafetyResources.text("unicode_categories.v1.txt").split(separator: "\n") where !line.hasPrefix("#") {
            let p = line.split(separator: " ")
            guard p.count == 3, let a = UInt32(p[0], radix: 16), let b = UInt32(p[1], radix: 16) else { continue }
            lo.append(a); hi.append(b); cat.append(Self.category(String(p[2])))
        }
        precondition(!lo.isEmpty, "VitalisSafety: empty unicode category table")
        for i in 0..<128 { ascii[i] = lookup(UInt32(i)) }
        for line in SafetyResources.text("casefold.v1.txt").split(separator: "\n") where !line.hasPrefix("#") {
            let p = line.split(separator: "\t")
            guard p.count == 2, let cp = UInt32(p[0], radix: 16) else { continue }
            casefold[cp] = p[1].split(separator: " ").compactMap { UInt32($0, radix: 16) }
        }
        for line in SafetyResources.text("unicode_normalization.v1.txt").split(separator: "\n") where !line.hasPrefix("#") {
            let p = line.split(separator: " ")
            guard p.count >= 3 else { continue }
            let nums = p.dropFirst().compactMap { UInt32($0, radix: 16) }
            switch p[0] {
            case "D": nfd[nums[0]] = Array(nums.dropFirst())
            case "K": nfkdExtra[nums[0]] = Array(nums.dropFirst())
            case "C": composition[UInt64(nums[0]) << 32 | UInt64(nums[1])] = nums[2]
            case "X":
                if let c = UInt8(p[3]) { for cp in nums[0]...nums[1] { ccc[cp] = c } }
            default: break
            }
        }
        for row in Self.dataLines("confusables_ascii.v1.txt") {
            if let cp = UInt32(row[0], radix: 16) { confusables[cp] = row[1].unicodeScalars.map { $0.value } }
        }
        var spans: [(UInt32, UInt32)] = []
        for row in Self.dataLines("default_ignorable.v1.txt") {
            if let a = UInt32(row[0], radix: 16), let b = UInt32(row[1], radix: 16) { spans.append((a, b)) }
        }
        spans.sort { $0.0 < $1.0 }
        ignorableLo = spans.map { $0.0 }
        ignorableHi = spans.map { $0.1 }
    }

    private static func dataLines(_ file: String) -> [[String]] {
        SafetyResources.text(file).split(separator: "\n", omittingEmptySubsequences: true)
            .filter { !$0.hasPrefix("#") }
            .map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
            .filter { $0.count == 2 }
    }

    private static func category(_ name: String) -> GeneralCategory {
        switch name {
        case "Cc": return .cc
        case "Cf": return .cf
        case "Cs": return .cs
        case "Co": return .co
        case "Cn": return .cn
        case "Zl": return .zl
        case "Zp": return .zp
        case "Zs": return .zs
        case "Mn": return .mn
        case "Nd": return .nd
        default: return .other
        }
    }

    private func lookup(_ v: UInt32) -> GeneralCategory {
        var l = 0, h = lo.count - 1
        while l <= h {
            let m = (l + h) >> 1
            if v < lo[m] { h = m - 1 } else if v > hi[m] { l = m + 1 } else { return cat[m] }
        }
        return .cn
    }

    @inline(__always) func category(of v: UInt32) -> GeneralCategory { v < 128 ? ascii[Int(v)] : lookup(v) }

    /// Default_Ignorable_Code_Point plus the blank-looking fillers (`_ignorable` in the Python original).
    func isIgnorable(_ v: UInt32) -> Bool {
        if Self.zeroWidth.contains(v) { return true }
        var l = 0, h = ignorableLo.count - 1
        var best = -1
        while l <= h {
            let m = (l + h) >> 1
            if ignorableLo[m] <= v { best = m; l = m + 1 } else { h = m - 1 }
        }
        return best >= 0 && v <= ignorableHi[best]
    }
}

extension UnicodeTables {
    private static let sBase: UInt32 = 0xAC00, lBase: UInt32 = 0x1100, vBase: UInt32 = 0x1161, tBase: UInt32 = 0x11A7
    private static let lCount: UInt32 = 19, vCount: UInt32 = 21, tCount: UInt32 = 28
    private static let nCount = vCount * tCount, sCount = lCount * nCount

    private func decompose(_ v: UInt32, compat: Bool, into out: inout [UInt32]) {
        if v < 0x80 { out.append(v); return }
        if v >= Self.sBase && v < Self.sBase + Self.sCount {
            let s = v - Self.sBase
            out.append(Self.lBase + s / Self.nCount)
            out.append(Self.vBase + (s % Self.nCount) / Self.tCount)
            if s % Self.tCount != 0 { out.append(Self.tBase + s % Self.tCount) }
            return
        }
        if compat, let k = nfkdExtra[v] { out.append(contentsOf: k); return }
        if let d = nfd[v] { out.append(contentsOf: d) } else { out.append(v) }
    }

    private func composePair(_ a: UInt32, _ b: UInt32) -> UInt32? {
        if a >= Self.lBase && a < Self.lBase + Self.lCount && b >= Self.vBase && b < Self.vBase + Self.vCount {
            return Self.sBase + ((a - Self.lBase) * Self.vCount + (b - Self.vBase)) * Self.tCount
        }
        if a >= Self.sBase && a < Self.sBase + Self.sCount && (a - Self.sBase) % Self.tCount == 0
            && b > Self.tBase && b < Self.tBase + Self.tCount {
            return a + (b - Self.tBase)
        }
        return composition[UInt64(a) << 32 | UInt64(b)]
    }

    /// Unicode normalisation (UAX #15) driven by the generated tables: NFD, NFKD, NFC or NFKC of the scalars.
    func normalize(_ input: [UInt32], compat: Bool, compose: Bool) -> [UInt32] {
        if !input.contains(where: { $0 >= 0x80 }) { return input }
        var d: [UInt32] = []
        d.reserveCapacity(input.count + 8)
        for v in input { decompose(v, compat: compat, into: &d) }
        var i = 0
        while i < d.count {
            if (ccc[d[i]] ?? 0) == 0 { i += 1; continue }
            var j = i
            while j < d.count && (ccc[d[j]] ?? 0) != 0 { j += 1 }
            if j - i > 1 {
                var k = i + 1
                while k < j {  // insertion sort (stable)
                    let x = d[k]
                    let cx = ccc[x] ?? 0
                    var m = k - 1
                    while m >= i && (ccc[d[m]] ?? 0) > cx { d[m + 1] = d[m]; m -= 1 }
                    d[m + 1] = x
                    k += 1
                }
            }
            i = j
        }
        if !compose || d.isEmpty { return d }
        var out: [UInt32] = []
        out.reserveCapacity(d.count)
        var starterPos = -1
        var lastClass = 0
        for ch in d {
            let chClass = Int(ccc[ch] ?? 0)
            if starterPos >= 0, let comp = composePair(out[starterPos], ch), lastClass < chClass || lastClass == 0 {
                out[starterPos] = comp
                continue
            }
            if chClass == 0 { starterPos = out.count; lastClass = 0 } else { lastClass = chClass }
            out.append(ch)
        }
        return out
    }
}

@inline(__always) func scalars(_ s: String) -> [UInt32] { s.unicodeScalars.map { $0.value } }

func makeString(_ a: [UInt32]) -> String {
    var v = String.UnicodeScalarView()
    for x in a { if let u = Unicode.Scalar(x) { v.append(u) } }
    return String(v)
}

/// A regex written for Python's `re` (Unicode str patterns), translated for ICU: `\b`, `\w` and `\d` get Python's
/// meaning (`\w` is letters, numbers and underscore; `\d` is decimal digits; `\b` is a change between \w and not \w).
enum PyRegex {
    static let wordSet = "\\p{L}\\p{N}_"

    static func translate(_ p: String) -> String {
        let s = Array(p.unicodeScalars)
        var out = String.UnicodeScalarView()
        var inClass = false
        var i = 0
        func add(_ t: String) { out.append(contentsOf: t.unicodeScalars) }
        while i < s.count {
            let c = s[i]
            if c == "\\", i + 1 < s.count {
                switch s[i + 1] {
                case "b":
                    add(inClass ? "\\x08" : "(?:(?<![\(wordSet)])(?=[\(wordSet)])|(?<=[\(wordSet)])(?![\(wordSet)]))")
                case "w": add(inClass ? wordSet : "[\(wordSet)]")
                case "d": add("\\p{Nd}")
                default: out.append(c); out.append(s[i + 1])
                }
                i += 2
                continue
            }
            if c == "[" && !inClass { inClass = true } else if c == "]" && inClass { inClass = false }
            out.append(c)
            i += 1
        }
        return String(out)
    }

    static func compile(_ pattern: String) -> NSRegularExpression {
        do { return try NSRegularExpression(pattern: translate(pattern), options: []) } catch {
            fatalError("VitalisSafety: bad regex \(pattern)")
        }
    }

    /// Replace every match; `transform` gets the matched text (and may use the NSTextCheckingResult for groups).
    static func replace(_ re: NSRegularExpression, in text: String, _ transform: (NSString, NSTextCheckingResult) -> String) -> String {
        let ns = text as NSString
        let matches = re.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        if matches.isEmpty { return text }
        var out = ""
        var last = 0
        for m in matches {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += transform(ns, m)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}
