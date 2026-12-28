import Foundation

public enum ConsentCategories {
    public static let all: [String] = RuleData.Consent.CATEGORIES
    public static let unclassified = RuleData.Consent.UNCLASSIFIED
    public static let defaults: [(String, Bool)] = RuleData.Consent.DEFAULTS
    public static let bound: [String] = RuleData.Consent.BOUND
    public static let placeholder = RuleData.Consent.PLACEHOLDER
    static let sourceCategory: [String: String] = Dictionary(RuleData.Consent.SOURCE_CATEGORY, uniquingKeysWith: { a, _ in a })

    public static func category(forSource source: String?) -> String { sourceCategory[source ?? ""] ?? "general" }

    /// momentum profile sections: "energy" is health; the rest follows the source (general).
    public static func profileSectionCategory(_ section: String) -> String { section == "energy" ? "health" : category(forSource: "momentum") }

    /// Neutral line for "items exist but your privacy settings hold them back". Category names and counts only.
    public static func withheldNotice(_ counts0: [(String, Int)], noun: String = "memories") -> String {
        let counts = counts0.filter { $0.1 > 0 }
        if counts.isEmpty { return "" }
        let total = counts.reduce(0) { $0 + $1.1 }
        let cats = counts.map { $0.0 }.sorted(by: Py.less).joined(separator: ", ")
        var text = "Some \(noun) are withheld by your privacy settings (\(total) hidden, categories: \(cats)). "
            + "You can allow this category with `pa consent set`."
        if counts.contains(where: { bound.contains($0.0) }) {
            text += " Health and relationship items are allowed only with `pa advice setup`, which ties them to one model host."
        }
        if counts.contains(where: { $0.0 == unclassified }) { text += " Unclassified items are released one by one with `pa consent tag`." }
        return text
    }
}

/// Where the consent JSON lives (KitStore / a settings table on the Mac; in memory in tests).
public protocol ConsentStorage: AnyObject {
    func read() -> String?
    func write(_ json: String)
}

public final class InMemoryConsentStorage: ConsentStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    public init(_ value: String? = nil) { self.value = value }
    public func read() -> String? { lock.lock(); defer { lock.unlock() }; return value }
    public func write(_ json: String) { lock.lock(); value = json; lock.unlock() }
}

/// Read-only consent: the ONLY consent API the advice coordinator, the intent classifier and any model/voice path receive.
public protocol ConsentReader: Sendable {
    func effective() -> [String: Bool]
}

/// What the user typed on the Advice setup screen to confirm the host. Make it only from keyboard input on the settings
/// screen, never from speech, a model reply, a router match or a command-line flag.
public struct TypedHostConfirmation: Sendable {
    let text: String
    public init(keyboardText: String) { text = keyboardText }
}

/// Proof that Advice setup ran for one host with the user's typed confirmation. No public initializer.
public struct AdviceSetupGrant: Sendable {
    let cats: [(String, Bool)]
    let hostID: String
    let grantedUTC: String
    fileprivate init(cats: [(String, Bool)], hostID: String, grantedUTC: String) { self.cats = cats; self.hostID = hostID; self.grantedUTC = grantedUTC }
}

public enum ConsentError: Error, Equatable {
    case unknownCategory(String)
    case boundCategoryNeedsSetup(String)  // health/relationship can be allowed only through Advice setup
    case refusedModelURL                  // the model URL breaks the llm_url policy
    case confirmationMismatch             // the typed word is not this host's confirm word
}

public enum AdviceSetup {
    /// The confirm word the user must type for this model URL (shown next to the host on the setup screen).
    public static func confirmWord(forModelURL url: String) -> String? { LLMHost.hostID(for: url).map { LLMHost.confirmWord($0.id) } }

    /// Make a grant binding `categories` to the host of `modelURL`. Throws unless `typed` equals the host's confirm word.
    public static func grant(categories: [String: Bool], modelURL: String, typed: TypedHostConfirmation, now: Date = Date()) throws -> AdviceSetupGrant {
        guard let host = LLMHost.hostID(for: modelURL) else { throw ConsentError.refusedModelURL }
        let want = LLMHost.confirmWord(host.id)
        guard !want.isEmpty, Py.strip(typed.text).lowercased() == want.lowercased() else { throw ConsentError.confirmationMismatch }
        let cats = ConsentCategories.all.compactMap { c in categories[c].map { (c, $0) } }
        return AdviceSetupGrant(cats: cats, hostID: host.id, grantedUTC: isoUTC(now))
    }

    static func grantForTesting(cats: [(String, Bool)], hostID: String, grantedUTC: String = "2026-12-22T00:00:00Z") -> AdviceSetupGrant {
        AdviceSetupGrant(cats: cats.filter { ConsentCategories.all.contains($0.0) }, hostID: hostID, grantedUTC: grantedUTC)
    }

    static func isoUTC(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f.string(from: d)
    }
}

public struct AdviceState: Equatable, Sendable {
    public let effective: [String: Bool]
    public let stored: [String: Bool]
    public let bound: Bool
    public let hostClass: String
    public let storedHostClass: String
    public let reason: String       // ok | moved | unbound | no_model | not_set_up
    public let needsSetup: Bool
    public let grantedUTC: String?
}

public final class ConsentStore: ConsentReader, @unchecked Sendable {
    let storage: ConsentStorage
    let live: LiveModelHost
    private let lock = NSLock()

    public init(storage: ConsentStorage, live: LiveModelHost) { self.storage = storage; self.live = live }

    /// A read-only view to hand to model-facing code.
    public var reader: ConsentReader { self }

    /// (cats, host, granted_utc) exactly as stored, before the host check. Unreadable or missing: defaults, no host.
    public func stored() -> (cats: [String: Bool], host: String?, grantedUTC: String?) {
        var cats: [String: Bool] = [:]
        for (k, v) in ConsentCategories.defaults { cats[k] = v }
        guard let text = storage.read(), let raw = try? JSON.parse(text), raw.isObject else { return (cats, nil, nil) }
        var host: String? = nil
        var granted: String? = nil
        var src = raw
        if let c = raw["cats"], c.isObject {
            src = c
            if let h = raw["host"]?.string, !h.isEmpty { host = h }
            granted = raw["granted_utc"]?.string
        }
        for cat in ConsentCategories.all { if let b = src[cat]?.bool { cats[cat] = b } }
        return (cats, host, granted)
    }

    /// Effective consent. The ONE place the host binding is applied. `host` overrides the live host for read-only views.
    public func effective(forHost hostOverride: String??) -> [String: Bool] {
        let s = stored()
        var out = s.cats
        let cur: String? = hostOverride ?? live.current
        if s.host == nil || cur == nil || s.host != cur { for c in ConsentCategories.bound { out[c] = false } }
        return out
    }

    public func effective() -> [String: Bool] { effective(forHost: nil) }

    public func allowed(_ category: String) -> Bool { effective()[category] ?? false }

    public func adviceState() -> AdviceState {
        let cur = live.current
        let s = stored()
        let eff = effective()
        let wanted = ConsentCategories.bound.contains { s.cats[$0] ?? false }
        let reason: String
        if cur == nil {
            reason = (wanted || s.host != nil) ? "no_model" : "not_set_up"
        } else if s.host == nil {
            reason = wanted ? "unbound" : "not_set_up"
        } else if s.host != cur {
            reason = "moved"
        } else {
            reason = "ok"
        }
        return AdviceState(effective: eff, stored: s.cats, bound: s.host != nil, hostClass: live.currentClass ?? "none",
                           storedHostClass: LLMHost.hostClass(s.host), reason: reason,
                           needsSetup: wanted && ["moved", "unbound", "no_model"].contains(reason), grantedUTC: s.grantedUTC)
    }

    func write(_ cats: [String: Bool], _ host: String?, _ granted: String?) {
        let value = JSON.object([
            ("cats", .object(ConsentCategories.all.map { ($0, .bool(cats[$0] ?? false)) })),
            ("host", host.map { .string($0) } ?? .null),
            ("granted_utc", granted.map { .string($0) } ?? .null),
        ])
        storage.write(value.dumps(sortKeys: true))
    }

    /// `pa consent set`: deny anything; allow general, startup or finance. Allowing health/relationship throws.
    public func set(_ category: String, allow: Bool) throws {
        guard ConsentCategories.all.contains(category) else { throw ConsentError.unknownCategory(category) }
        if allow && ConsentCategories.bound.contains(category) { throw ConsentError.boundCategoryNeedsSetup(category) }
        lock.lock(); defer { lock.unlock() }
        var s = stored()
        s.cats[category] = allow
        write(s.cats, s.host, s.grantedUTC)
    }

    /// Advice setup: replace the stored value with the grant's categories bound to the grant's host.
    public func bind(_ grant: AdviceSetupGrant) {
        lock.lock(); defer { lock.unlock() }
        var cats: [String: Bool] = [:]
        for (k, v) in ConsentCategories.defaults { cats[k] = v }
        for (k, v) in grant.cats where ConsentCategories.all.contains(k) { cats[k] = v }
        write(cats, grant.hostID, grant.grantedUTC)
    }

    /// Deny every category except general and drop the host binding. Returns the categories now denied.
    @discardableResult
    public func revoke() -> [String] {
        lock.lock(); defer { lock.unlock() }
        var s = stored()
        let denied = ConsentCategories.all.filter { $0 != "general" }
        for c in denied { s.cats[c] = false }
        write(s.cats, nil, nil)
        return denied
    }
}

public enum ToolNamePolicy {
    static let forbidden = Rx("consent|advice", ci: true)
    public static func isForbidden(_ toolName: String) -> Bool { forbidden.search(toolName) != nil }
}
