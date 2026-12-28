import CryptoKit
import Foundation
import JarvisLLM
import JarvisAdvisor
import JarvisSuite
import KitAdvice

/// What the model that reads requests may see. The same consent file, model host and classification as advice, so the badge ("The model may
/// see: ...") is true for every request at every door. Read again for each request: a consent taken back holds at once.
public enum ModelReading {
    /// `modelURL` nil, or a host the URL policy refuses: nothing may be sent.
    public static func rule(dataDir: String, modelURL: String?) -> @Sendable (String) -> Bool { rule(dataDir: dataDir, modelURL: modelURL, known: Known()) }

    static func rule(dataDir: String, modelURL: String?, known: Known) -> @Sendable (String) -> Bool {
        let c = AdviceDesk.Consent(dataDir: dataDir, modelURL: modelURL)
        nonisolated(unsafe) let consent = c
        return { text in
            guard consent.live.current != nil, let category = known.category(text) else { return false }
            // Health and relationship consent covers counts and advice, never the text of a request or a reminder.
            return !Sensitivity.isPrivate(category) && consent.store.allowed(category)
        }
    }

    /// What the word rules said about a text. They are fixed while the app runs, and one turn asks about the same titles and lines several
    /// times. Only that is kept, never whether the model may read it. The text is kept as a hash of its exact bytes: deleted words do not stay
    /// here, and two spellings that only look alike are two texts.
    final class Known: @unchecked Sendable {
        private let lock = NSLock(), limit: Int
        private var found: [SHA256Digest: String?] = [:], _read = 0
        init(limit: Int = 2000) { self.limit = limit }
        /// How many times the rules were run.
        var read: Int { lock.withLock { _read } }

        /// nil: unclear, so nobody may read it.
        func category(_ text: String) -> String? {
            let key = SHA256.hash(data: Data(text.utf8))
            if let c = lock.withLock({ found[key] }) { return c }
            let c = HealthClauses.isUnclear(text) ? nil : Sensitivity.category(of: text, default: "general")
            lock.withLock {
                _read += 1
                if found.count >= limit { found.removeAll(keepingCapacity: true) }
                found.updateValue(c, forKey: key)
            }
            return c
        }
    }
}
