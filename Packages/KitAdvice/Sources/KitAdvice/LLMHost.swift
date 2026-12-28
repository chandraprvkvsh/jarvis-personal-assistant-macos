import Foundation

public enum LLMHost {
    /// class -> words for the badge and the banner (never the address)
    public static let classLabel: [String: String] = Dictionary(RuleData.LLMHost.HOST_CLASS_LABEL, uniquingKeysWith: { a, _ in a })

    /// urlsplit(url).hostname (lowercased, brackets removed) and .port (nil when absent) for a URL that already passed LLMURL.check.
    static func hostAndPort(_ url: String) -> (scheme: String, host: String, port: Int?)? {
        guard let parts = LLMURL.split(url) else { return nil }
        let hostinfo = parts.netloc.components(separatedBy: "@").last ?? parts.netloc
        var host: String
        var port = ""
        if hostinfo.hasPrefix("[") || hostinfo.contains("[") {
            guard let open = hostinfo.firstIndex(of: "[") else { return nil }
            let after = hostinfo[hostinfo.index(after: open)...]
            guard let close = after.firstIndex(of: "]") else { return nil }
            host = String(after[after.startIndex..<close])
            let tail = after[after.index(after: close)...]
            if let colon = tail.firstIndex(of: ":") { port = String(tail[tail.index(after: colon)...]) }
        } else if let colon = hostinfo.firstIndex(of: ":") {
            host = String(hostinfo[hostinfo.startIndex..<colon])
            port = String(hostinfo[hostinfo.index(after: colon)...])
        } else {
            host = hostinfo
        }
        host = host.lowercased()
        return (parts.scheme, host, port.isEmpty ? nil : Int(port))
    }

    /// (host_id, class) for a model URL that passes the llm_url policy, else nil.
    public static func hostID(for url: String) -> (id: String, hostClass: String)? {
        guard case let .allow(cls) = LLMURL.check(url), let hp = hostAndPort(url) else { return nil }
        var host = hp.host
        if host.contains(":") { host = "[\(host)]" }
        let p = hp.port ?? 0
        let port = p != 0 ? p : (hp.scheme == "https" ? 443 : 80)
        return ("\(hp.scheme)://\(host):\(port)", cls.rawValue)
    }

    /// 'loopback' | 'lan' | 'https' for a stored host id, or 'none'.
    public static func hostClass(_ hostID: String?) -> String {
        guard let h = hostID, !h.isEmpty, let got = LLMHost.hostID(for: h) else { return "none" }
        return got.hostClass
    }

    /// What the user types to confirm health or relationship sharing: the FULL host name or address (lower case, no port,
    /// no brackets). The same rule for every setup surface.
    public static func confirmWord(_ hostID: String) -> String {
        hostAndPort(hostID)?.host ?? ""
    }
}

public final class LiveModelHost: @unchecked Sendable {
    private let lock = NSLock()
    private var _id: String?
    private var _class: String?

    public init(url: String? = nil) { if let u = url { setFromURL(u) } }

    /// Set (or clear, for nil or a refused URL) the current host from a model URL; returns the new value.
    @discardableResult
    public func setFromURL(_ url: String?) -> String? {
        let got = url.flatMap { LLMHost.hostID(for: $0) }
        lock.lock(); defer { lock.unlock() }
        _id = got?.id
        _class = got?.hostClass
        return _id
    }

    public var current: String? { lock.lock(); defer { lock.unlock() }; return _id }
    public var currentClass: String? { lock.lock(); defer { lock.unlock() }; return _class }
}
