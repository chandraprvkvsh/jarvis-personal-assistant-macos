import Foundation

/// Rule 1 of the design: known tool, known names, right types, inside the limits. Anything else is refused, never repaired.
public enum ToolArguments {
    public static func read(_ call: ToolCall) throws -> (ToolSpec, ToolValues) {
        guard let spec = ToolCatalog.spec(call.name) else { throw ToolRefusal.unknownTool }
        let raw = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let o = raw.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { throw ToolRefusal.badArguments }
        guard Set(o.keys).isSubset(of: spec.params.map(\.name)) else { throw ToolRefusal.badArguments }
        var v = ToolValues()
        for p in spec.params {
            let x = o[p.name]
            var absent = x == nil || x is NSNull
            // Models fill what they do not need with "".
            if let s = x as? String, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { absent = true }
            if absent { if p.needed { throw ToolRefusal.missingArgument }; continue }
            switch p.kind {
            case .text(let max):
                guard let s = x as? String else { throw ToolRefusal.badArguments }
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                guard t.count <= max, !t.contains(where: { "{}[]<>".contains($0) || $0.isNewline }), !t.unicodeScalars.contains(where: { [.control, .format].contains($0.properties.generalCategory) }) else { throw ToolRefusal.badArguments }
                v.texts[p.name] = t
            case .choice(let c):
                guard let s = x as? String, c.contains(s) else { throw ToolRefusal.badArguments }
                v.texts[p.name] = s
            case .number, .whole:
                guard let n = x as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { throw ToolRefusal.badArguments }
                if case .whole(let r) = p.kind { guard n.doubleValue == n.doubleValue.rounded(), r.contains(Int(clamping: Int64(max(-1e9, min(1e9, n.doubleValue))))) else { throw ToolRefusal.badArguments } }
                v.numbers[p.name] = n.doubleValue
            case .refs(let max):
                // One reference is often written without its list.
                guard let l = (x as? [String]) ?? (x as? String).map({ [$0] }), !l.isEmpty, l.count <= max, Set(l).count == l.count else { throw ToolRefusal.badArguments }
                v.refs = l
            }
        }
        return (spec, v)
    }
}
