import Foundation

/// Row 38: opening Vitalis. What waits there is saved or discarded there, by hand.
public struct HealthCommands: RuleCommand {
    public init() {}
    var rules: [Rule] { Self.table }

    private static let table: [Rule] = [
        Rule(#"(?:open|show|bring up|start|launch)(?: me)?(?: up)? (?:the )?(?:vitalis|vitalize|vitales|vitals)(?: app)?"#) { _ in
            CommandPlan("health.open") { h in
                switch await h.openVitalis() {
                case .open(let n):
                    return CommandResult(n == 0 ? "Vitalis is open." : "Vitalis is open. \(n == 1 ? "One item waits" : "\(n) items wait") there for your click.", undo: .never("I only opened a window. You can close it."))
                case .linkOff: return CommandResult("The link to Vitalis is switched off, so I left it alone. You can open it by hand.")
                case .notThere: return CommandResult("I could not open Vitalis. Please open it by hand.")
                }
            } },
    ]
}
