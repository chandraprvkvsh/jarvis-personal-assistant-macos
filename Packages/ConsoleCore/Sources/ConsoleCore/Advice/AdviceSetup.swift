import Foundation

public enum ConsentCategory: String, CaseIterable, Codable, Sendable { case general, startup, health, relationship }

public enum GrantOrigin: Sendable { case setupSheet }   // deliberately one case: no `.voice`, no `.model`, no `.router`

public struct AdviceSetupForm: Equatable, Sendable {
    public var health = false            // default NO
    public var relationship = false      // default NO
    public var typedHost = ""
    public init() {}

    /// The host the user must type: the model URL's host, as shown on the sheet. Case-insensitive, surrounding spaces ignored,
    /// brackets of an IPv6 literal optional. Nothing else is accepted (no prefix match, no "yes").
    public static func hostMatches(typed: String, expected: String) -> Bool {
        func norm(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if t.hasPrefix("[") && t.hasSuffix("]") { t = String(t.dropFirst().dropLast()) }
            return t
        }
        let e = norm(expected)
        return !e.isEmpty && norm(typed) == e
    }

    public func canSubmit(expectedHost: String) -> Bool {
        // Turning both OFF never needs the typed host (revoking is always allowed and is the safe direction).
        if !health && !relationship { return true }
        return Self.hostMatches(typed: typedHost, expected: expectedHost)
    }
}

public struct AdviceGrant: Equatable, Sendable {
    public let categories: Set<ConsentCategory>
    public let host: String
    public let grantedAt: Date

    /// nil when the form is not valid for this host. `origin` exists so the call site states where the grant came from.
    public init?(form: AdviceSetupForm, expectedHost: String, origin: GrantOrigin, now: Date) {
        guard form.canSubmit(expectedHost: expectedHost) else { return nil }
        var c: Set<ConsentCategory> = [.general, .startup]
        if form.health { c.insert(.health) }
        if form.relationship { c.insert(.relationship) }
        categories = c; host = expectedHost.lowercased(); grantedAt = now
        _ = origin
    }

    /// Effective categories for the CURRENT model host: a grant made for another host gives general + startup only.
    public func effective(currentHost: String?) -> Set<ConsentCategory> {
        guard let currentHost, AdviceSetupForm.hostMatches(typed: currentHost, expected: host) else { return [.general, .startup] }
        return categories
    }
}

public protocol AdviceConsentStoring: AnyObject {
    func load() -> AdviceGrant?
    func save(_ grant: AdviceGrant) throws
    func revoke() throws
}

/// "Turn all private sharing off", and what the sheet may say about it. Never "not shared" when the stored choice could not be removed.
public struct AdviceSharingOff: Equatable, Sendable {
    public let isOff: Bool
    /// What the toggles show afterwards.
    public let form: AdviceSetupForm
    public let message: String

    public init(_ store: AdviceConsentStoring, currentHost: String) {
        do {
            try store.revoke()
            isOff = true; form = AdviceSetupForm(); message = "Health and relationship are not shared."
        } catch {
            isOff = false; form = AdviceSetupForm(stored: store.load(), currentHost: currentHost)
            message = "Could not turn sharing off. Health and relationship may still be shared with the model."
        }
    }

    public static func removeChoice(at url: URL) throws {
        do { try FileManager.default.removeItem(at: url) } catch let e as CocoaError where e.code == .fileNoSuchFile {}
    }
}

extension AdviceSetupForm {
    /// The toggles for a stored grant: on only where it holds for this model host.
    public init(stored: AdviceGrant?, currentHost: String) {
        self.init()
        guard let e = stored?.effective(currentHost: currentHost) else { return }
        health = e.contains(.health); relationship = e.contains(.relationship)
    }
}

/// The always-visible badge text ("a visible badge always shows what the model may see").
public enum AdviceBadge {
    public static func text(categories: Set<ConsentCategory>, hostClass: String?) -> String {
        let order: [ConsentCategory] = [.general, .startup, .health, .relationship]
        let names = order.filter(categories.contains).map(\.rawValue).joined(separator: ", ")
        return "Advice: \(names.isEmpty ? "none" : names) @ \(hostClass ?? "no model")"
    }
}
