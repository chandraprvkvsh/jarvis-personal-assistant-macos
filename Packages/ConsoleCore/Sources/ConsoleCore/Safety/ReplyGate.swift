import Foundation
import KitAdvice

public enum ReplyGate {
    static let copy: HealthCopy? = try? HealthCopy.bundled()
    /// Used only if the bundled copy cannot be loaded (hash mismatch): still a fixed, safe line.
    static let fallbackRefusal = "I can't give dosing or medication-change advice. Please check with a doctor or pharmacist."
    static let fallbackUnavailable = "I can't check health advice right now, so I won't answer that part. Please ask a doctor or pharmacist."

    public static var lintRefusal: String { copy?.fixedText("lint_refusal") ?? fallbackRefusal }
    public static var unavailableLine: String { copy?.unavailableLine ?? fallbackUnavailable }

    /// Steps 1-2 (synchronous, no network): the text to show, and whether it still needs Vitalis (step 3).
    public static func local(_ answer: String, serverGated: Bool) -> (text: String, needsVitalis: Bool) {
        if answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return (answer, false) }
        var text = answer
        if text.unicodeScalars.count > HealthStream.replyHardCap {
            text = String(String.UnicodeScalarView(text.unicodeScalars.prefix(HealthStream.replyHardCap))) + "\n" + HealthStream.truncationLine
        }
        if HealthGate.localOutputHit(text) != nil { return (lintRefusal, false) }
        return (text, !serverGated && HealthGate.replyFlavoured(text))
    }

    /// The text to show (and speak) instead of `answer`; `answer` itself (possibly cut) when it passes.
    public static func gate(_ answer: String, serverGated: Bool, vitalis: VitalisSafetyChecking? = nil) async -> String {
        let (text, needsVitalis) = local(answer, serverGated: serverGated)
        if !needsVitalis { return text }
        guard let copy else { return fallbackUnavailable }
        switch await HealthGate(copy: copy, client: vitalis).checkOutput(text) {
        case .allowed: return text
        case .blocked(_, _, _, let fixed, _): return fixed
        case .unavailable(_, let fixed): return fixed
        }
    }
}
