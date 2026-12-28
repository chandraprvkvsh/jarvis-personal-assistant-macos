// More Python string semantics used by the ports (repr, isalnum, isdigit, int from decimal digits).

import Foundation

extension Py {
    /// repr(str): quote choice, escapes, and \x / \u / \U for non-printable code points (Python's str.isprintable).
    public static func repr(_ s: String) -> String {
        let hasSingle = s.unicodeScalars.contains("'"), hasDouble = s.unicodeScalars.contains("\"")
        let q: Unicode.Scalar = hasSingle && !hasDouble ? "\"" : "'"
        var out = String.UnicodeScalarView()
        out.append(q)
        for c in s.unicodeScalars {
            switch c {
            case q: out.append("\\"); out.append(c)
            case "\\": out.append(contentsOf: "\\\\".unicodeScalars)
            case "\n": out.append(contentsOf: "\\n".unicodeScalars)
            case "\r": out.append(contentsOf: "\\r".unicodeScalars)
            case "\t": out.append(contentsOf: "\\t".unicodeScalars)
            default:
                if isPrintable(c) { out.append(c) } else {
                    let v = c.value
                    let t = v < 0x100 ? String(format: "\\x%02x", v) : v < 0x10000 ? String(format: "\\u%04x", v) : String(format: "\\U%08x", v)
                    out.append(contentsOf: t.unicodeScalars)
                }
            }
        }
        out.append(q)
        return String(out)
    }

    /// str.isprintable for one code point: not in Cc, Cf, Cs, Co, Cn, Zl, Zp, and not Zs other than the ASCII space.
    public static func isPrintable(_ c: Unicode.Scalar) -> Bool {
        if c.value == 0x20 { return true }
        switch c.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator, .spaceSeparator: return false
        default: return true
        }
    }

    /// str.isalpha for one code point (L*).
    public static func isAlpha(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    /// str.isdecimal / isdigit / isnumeric for one code point.
    public static func isDecimal(_ c: Unicode.Scalar) -> Bool { c.properties.numericType == .decimal }
    public static func isDigit(_ c: Unicode.Scalar) -> Bool { c.properties.numericType == .decimal || c.properties.numericType == .digit }
    public static func isNumeric(_ c: Unicode.Scalar) -> Bool { c.properties.numericType != nil }

    /// str.isalnum for one code point.
    public static func isAlnum(_ c: Unicode.Scalar) -> Bool { isAlpha(c) || isNumeric(c) }

    /// The value of a Unicode decimal digit (Nd), as `int()` reads it; nil for anything else.
    public static func decimalValue(_ c: Unicode.Scalar) -> Int? {
        guard c.properties.numericType == .decimal, let n = c.properties.numericValue else { return nil }
        return Int(n)
    }

    /// int(s) for a string of decimal digits only (no sign, no spaces); nil when not all Nd or on overflow.
    public static func intFromDigits<S: Sequence>(_ s: S) -> Int? where S.Element == Unicode.Scalar {
        var v = 0
        var any = false
        for c in s {
            guard let d = decimalValue(c) else { return nil }
            let (m, o1) = v.multipliedReportingOverflow(by: 10)
            let (a, o2) = m.addingReportingOverflow(d)
            if o1 || o2 { return nil }
            v = a
            any = true
        }
        return any ? v : nil
    }

    /// Python str ordering as a lexicographic comparison of code points, for sorted().
    public static func sortedStrings(_ a: [String]) -> [String] { a.sorted { less($0, $1) } }

    /// Python's `==` on str is code point equality (Swift's is canonical equivalence).
    public static func same(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }
}

extension String {
    /// Strict UTF-8 decode (Python bytes.decode("utf-8") raises on invalid input; Swift's String(decoding:) would repair it).
    init?(validatingUTF8Bytes bytes: [UInt8]) {
        // String(validating:as:) needs macOS 15. A repair always changes the bytes, so an unchanged round trip means the input was valid.
        let s = String(decoding: bytes, as: UTF8.self)
        guard s.utf8.elementsEqual(bytes) else { return nil }
        self = s
    }
}
