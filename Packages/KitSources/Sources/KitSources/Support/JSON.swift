import Foundation

public enum JSON: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSON])
    case object([(String, JSON)])

    public static func == (a: JSON, b: JSON) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case let (.bool(x), .bool(y)): return x == y
        case let (.int(x), .int(y)): return x == y
        case let (.double(x), .double(y)): return x == y
        case let (.int(x), .double(y)), let (.double(y), .int(x)): return Double(x) == y
        case let (.string(x), .string(y)): return x == y
        case let (.array(x), .array(y)): return x == y
        case let (.object(x), .object(y)):
            // equality ignores order (like Python dict ==)
            guard x.count == y.count else { return false }
            var d: [String: JSON] = [:]
            for (k, v) in y { d[k] = v }
            return x.allSatisfy { d[$0.0] == $0.1 }
        default: return false
        }
    }

    // MARK: access

    public subscript(key: String) -> JSON? {
        if case let .object(pairs) = self { return pairs.last(where: { $0.0 == key })?.1 }
        return nil
    }

    public func get(_ key: String) -> JSON? { self[key] }
    public var string: String? { if case let .string(s) = self { return s }; return nil }
    public var array: [JSON]? { if case let .array(a) = self { return a }; return nil }
    public var object: [(String, JSON)]? { if case let .object(o) = self { return o }; return nil }
    public var isObject: Bool { object != nil }
    public var isNull: Bool { if case .null = self { return true }; return false }
    public var bool: Bool? { if case let .bool(b) = self { return b }; return nil }
    /// An int that is not a bool (Python `isinstance(v, int) and not isinstance(v, bool)`).
    public var int: Int? { if case let .int(i) = self { return i }; return nil }
    public var double: Double? {
        switch self { case let .double(d): return d; case let .int(i): return Double(i); default: return nil }
    }

    /// Python truthiness.
    public var truthy: Bool {
        switch self {
        case .null: return false
        case let .bool(b): return b
        case let .int(i): return i != 0
        case let .double(d): return d != 0
        case let .string(s): return !s.isEmpty
        case let .array(a): return !a.isEmpty
        case let .object(o): return !o.isEmpty
        }
    }

    public var pyStr: String {
        switch self {
        case .null: return "None"
        case let .bool(b): return b ? "True" : "False"
        case let .int(i): return String(i)
        case let .double(d): return Py.floatRepr(d)
        case let .string(s): return s
        case .array, .object: return pyRepr
        }
    }

    /// Python repr for containers (only used for odd inputs; best effort).
    var pyRepr: String {
        switch self {
        case let .string(s): return Py.repr(s)
        case let .array(a): return "[" + a.map { $0.pyRepr }.joined(separator: ", ") + "]"
        case let .object(o): return "{" + o.map { "\(Py.repr($0.0)): \($0.1.pyRepr)" }.joined(separator: ", ") + "}"
        default: return pyStr
        }
    }

    // MARK: Python json.dumps(obj, sort_keys=..., ensure_ascii=True) with the default separators

    public func dumps(sortKeys: Bool = false) -> String {
        switch self {
        case .null: return "null"
        case let .bool(b): return b ? "true" : "false"
        case let .int(i): return String(i)
        case let .double(d): return d.isNaN ? "NaN" : d.isInfinite ? (d < 0 ? "-Infinity" : "Infinity") : Py.floatRepr(d)
        case let .string(s): return JSON.quote(s)
        case let .array(a): return "[" + a.map { $0.dumps(sortKeys: sortKeys) }.joined(separator: ", ") + "]"
        case let .object(o):
            let pairs = sortKeys ? Py.stableSorted(o) { Py.less($0.0, $1.0) } : o
            return "{" + pairs.map { JSON.quote($0.0) + ": " + $0.1.dumps(sortKeys: sortKeys) }.joined(separator: ", ") + "}"
        }
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if u.value < 0x20 || u.value > 0x7E {
                    if u.value > 0xFFFF {
                        let v = u.value - 0x10000
                        out += String(format: "\\u%04x\\u%04x", 0xD800 + (v >> 10), 0xDC00 + (v & 0x3FF))
                    } else {
                        out += String(format: "\\u%04x", u.value)
                    }
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }

    // MARK: parse

    public struct ParseError: Error, CustomStringConvertible {
        public let offset: Int
        public let reason: String
        public var description: String { "JSON parse error at \(offset): \(reason)" }
    }

    public static func parse(_ text: String) throws -> JSON {
        var p = Parser(Array(text.utf8))
        p.ws()
        let v = try p.value(depth: 0)
        p.ws()
        guard p.i == p.b.count else { throw ParseError(offset: p.i, reason: "trailing data") }
        return v
    }

    public static func parse(_ data: Data) throws -> JSON {
        guard let s = String(data: data, encoding: .utf8) else { throw ParseError(offset: 0, reason: "not UTF-8") }
        return try parse(s)
    }

    struct Parser {
        let b: [UInt8]
        var i = 0
        init(_ b: [UInt8]) { self.b = b }

        mutating func ws() { while i < b.count, b[i] == 0x20 || b[i] == 0x0A || b[i] == 0x0D || b[i] == 0x09 { i += 1 } }

        func err(_ r: String) -> ParseError { ParseError(offset: i, reason: r) }

        mutating func lit(_ s: String) throws {
            let u = Array(s.utf8)
            guard i + u.count <= b.count, Array(b[i..<(i + u.count)]) == u else { throw err("expected \(s)") }
            i += u.count
        }

        mutating func value(depth: Int) throws -> JSON {
            guard depth < 512 else { throw err("too deep") }
            guard i < b.count else { throw err("unexpected end") }
            switch b[i] {
            case UInt8(ascii: "n"): try lit("null"); return .null
            case UInt8(ascii: "t"): try lit("true"); return .bool(true)
            case UInt8(ascii: "f"): try lit("false"); return .bool(false)
            case UInt8(ascii: "\""): return .string(try str())
            case UInt8(ascii: "["):
                i += 1; ws()
                var a: [JSON] = []
                if i < b.count, b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                while true {
                    ws(); a.append(try value(depth: depth + 1)); ws()
                    guard i < b.count else { throw err("unterminated array") }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                    throw err("expected , or ]")
                }
            case UInt8(ascii: "{"):
                i += 1; ws()
                var o: [(String, JSON)] = []
                if i < b.count, b[i] == UInt8(ascii: "}") { i += 1; return .object(o) }
                while true {
                    ws()
                    guard i < b.count, b[i] == UInt8(ascii: "\"") else { throw err("expected key") }
                    let k = try str(); ws()
                    guard i < b.count, b[i] == UInt8(ascii: ":") else { throw err("expected :") }
                    i += 1; ws()
                    let v = try value(depth: depth + 1)
                    if let at = o.firstIndex(where: { $0.0 == k }) { o[at].1 = v } else { o.append((k, v)) }  // last wins, first position
                    ws()
                    guard i < b.count else { throw err("unterminated object") }
                    if b[i] == UInt8(ascii: ",") { i += 1; continue }
                    if b[i] == UInt8(ascii: "}") { i += 1; return .object(o) }
                    throw err("expected , or }")
                }
            default:
                return try number()
            }
        }

        mutating func number() throws -> JSON {
            // Python json: NaN, Infinity, -Infinity are accepted; otherwise the strict JSON number grammar
            for (word, val) in [("NaN", Double.nan), ("Infinity", Double.infinity), ("-Infinity", -Double.infinity)] {
                let u = Array(word.utf8)
                if i + u.count <= b.count, Array(b[i..<(i + u.count)]) == u { i += u.count; return .double(val) }
            }
            let start = i
            func digits() -> Int { let s = i; while i < b.count, b[i] >= 0x30, b[i] <= 0x39 { i += 1 }; return i - s }
            if i < b.count, b[i] == UInt8(ascii: "-") { i += 1 }
            guard i < b.count else { throw err("bad value") }
            if b[i] == UInt8(ascii: "0") { i += 1 } else if digits() == 0 { throw err("bad value") }
            var isFloat = false
            if i < b.count, b[i] == UInt8(ascii: "."), i + 1 < b.count, b[i + 1] >= 0x30, b[i + 1] <= 0x39 { isFloat = true; i += 1; _ = digits() }
            if i < b.count, b[i] == UInt8(ascii: "e") || b[i] == UInt8(ascii: "E") {
                let save = i
                i += 1
                if i < b.count, b[i] == UInt8(ascii: "+") || b[i] == UInt8(ascii: "-") { i += 1 }
                if digits() == 0 { i = save } else { isFloat = true }
            }
            guard let s = String(bytes: b[start..<i], encoding: .ascii) else { throw err("bad value") }
            if !isFloat, let n = Int(s) { return .int(n) }
            guard let d = Double(s) else { throw err("bad number") }
            return .double(d)
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= b.count, let s = String(bytes: b[i..<(i + 4)], encoding: .ascii), let v = UInt32(s, radix: 16) else { throw err("bad \\u") }
            i += 4
            return v
        }

        mutating func str() throws -> String {
            i += 1  // opening quote
            var out = String.UnicodeScalarView()
            var raw: [UInt8] = []
            func flush() { if !raw.isEmpty { out.append(contentsOf: String(decoding: raw, as: UTF8.self).unicodeScalars); raw.removeAll() } }
            while true {
                guard i < b.count else { throw err("unterminated string") }
                let c = b[i]
                if c == UInt8(ascii: "\"") { i += 1; flush(); return String(out) }
                if c == UInt8(ascii: "\\") {
                    flush()
                    i += 1
                    guard i < b.count else { throw err("bad escape") }
                    let e = b[i]; i += 1
                    switch e {
                    case UInt8(ascii: "\""): out.append("\"")
                    case UInt8(ascii: "\\"): out.append("\\")
                    case UInt8(ascii: "/"): out.append("/")
                    case UInt8(ascii: "b"): out.append("\u{08}")
                    case UInt8(ascii: "f"): out.append("\u{0C}")
                    case UInt8(ascii: "n"): out.append("\n")
                    case UInt8(ascii: "r"): out.append("\r")
                    case UInt8(ascii: "t"): out.append("\t")
                    case UInt8(ascii: "u"):
                        var v = try hex4()
                        if v >= 0xD800 && v < 0xDC00, i + 1 < b.count, b[i] == UInt8(ascii: "\\"), b[i + 1] == UInt8(ascii: "u") {
                            let save = i
                            i += 2
                            let lo = try hex4()
                            if lo >= 0xDC00 && lo < 0xE000 { v = 0x10000 + ((v - 0xD800) << 10) + (lo - 0xDC00) } else { i = save }
                        }
                        out.append(Unicode.Scalar(v) ?? "\u{FFFD}")
                    default: throw err("bad escape")
                    }
                    continue
                }
                if c < 0x20 { throw err("control character in string") }
                raw.append(c)
                i += 1
            }
        }
    }
}

extension JSON {
    /// Build from plain Swift values (tests and adapters).
    public init(_ s: String) { self = .string(s) }

    /// The object's pairs as a dictionary (last key wins).
    public var dict: [String: JSON] {
        var d: [String: JSON] = [:]
        for (k, v) in object ?? [] { d[k] = v }
        return d
    }
}
