import Foundation

public enum EndpointClass: String, Codable, Equatable, Sendable { case loopback, lan, https }

public enum EndpointDecision: Equatable, Sendable {
    case allow(EndpointClass)
    case deny(String)    // a short machine reason - never the URL itself

    public var isAllowed: Bool { if case .allow = self { return true } else { return false } }

    /// Owner-facing warning, or nil. Plain http on the LAN is clear text.
    public var warning: String? {
        if case .allow(.lan) = self {
            return "This address is on your local network over plain http: the prompt, the replies and any key cross the network in clear text. Fine on a network you control; use https on a shared network."
        }
        return nil
    }
}

public protocol EndpointPolicy: Sendable {
    func check(_ url: String) -> EndpointDecision
}

/// Stricter fallback. Not a parser for hostile input beyond what it refuses: anything unusual is denied.
public struct LoopbackOnlyPolicy: EndpointPolicy {
    public init() {}

    public func check(_ raw: String) -> EndpointDecision {
        guard raw.count <= 2048 else { return .deny("invalid_url") }
        guard raw.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F && $0 != "\\" }) else { return .deny("invalid_url") }
        let lower = raw.lowercased()
        let scheme: String
        let rest: Substring
        if lower.hasPrefix("http://") { scheme = "http"; rest = lower.dropFirst(7) }
        else if lower.hasPrefix("https://") { scheme = "https"; rest = lower.dropFirst(8) }
        else { return .deny("scheme_or_host") }
        if rest.contains("?") || rest.contains("#") { return .deny("query_or_fragment") }
        let authority = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        if authority.contains("@") { return .deny("userinfo") }
        if authority.isEmpty { return .deny("scheme_or_host") }
        let host: String
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return .deny("bad_host") }
            host = String(authority[authority.index(after: authority.startIndex)..<close])
            let after = authority[authority.index(after: close)...]
            if !after.isEmpty && !Self.validPort(after) { return .deny("bad_host") }
        } else {
            let parts = authority.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return .deny("bad_host") }
            host = String(parts[0])
            if parts.count == 2 && !Self.validPort(":" + parts[1]) { return .deny("bad_host") }
        }
        let loopback = host == "localhost" || host == "127.0.0.1" || host == "::1"
        if scheme == "http" { return loopback ? .allow(.loopback) : .deny("plain_http_not_private") }
        // https: refuse numeric hosts other than 127.0.0.1 / ::1.
        if loopback { return .allow(.https) }
        if host.contains(":") || host.allSatisfy({ $0.isNumber || $0 == "." }) { return .deny("refused_address") }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ l in
            !l.isEmpty && l.count <= 63 && !l.hasPrefix("-") && !l.hasSuffix("-") && l.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }) else { return .deny("bad_host") }
        return .allow(.https)
    }

    static func validPort(_ s: Substring) -> Bool {
        guard s.hasPrefix(":") else { return false }
        let digits = s.dropFirst()
        guard !digits.isEmpty, digits.count <= 5, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let p = Int(digits) else { return false }
        return (1...65535).contains(p) && !(digits.count > 1 && digits.hasPrefix("0"))
    }
}
