import Foundation
import JarvisCore
import JarvisSuite
import JarvisGuard
import KitAdvice

/// Decides the consent category of a stored text when it is read. It can only make a category stricter, and it fails closed: a text the
/// rules cannot read (empty, very long, or not in Latin letters) is "unclassified", which is always denied to the model.
public enum Sensitivity {
    static let maxChars = 4000

    public static func category(of text: String, default base: String) -> String {
        if base == "health" || base == ConsentCategories.unclassified { return base }
        let t = FigureOfSpeech.plain(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= maxChars else { return ConsentCategories.unclassified }
        let sens = IntentClassifier.sensitivities(for: t), cue = PrivateCue.category(t)
        if cue == "health" || Crisis.isCrisis(t) || MedicalEmergency.check(t) != .none || HealthClauses.matches(t) || HealthGate.healthFlavoured(t) || sens.contains("health") || sens.contains("mental_health") { return "health" }
        if MemoryPolicy.holdsSecret(t) { return ConsentCategories.unclassified }      // a password, a code or a key: to no model and no web search
        if base == "relationship" { return base }
        if unreadable(t) { return ConsentCategories.unclassified }
        if cue == "relationship" || sens.contains("relationships") || IntentClassifier.domains(for: t).contains("family") { return "relationship" }
        return base
    }

    /// True for the categories whose text may never be shown to the model as it is.
    public static func isPrivate(_ category: String) -> Bool { !["general", "startup", "finance"].contains(category) }

    static func unreadable(_ t: String) -> Bool {
        if HealthGate.foreignReply(t) { return true }
        var letters = 0, latin = 0
        for u in t.unicodeScalars where u.properties.isAlphabetic {
            letters += 1
            if u.value < 0x250 || (0x1E00...0x1EFF).contains(u.value) { latin += 1 }
        }
        return letters > 0 && Double(letters - latin) / Double(letters) > 0.3
    }
}

enum FactID {
    /// A row id in the only shape `ContextPack` accepts as it is: lower-case hex without dashes.
    static func compact(_ id: String) -> String { id.replacingOccurrences(of: "-", with: "").lowercased() }
    /// The UUID behind "task:<32 hex>", or nil.
    static func uuid(_ factID: String) -> UUID? {
        let h = Array(factID.split(separator: ":").last ?? "")
        guard h.count == 32 else { return nil }
        return UUID(uuidString: [h[0..<8], h[8..<12], h[12..<16], h[16..<20], h[20..<32]].map { String($0) }.joined(separator: "-"))
    }
}

enum PlainText {
    /// One line: control and invisible characters gone, spaces collapsed, cut to `max`.
    static func line(_ s: String, max: Int = 200) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: out.append(" ")
            case .format: continue
            default: out.unicodeScalars.append(u)
            }
        }
        let flat = out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(flat.prefix(max))
    }
}
