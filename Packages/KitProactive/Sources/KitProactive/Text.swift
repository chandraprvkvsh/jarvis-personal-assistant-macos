import Foundation

public enum PText {
    public static func speakable(_ text: String) -> String { speakable(text, ProactiveData.Speakable.MAX_LINE_WORDS) }

    public static func speakable(_ text: String, _ maxWords: Int) -> String {
        var t = RxCache.get(ProactiveData.Speakable.CTRL).sub(text, with: " ")
        t = RxCache.get(ProactiveData.Speakable.URL).sub(t, with: "a link")
        t = RxCache.get(ProactiveData.Speakable.EMAIL).sub(t, with: "an address")
        t = RxCache.get(ProactiveData.Speakable.SECRET).sub(t, with: "")
        t = RxCache.get(ProactiveData.Speakable.EMOJI).sub(t, with: "")
        t = RxCache.get(ProactiveData.Speakable.MD).sub(t, with: " ")
        t = collapse(t)
        t = Py.strip(t, " .,;:-")
        let words = Py.split(t)
        if words.count > maxWords { t = words.prefix(max(maxWords, 0)).joined(separator: " ") }
        return t
    }

    /// re.sub(r"\s+", " ", t)
    static func collapse(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        var inSpace = false
        for c in s.unicodeScalars {
            if Py.isSpace(c) {
                if !inSpace { out.append(" ") }
                inSpace = true
            } else {
                out.append(c)
                inSpace = false
            }
        }
        return String(out)
    }

    public static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        n == 1 ? "\(n) \(one)" : "\(n) \(many.flatMap { $0.isEmpty ? nil : $0 } ?? one + "s")"
    }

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
