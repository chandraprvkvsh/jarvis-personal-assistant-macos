import Foundation

public enum Injection {
    typealias D = RuleData.Injection
    public static let systemRule = D.SYSTEM_RULE
    public static let maxDataBytes = D.MAX_DATA_BYTES
    static let zeroWidth: Set<Unicode.Scalar> = Set(D._ZERO_WIDTH.compactMap { $0.unicodeScalars.first })
    static let control = Rx(D._CONTROL)
    static let close = Rx(D._CLOSE)
    static let open = Rx(D._OPEN)
    static let srcOK = Rx(D._SRC_OK)

    /// 128 bits from the system CSPRNG, as 32 hex characters.
    public static func newNonce() -> String { secureRandomBytes(16).map { String(format: "%02x", $0) }.joined() }

    static func sanitizeOnce(_ text: String, _ nonce: String?) -> String {
        var t = Py.string(text.unicodeScalars.filter { !zeroWidth.contains($0) })
        t = control.sub(t, with: "")
        t = close.sub(t, with: "")
        t = open.sub(t, with: "")
        if let n = nonce, !n.isEmpty { t = Py.replace(t, n, "") }
        return t
    }

    /// Repeat until stable: removing a tag can splice its neighbours into a new one.
    public static func sanitize(_ text: String, nonce: String? = nil) -> String {
        var t = text
        for _ in 0..<64 {
            let n = sanitizeOnce(t, nonce)
            if n == t { return n }
            t = n
        }
        return Py.replace(t, "<", "")
    }

    public static func capBytes(_ text: String, _ limit: Int = 4096) -> String {
        if text.utf8.count <= limit { return text }
        return Py.utf8Prefix(text, limit) + " [truncated]"
    }

    public static func wrapData(_ content: String, src: String, nonce: String) -> String {
        var text = sanitize(capBytes(sanitize(content, nonce: nonce)), nonce: nonce)
        text = Py.replace(text, "<", "&lt;")
        return "<data src=\"\(srcOK.sub(src, with: "_"))\" n=\"\(nonce)\">\(text)</data>"
    }
}
