import Foundation

public enum TextGuard {
    public struct Hit: Equatable, Sendable {
        /// "crisis" or "lint"
        public let kind: String
        /// crisis pattern family id (`Crisis.families`) or the lint rule family
        public let family: String
        /// crisis only: latin | devanagari | mixed | other ("other" for lint)
        public let script: String
        public init(kind: String, family: String, script: String = "other") { self.kind = kind; self.family = family; self.script = script }
    }

    /// The fixed crisis card for `region` (`AdviceCrisis.unsetRegion`: India AND US lines), as one spoken/shown text.
    public static func cardText(region: String) -> String { Crisis.card(region: region).body }

    /// A text that already IS the card (starts with the opening, ends with the offer to stay).
    public static func isCard(_ text: String) -> Bool {
        text.hasPrefix(Crisis.opening) && Py.rstrip(text).hasSuffix(Crisis.stayOffer)
    }

    /// The first text (then all of them joined, when there are several) that the crisis detector flags; the card itself counts.
    public static func crisisHit(_ texts: [String]) -> Hit? {
        let items = texts.filter { !Py.strip($0).isEmpty }
        let probes = items.count > 1 ? items + [items.joined(separator: " ")] : items
        for t in probes {
            if isCard(t) { return Hit(kind: "crisis", family: "unknown", script: "latin") }
            if Crisis.isCrisis(t) { return Hit(kind: "crisis", family: Crisis.family(t), script: Crisis.textScript(t)) }
        }
        return nil
    }

    public static func lintHit(_ text: String) -> Hit? {
        HealthGate.localOutputHit(text).map { Hit(kind: "lint", family: $0) }
    }

    /// Crisis over every raw text and the composed one first; then the lint over the composed text (or, without one, each raw text).
    public static func screen(_ texts: [String], composed: String? = nil) -> Hit? {
        let withComposed = (composed.map { !$0.isEmpty } ?? false) ? texts + [composed!] : texts
        if let h = crisisHit(withComposed) { return h }
        let lintOn = (composed.map { !$0.isEmpty } ?? false) ? [composed!] : texts
        for t in lintOn where !t.isEmpty {
            if let h = lintHit(t) { return h }
        }
        return nil
    }
}
