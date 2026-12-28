// Minimal copy of KitProactive.PText.fill: str.format with named fields, one left-to-right pass.
import Foundation

enum PText {
    /// str.format with named fields: one left-to-right pass, so substituted text is never re-scanned.
    static func fill(_ template: String, _ values: [String: String]) -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            let after = rest.index(after: open)
            if let close = rest[after...].firstIndex(of: "}"), let v = values[String(rest[after..<close])] {
                out += v
                rest = rest[rest.index(after: close)...]
            } else {
                out += "{"
                rest = rest[after...]
            }
        }
        out += rest
        return out
    }
}
