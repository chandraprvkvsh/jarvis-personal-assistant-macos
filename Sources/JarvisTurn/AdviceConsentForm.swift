import Foundation
import KitAdvice

/// The rules of the consent setup, shared by the app's sheet and `jarvisctl advice setup`. Only those two may call `save`: the host has to
/// come from a keyboard. Never call it for the voice path, the control socket or a model.
public enum AdviceConsentForm {
    public enum Outcome: Equatable, Sendable { case saved, noModel, wrongHost, notSaved }

    public static let about: [String: String] = [
        "health": "health: how many items wait in Vitalis and how many health notes you have (counts only, never the text)",
        "relationship": "relationships: notes and memories about people close to you",
        "startup": "startup: deals and deadlines", "finance": "finance: spending totals", "general": "general: reminders, notes and memories"]

    /// Allowing one of these needs the typed host.
    public static func needsHost(_ choice: [String: Bool]) -> Bool { ConsentCategories.bound.contains { choice[$0] ?? false } }

    public static func save(_ choice: [String: Bool], typedHost: String, modelURL: String?, to c: AdviceDesk.Consent) -> Outcome {
        if needsHost(choice) {
            guard let modelURL, AdviceSetup.confirmWord(forModelURL: modelURL) != nil else { return .noModel }
            guard let grant = try? AdviceSetup.grant(categories: choice, modelURL: modelURL, typed: TypedHostConfirmation(keyboardText: typedHost)) else { return .wrongHost }
            c.store.bind(grant)
        } else {
            for cat in ConsentCategories.all { try? c.store.set(cat, allow: choice[cat] ?? false) }
        }
        return c.file.lastWriteFailed ? .notSaved : .saved
    }

    /// Always on screen: what the model may see, and where it runs.
    public static func badge(_ c: AdviceDesk.Consent) -> String {
        guard c.live.current != nil else { return "Advice: rules only, no model" }
        let s = c.store.adviceState(), seen = ConsentCategories.all.filter { s.effective[$0] ?? false }
        return "The model may see: \(seen.isEmpty ? "nothing" : seen.joined(separator: ", ")) (\(LLMHost.classLabel[s.hostClass] ?? s.hostClass))"
    }
}
