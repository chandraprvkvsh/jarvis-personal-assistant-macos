import Foundation
import VitalisSafety

public struct SafetyAdapter: SafetyChecking {
    let region: @Sendable () -> String?
    /// `region` nil gives neutral wording ("your local emergency number") and no helplines.
    public init(region: String? = nil) { self.region = { region } }
    /// The region is asked for every text, so a change of the setting counts at once.
    public init(region: @escaping @Sendable () -> String?) { self.region = region }

    public func check(_ text: String) -> SafetyOutcome {
        let v = SafetyGate.evaluate(text, region: region())
        return SafetyOutcome(crisis: v.crisis, holdCapture: v.holdCapture || v.crisis,
                             llmAllowed: v.llmAllowed && !v.injection, messages: v.fixedMessages)
    }
    public func isCleanModelText(_ text: String) -> Bool { OutputLint.isClean(text) }
}
