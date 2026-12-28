import Foundation
import JarvisAdvisor
import JarvisWeb

/// `JarvisWeb` cannot import the word lists itself (it has no dependencies on purpose), so every web desk of the app is made here.
public enum WebRules {
    /// The same classification that keeps private text from the model: health, relationship, crisis, and anything the rules cannot read.
    public static func queryGuard() -> QueryGuard {
        QueryGuard(isSensitive: { Sensitivity.isPrivate(Sensitivity.category(of: $0, default: "general")) })
    }
    public static func desk(options: WebOptions, stored: @escaping @Sendable () async -> StoredWords?, think: ResearchThinker? = nil, onProgress: @escaping @Sendable (String) async -> Void = { _ in }, onFinding: @escaping @Sendable (WebFinding) async -> Void) -> WebDesk {
        WebDesk(options: options, rules: queryGuard(), stored: stored, think: think, onProgress: onProgress, onFinding: onFinding)
    }
}
