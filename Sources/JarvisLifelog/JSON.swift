import Foundation

/// What goes to lifelog and comes back. Fields this side does not know are kept, so a draft returns exactly as lifelog made it.
public enum JSON: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), list([JSON]), object([String: JSON])

    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let l = try? c.decode([JSON].self) { self = .list(l) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }
    public func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): if n == n.rounded(), abs(n) < 1e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .list(let l): try c.encode(l)
        case .object(let o): try c.encode(o)
        }
    }
    public subscript(_ k: String) -> JSON { get { if case .object(let o) = self { return o[k] ?? .null }; return .null } }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var number: Double? { if case .number(let n) = self { return n }; return nil }
    public var bool: Bool { self == .bool(true) }
    public var list: [JSON] { if case .list(let l) = self { return l }; return [] }
    public var object: [String: JSON] { if case .object(let o) = self { return o }; return [:] }
    public var strings: [String] { list.compactMap(\.string) }
}

extension JSON: ExpressibleByStringLiteral { public init(stringLiteral v: String) { self = .string(v) } }
