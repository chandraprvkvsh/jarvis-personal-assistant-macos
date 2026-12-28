import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum LLMURLRefusal: String, Codable, Equatable, Sendable, Error {
    case invalidURL = "invalid_url"
    case schemeOrHost = "scheme_or_host"
    case userinfo
    case queryOrFragment = "query_or_fragment"
    case badHost = "bad_host"
    case nonCanonicalNumeric = "non_canonical_numeric"
    case refusedAddress = "refused_address"
    case plainHTTPNotPrivate = "plain_http_not_private"
}

public enum LLMHostClass: String, Codable, Equatable, Sendable { case loopback, lan, https }

public enum LLMURLDecision: Equatable, Sendable {
    case allow(LLMHostClass)
    case deny(LLMURLRefusal)
}

public enum LLMAddressClass: Int, Equatable, Sendable {
    case loopback = 0, privateNet = 1, global = 2, shared = 3, refused = 4
}

public enum LLMURL {
    public static let maxURLLength = 2048

    public static func check(_ url: String) -> LLMURLDecision {
        // 1. characters
        if url.isEmpty || url.count > maxURLLength { return .deny(.invalidURL) }
        for ch in url.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(ch) || ch.value < 32 || ch.value == 127 || ch == "\\" { return .deny(.invalidURL) }
        }
        // 2. split like urlsplit
        guard let parts = split(url) else { return .deny(.invalidURL) }
        // 3. port must parse (Python's parts.port raises ValueError)
        let host: String
        switch parseNetloc(parts.netloc) {
        case .failure: return .deny(.invalidURL)
        case .success(let h): host = h
        }
        // 4. scheme
        guard parts.scheme == "http" || parts.scheme == "https" else { return .deny(.schemeOrHost) }
        if parts.netloc.contains("@") { return .deny(.userinfo) }
        if !parts.query.isEmpty || !parts.fragment.isEmpty { return .deny(.queryOrFragment) }
        let h = host.lowercased()
        if h.isEmpty { return .deny(.schemeOrHost) }
        if h.contains("%") || h.hasSuffix(".") || h.hasPrefix(".") { return .deny(.badHost) }

        let https = parts.scheme == "https"
        var ip4: [UInt8]? = nil
        var ip6: [UInt8]? = nil
        if h.contains(":") {
            guard let b = parseIPv6(h) else { return .deny(.badHost) }
            ip6 = b
        } else if isNumericLabel(String(h.split(separator: ".", omittingEmptySubsequences: false).last ?? "")) {
            guard let b = parseCanonicalIPv4(h) else { return .deny(.nonCanonicalNumeric) }
            ip4 = b
        }

        if ip4 != nil || ip6 != nil {
            var cls: LLMAddressClass
            var isULA = false
            if let b = ip6 {
                if (b[0] & 0xFE) == 0xFC {  // fc00::/7
                    isULA = true
                    cls = isMetadataULA(b) ? .refused : .privateNet
                } else {
                    cls = classify6(b)
                }
            } else {
                cls = classify4(ip4!)
            }
            if cls == .refused { return .deny(.refusedAddress) }
            if https { return .allow(.https) }
            if cls == .loopback { return .allow(.loopback) }
            if cls == .privateNet, ip4 != nil || isULA { return .allow(.lan) }
        } else if h == "localhost" {
            return .allow(https ? .https : .loopback)
        } else if https {
            return .allow(.https)
        }
        return .deny(.plainHTTPNotPrivate)
    }

    // MARK: urlsplit

    struct Parts { var scheme: String; var netloc: String; var path: String; var query: String; var fragment: String }

    /// Python urlsplit for the cases that matter here. Returns nil when Python would raise ValueError
    /// ("Invalid IPv6 URL", an IPv4 address or garbage inside brackets).
    static func split(_ input: String) -> Parts? {
        var rest = Substring(input)
        var scheme = ""
        if let colon = rest.firstIndex(of: ":"), colon != rest.startIndex {
            let candidate = rest[rest.startIndex..<colon]
            if let first = candidate.unicodeScalars.first, first.isASCII, first.properties.isAlphabetic,
               candidate.unicodeScalars.allSatisfy({ isSchemeChar($0) }) {
                scheme = candidate.lowercased()
                rest = rest[rest.index(after: colon)...]
            }
        }
        var netloc = ""
        if rest.hasPrefix("//") {
            rest = rest.dropFirst(2)
            let end = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
            netloc = String(rest[rest.startIndex..<end])
            rest = rest[end...]
        }
        let open = netloc.contains("["), close = netloc.contains("]")
        if open != close { return nil }
        if open && close {
            // Python 3.14 also refuses brackets anywhere but around the whole host: "[...]" or "[...]:port" after any userinfo.
            let hostinfo = netloc.split(separator: "@", omittingEmptySubsequences: false).last.map(String.init) ?? netloc
            guard hostinfo.hasPrefix("["), let closeAt = hostinfo.firstIndex(of: "]") else { return nil }
            let after = hostinfo[hostinfo.index(after: closeAt)...]
            if !(after.isEmpty || after.hasPrefix(":")) { return nil }
            // Python >= 3.11.4: the bracketed text must be an IPv6 literal (an IPv4 literal in brackets is an error).
            let afterOpen = netloc[netloc.index(after: netloc.firstIndex(of: "[")!)...]
            guard let closeIdx = afterOpen.firstIndex(of: "]") else { return nil }
            let inner = String(afterOpen[afterOpen.startIndex..<closeIdx])
            if inner.hasPrefix("v") || inner.hasPrefix("V") {
                // IPvFuture: not an address we accept; handled later as a name over https only.
            } else {
                let addr = inner.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? inner
                if parseIPv6(addr) == nil { return nil }
            }
        }
        var fragment = ""
        if let hash = rest.firstIndex(of: "#") {
            fragment = String(rest[rest.index(after: hash)...])
            rest = rest[rest.startIndex..<hash]
        }
        var query = ""
        if let q = rest.firstIndex(of: "?") {
            query = String(rest[rest.index(after: q)...])
            rest = rest[rest.startIndex..<q]
        }
        return Parts(scheme: scheme, netloc: netloc, path: String(rest), query: query, fragment: fragment)
    }

    static func isSchemeChar(_ c: Unicode.Scalar) -> Bool {
        (c.value >= 97 && c.value <= 122) || (c.value >= 65 && c.value <= 90) || (c.value >= 48 && c.value <= 57) || c == "+" || c == "-" || c == "."
    }

    /// hostname (lowercase later) and validation of the port, like urlsplit().hostname / .port.
    static func parseNetloc(_ netloc: String) -> Result<String, LLMURLRefusal> {
        let hostinfo = netloc.split(separator: "@", omittingEmptySubsequences: false).last.map(String.init) ?? netloc
        var hostname: String
        var port: String
        if let open = hostinfo.firstIndex(of: "[") {
            let bracketed = hostinfo[hostinfo.index(after: open)...]
            if let close = bracketed.firstIndex(of: "]") {
                hostname = String(bracketed[bracketed.startIndex..<close])
                let tail = bracketed[bracketed.index(after: close)...]
                if let colon = tail.firstIndex(of: ":") { port = String(tail[tail.index(after: colon)...]) } else { port = "" }
            } else { hostname = String(bracketed); port = "" }
        } else if let colon = hostinfo.firstIndex(of: ":") {
            hostname = String(hostinfo[hostinfo.startIndex..<colon])
            port = String(hostinfo[hostinfo.index(after: colon)...])
        } else { hostname = hostinfo; port = "" }
        if !port.isEmpty {
            guard port.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }), let n = Int(port), (0...65535).contains(n) else {
                return .failure(.invalidURL)
            }
        }
        return .success(hostname)
    }

    // MARK: numeric hosts

    /// `^(0x[0-9a-f]*|[0-9]+)$` on the last dotted label.
    static func isNumericLabel(_ s: String) -> Bool {
        if s.isEmpty { return false }
        if s.hasPrefix("0x") { return s.dropFirst(2).unicodeScalars.allSatisfy { ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102) } }
        return s.unicodeScalars.allSatisfy { $0.value >= 48 && $0.value <= 57 }
    }

    /// Exactly four decimal octets, no leading zeros, each 0-255. Anything else is non-canonical.
    public static func parseCanonicalIPv4(_ s: String) -> [UInt8]? {
        let labels = s.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4 else { return nil }
        var out: [UInt8] = []
        for l in labels {
            guard !l.isEmpty, l.count <= 3, l.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else { return nil }
            if l.count > 1 && l.hasPrefix("0") { return nil }
            guard let n = Int(l), n <= 255 else { return nil }
            out.append(UInt8(n))
        }
        return out
    }

    /// 16 bytes, or nil. Uses inet_pton so compressed forms and an embedded IPv4 tail behave like the C library.
    public static func parseIPv6(_ s: String) -> [UInt8]? {
        guard !s.isEmpty, !s.contains("%") else { return nil }
        var addr = in6_addr()
        let ok = s.withCString { inet_pton(AF_INET6, $0, &addr) }
        guard ok == 1 else { return nil }
        return withUnsafeBytes(of: &addr) { Array($0) }
    }

    static func inNet(_ b: [UInt8], _ net: [UInt8], _ bits: Int) -> Bool {
        guard b.count == net.count else { return false }
        var remaining = bits
        for i in 0..<b.count {
            if remaining <= 0 { break }
            let take = min(8, remaining)
            let mask = UInt8(truncatingIfNeeded: 0xFF << (8 - take))
            if (b[i] & mask) != (net[i] & mask) { return false }
            remaining -= take
        }
        return true
    }

    static func v6(_ groups: [UInt16]) -> [UInt8] {
        var out: [UInt8] = []
        for g in groups { out.append(UInt8(g >> 8)); out.append(UInt8(g & 0xFF)) }
        return out
    }

    static func isMetadataULA(_ b: [UInt8]) -> Bool {
        inNet(b, v6([0xfd00, 0x0ec2, 0, 0, 0, 0, 0, 0]), 32) || inNet(b, v6([0xfd20, 0x00ce, 0, 0, 0, 0, 0, 0]), 32)
    }

    public static func classify4(_ b: [UInt8]) -> LLMAddressClass {
        // refused: unspecified, multicast and the refused nets
        let refusedNets: [([UInt8], Int)] = [
            ([169, 254, 0, 0], 16), ([0, 0, 0, 0], 8), ([224, 0, 0, 0], 4), ([240, 0, 0, 0], 4),
            ([100, 100, 100, 200], 32), ([168, 63, 129, 16], 32), ([192, 0, 0, 0], 24), ([192, 88, 99, 0], 24),
        ]
        if refusedNets.contains(where: { inNet(b, $0.0, $0.1) }) { return .refused }
        if inNet(b, [127, 0, 0, 0], 8) { return .loopback }
        if inNet(b, [10, 0, 0, 0], 8) || inNet(b, [172, 16, 0, 0], 12) || inNet(b, [192, 168, 0, 0], 16) { return .privateNet }
        if inNet(b, [100, 64, 0, 0], 10) { return .shared }
        let nonGlobal: [([UInt8], Int)] = [([192, 0, 2, 0], 24), ([198, 51, 100, 0], 24), ([203, 0, 113, 0], 24), ([198, 18, 0, 0], 15)]
        if nonGlobal.contains(where: { inNet(b, $0.0, $0.1) }) { return .refused }
        return .global
    }

    static func embedded4(_ b: [UInt8]) -> [[UInt8]] {
        let zero8 = Array(b[0..<8]).allSatisfy { $0 == 0 }
        // IPv4-mapped ::ffff:a.b.c.d
        if zero8 && b[8] == 0 && b[9] == 0 && b[10] == 0xFF && b[11] == 0xFF { return [Array(b[12..<16])] }
        // NAT64 64:ff9b::/96
        if inNet(b, v6([0x0064, 0xff9b, 0, 0, 0, 0, 0, 0]), 96) { return [Array(b[12..<16])] }
        // IPv4-translated ::ffff:0:0:0/96
        if zero8 && b[8] == 0xFF && b[9] == 0xFF && b[10] == 0 && b[11] == 0 { return [Array(b[12..<16])] }
        // IPv4-compatible ::/96 (but not :: and ::1)
        if Array(b[0..<12]).allSatisfy({ $0 == 0 }) {
            let tail = Array(b[12..<16])
            let value = tail.reduce(0) { ($0 << 8) | Int($1) }
            if value > 1 { return [tail] }
        }
        // 6to4 2002::/16
        if b[0] == 0x20 && b[1] == 0x02 { return [Array(b[2..<6])] }
        // Teredo 2001:0::/32: server and (bit-inverted) client
        if b[0] == 0x20 && b[1] == 0x01 && b[2] == 0 && b[3] == 0 {
            return [Array(b[4..<8]), Array(b[12..<16]).map { ~$0 }]
        }
        return []
    }

    public static func classify6(_ b: [UInt8]) -> LLMAddressClass {
        let hidden = embedded4(b)
        if !hidden.isEmpty {
            let worst = hidden.map { classify4($0) }.max { $0.rawValue < $1.rawValue } ?? .refused
            return (worst == .refused || worst == .loopback) ? .refused : worst
        }
        let unspecified = b.allSatisfy { $0 == 0 }
        let refusedNets: [([UInt8], Int)] = [
            (v6([0xfe80, 0, 0, 0, 0, 0, 0, 0]), 10), (v6([0xfd00, 0, 0, 0, 0, 0, 0, 0]), 8), (v6([0xfec0, 0, 0, 0, 0, 0, 0, 0]), 10),
            (v6([0xff00, 0, 0, 0, 0, 0, 0, 0]), 8), (v6([0x0064, 0xff9b, 1, 0, 0, 0, 0, 0]), 48),
        ]
        if unspecified || refusedNets.contains(where: { inNet(b, $0.0, $0.1) }) { return .refused }
        if b == v6([0, 0, 0, 0, 0, 0, 0, 1]) { return .loopback }
        if (b[0] & 0xFE) == 0xFC { return .privateNet }
        // Python is_global is false for these special-purpose ranges: refused here.
        let nonGlobal: [([UInt8], Int)] = [
            (v6([0x0100, 0, 0, 0, 0, 0, 0, 0]), 64), (v6([0x2001, 0x0db8, 0, 0, 0, 0, 0, 0]), 32),
        ]
        if nonGlobal.contains(where: { inNet(b, $0.0, $0.1) }) { return .refused }
        // 2001::/23 is non-global except a few allocations.
        if inNet(b, v6([0x2001, 0, 0, 0, 0, 0, 0, 0]), 23) {
            let exceptions: [([UInt8], Int)] = [
                (v6([0x2001, 0x0003, 0, 0, 0, 0, 0, 0]), 32), (v6([0x2001, 0x0004, 0x0112, 0, 0, 0, 0, 0]), 48),
                (v6([0x2001, 0x0020, 0, 0, 0, 0, 0, 0]), 28), (v6([0x2001, 0x0030, 0, 0, 0, 0, 0, 0]), 28),
            ]
            if !exceptions.contains(where: { inNet(b, $0.0, $0.1) }) { return .refused }
        }
        return .global
    }
}
