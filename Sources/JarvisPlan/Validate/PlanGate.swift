import Foundation
import CryptoKit
import JarvisCommands

/// How a valid plan is confirmed, and the words for it.
public enum PlanGate {
    public static let locked = "The screen is locked, so I will not do that now.", down = "I am locked down, so I will not change anything."
    public static let foreign = "Those are not only your own words, so I will not act on them.", hands = "That needs your hands."
    public static let hotkey = "That needs the hotkey held down while you say it.", unsure = "I cannot tell if it is safe to take a spoken yes right now. Please type it."
    public static let nameFirst = "It is noisy here. Please say my name first, and then all of it again."

    /// The riskiest step decides for all. Unknown counts as unsafe.
    public static func verdict(_ p: ValidPlan, _ c: CommandContext, inCall: Bool?) -> PlanVerdict { verdict(p.tier, c, inCall: inCall) }
    public static func verdict(_ tier: Tier, _ c: CommandContext, inCall: Bool?) -> PlanVerdict {
        let spoken = c.trigger != .typed
        guard tier != .H else { return .refuse(hands) }
        if c.tainted, tier > .R { return .refuse(foreign) }
        if spoken, c.locked == true { return .refuse(locked) }
        guard tier <= c.trigger.highestTier else { return .refuse(hotkey) }
        guard tier >= .A else { return .run }
        if c.killSwitch { return .refuse(down) }
        if spoken, c.locked != false || inCall != false { return .refuse(unsure) }
        if c.noisy, c.trigger == .followUp { return .refuse(nameFirst) }
        return tier == .A ? .confirm : .code
    }

    /// Ties a "yes" to exactly these steps, as they were looked up, and to the channel it was asked in.
    public static func digest(_ p: ValidPlan, channel: String) -> String {
        let parts = [channel] + p.steps.map { "\($0.tool)|\($0.tier.rawValue)|\($0.action)" }
        return SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static let ordinals = ["One", "Two", "Three", "Four", "Five"]
    /// Every step by name, then what was left out. The question itself comes after it (`question`).
    public static func readBack(_ p: ValidPlan) -> [String] {
        let one = p.steps.count == 1
        var out = [one ? "I would \(p.steps[0].words)." : "That is \(p.steps.count) things. " + zip(ordinals, p.steps).map { "\($0): \($1.words)." }.joined(separator: " ")]
        let fixed = p.steps.filter { $0.tier >= .L && !$0.undoable }
        if !fixed.isEmpty { out.append("This cannot be undone: " + fixed.map(\.words).joined(separator: "; ") + ".") }
        return out + leftOut(p)
    }
    public static func leftOut(_ p: ValidPlan) -> [String] {
        p.leftOut.isEmpty ? [] : ["Not part of this: " + p.leftOut.map { "\"\(PlanValidator.quoted($0))\"" }.joined(separator: ", ") + ". Please say that on its own."]
    }
    public static func question(_ p: ValidPlan) -> String { p.steps.count == 1 ? "Shall I do that" : p.steps.count == 2 ? "Shall I do both" : "Shall I do all \(p.steps.count)" }
}
