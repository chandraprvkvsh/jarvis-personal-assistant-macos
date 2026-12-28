import Foundation

/// Reads the one shape a plan can have: `{"v":1,"steps":[{"tool":"","args":{"":""},"quote":""}]}`. JSONSerialization would accept a name that
/// occurs twice and keep one of the two; here that, an unknown name, a number for a text or anything around the object is an error.
enum StrictJSON {
    static let maxBytes = 4096

    static func proposal(_ raw: String) throws -> PlanProposal {
        guard raw.utf8.count <= maxBytes else { throw PlanError(.tooLong) }
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A code fence around the object is the model's habit, not a second object.
        for f in ["```json", "```"] where t.hasPrefix(f) { t = String(t.dropFirst(f.count)); if t.hasSuffix("```") { t = String(t.dropLast(3)) }; break }
        var p = Reader(Array(t.unicodeScalars))
        guard case .object(let top) = try p.value(depth: 0), p.atEnd else { throw PlanError(.notOneObject) }
        guard Set(top.keys) == ["v", "steps"] else { throw PlanError(.badShape) }
        guard case .number("1")? = top["v"] else { throw PlanError(.badVersion) }
        guard case .array(let list)? = top["steps"] else { throw PlanError(.badShape) }
        guard !list.isEmpty else { throw PlanError(.noSteps) }
        guard list.count <= PlanProposal.maxSteps else { throw PlanError(.tooManySteps) }
        return PlanProposal(steps: try list.map { s in
            guard case .object(let o) = s, Set(o.keys) == ["tool", "args", "quote"], case .text(let tool)? = o["tool"], case .text(let quote)? = o["quote"], case .object(let args)? = o["args"] else { throw PlanError(.badShape) }
            return PlanStep(tool: tool, args: try args.mapValues { guard case .text(let x) = $0 else { throw PlanError(.badArguments) }; return x }, quote: quote)
        })
    }

    enum Value { case object([String: Value]), array([Value]), text(String), number(String) }

    struct Reader {
        let s: [Unicode.Scalar]; var i = 0
        init(_ s: [Unicode.Scalar]) { self.s = s }
        private var bad: PlanError { PlanError(.notOneObject) }
        mutating func space() { while i < s.count, [" ", "\n", "\t", "\r"].contains(s[i]) { i += 1 } }
        var atEnd: Bool { mutating get { space(); return i == s.count } }
        mutating func take(_ c: Unicode.Scalar) -> Bool { space(); guard i < s.count, s[i] == c else { return false }; i += 1; return true }

        mutating func value(depth: Int) throws -> Value {
            guard depth <= 4 else { throw bad }
            if take("{") {
                var out: [String: Value] = [:]
                if take("}") { return .object(out) }
                repeat {
                    let k = try text()
                    guard out[k] == nil else { throw PlanError(.badShape) }
                    guard take(":") else { throw bad }
                    out[k] = try value(depth: depth + 1)
                } while take(",")
                guard take("}") else { throw bad }
                return .object(out)
            }
            if take("[") {
                var out: [Value] = []
                if take("]") { return .array(out) }
                repeat { out.append(try value(depth: depth + 1)) } while take(",")
                guard take("]") else { throw bad }
                return .array(out)
            }
            space()
            guard i < s.count else { throw bad }
            if s[i] == "\"" { return .text(try text()) }
            var n = ""
            while i < s.count, "0123456789".unicodeScalars.contains(s[i]) { n.unicodeScalars.append(s[i]); i += 1 }
            guard !n.isEmpty else { throw PlanError(depth == 0 ? .notOneObject : .badShape) }       // null, true, -1: nothing a plan has
            return .number(n)
        }
        private mutating func hex() throws -> UInt32 {
            guard i + 4 <= s.count, let v = UInt32(String(String.UnicodeScalarView(s[i..<i + 4])), radix: 16) else { throw bad }
            i += 4
            return v
        }
        mutating func text() throws -> String {
            guard take("\"") else { throw bad }
            var out = ""
            while i < s.count {
                let c = s[i]; i += 1
                if c == "\"" { return out }
                guard c == "\\" else { guard c.value >= 0x20 else { throw bad }; out.unicodeScalars.append(c); continue }
                guard i < s.count else { throw bad }
                let e = s[i]; i += 1
                switch e {
                case "\"", "\\", "/": out.unicodeScalars.append(e)
                case "n", "t", "r": out.append(" ")
                case "u":
                    var v = try hex()
                    // An emoji comes as two halves; one alone is no character and is refused below.
                    if (0xD800..<0xDC00).contains(v), i + 2 <= s.count, s[i] == "\\", s[i + 1] == "u" {
                        i += 2; let low = try hex()
                        guard (0xDC00..<0xE000).contains(low) else { throw bad }
                        v = 0x10000 + ((v - 0xD800) << 10) + (low - 0xDC00)
                    }
                    guard let u = Unicode.Scalar(v) else { throw bad }
                    out.unicodeScalars.append(u)
                default: throw bad
                }
            }
            throw bad
        }
    }
}
