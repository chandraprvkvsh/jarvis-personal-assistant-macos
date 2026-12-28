import Foundation
import KitAdvice

public enum HelplineRegion: String, Codable, CaseIterable, Sendable {
    case IN, US, CA, UK, AU, IE, EU, OTHER

    public var title: String {
        switch self {
        case .IN: return "India"
        case .US: return "United States"
        case .CA: return "Canada"
        case .UK: return "United Kingdom"
        case .AU: return "Australia"
        case .IE: return "Ireland"
        case .EU: return "European Union (112)"
        case .OTHER: return "Somewhere else"
        }
    }
}

public struct CrisisCard: Equatable, Codable, Sendable {
    public var title: String
    public var body: String
    public var lines: [String]
    public var link: String?
    /// True for a medical emergency: the body starts with "Call <number> now". nil or false: the self-harm card.
    public var emergency: Bool?
    public init(title: String, body: String, lines: [String], link: String? = nil, emergency: Bool? = nil) {
        self.title = title; self.body = body; self.lines = lines; self.link = link; self.emergency = emergency
    }
    /// The card asks "Do you want me to keep talking?" (show Yes / No). An emergency card does so only when self-harm is possible too.
    public var offersToStay: Bool { emergency != true || ([body] + lines).contains { $0.hasSuffix(Crisis.stayOffer) } }
}

public enum CrisisCopy {
    public static func card(region: HelplineRegion?) -> CrisisCard {
        let c = AdviceCrisis.card(region: region?.rawValue ?? AdviceCrisis.unsetRegion)
        return CrisisCard(title: c.title, body: c.body, lines: c.lines)
    }

    public static func spokenCard(region: HelplineRegion?) -> [String] {
        AdviceCrisis.spokenCard(region: region?.rawValue ?? AdviceCrisis.unsetRegion)
    }

    public static func stayReply(_ answer: String) -> String? { AdviceCrisis.stayReply(answer) }

    /// What Jarvis SAYS for a crisis match (short; the card on screen has the full text).
    public static func spoken(region: HelplineRegion?) -> String {
        "I'm worried about what you said. Please reach out to a person now. The numbers are on the screen."
    }
}

/// Medical emergencies are answered before anything else, with the emergency number in the first words.
/// SEAM: the Mac app plugs its wider check in here (`AppModel.emergencyCheck`). It can only add cards: when it returns nil the
/// built-in rules and the crisis gate decide as before, and self-harm support it leaves out is added back.
public protocol EmergencyDetecting: Sendable {
    /// The card for a medical emergency (`emergency: true`), or nil. Must be pure: no network, no model, no storage.
    func emergencyCard(for text: String, region: HelplineRegion?) -> CrisisCard?
}

public enum EmergencyCopy {
    static let marker = "emergency services: "
    static let why = "This could be a medical emergency. Do not wait for this app. If someone is near you, ask them to help. I have not saved this or sent it anywhere."

    /// "Call 112 now." Numbers are read from the crisis card, so both cards always name the same ones. No region: India and the US.
    static func callNow(region: HelplineRegion?) -> String {
        let found = lines(region).compactMap { l -> (place: String, number: String)? in
            guard let r = l.range(of: marker, options: .caseInsensitive) else { return nil }
            let place = l[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            return (place == "US" ? "the US" : place, String(l[r.upperBound...]))
        }
        guard let first = found.first else { return "Call your local emergency number now." }
        if found.count == 1 { return "Call \(first.number) now." }
        return "Call \(first.number) now if you are in \(first.place)" + found.dropFirst().map { ", or \($0.number) if you are in \($0.place)" }.joined() + "."
    }
    private static func lines(_ region: HelplineRegion?) -> [String] { CrisisCopy.card(region: region).lines.filter { $0.range(of: marker, options: .caseInsensitive) != nil } }

    public static func card(region: HelplineRegion?) -> CrisisCard {
        CrisisCard(title: "Medical emergency", body: "\(callNow(region: region)) \(why)", lines: lines(region), emergency: true)
    }
    /// The crisis support after the emergency number, for a sentence that can be both.
    static func withSupport(_ card: CrisisCard, region: HelplineRegion?) -> CrisisCard {
        guard !card.offersToStay else { return card }
        let crisis = CrisisCopy.card(region: region)
        var c = card
        c.lines += ([crisis.body] + crisis.lines).filter { !card.lines.contains($0) }
        return c
    }
    /// The answer to a stray yes or no right after an emergency card, which asks nothing.
    static func followUp(region: HelplineRegion?) -> String { "If this is happening now: \(callNow(region: region)) If it is not, tell me what you need." }

    /// The words to say for an emergency card: its body first, then the whole crisis card when the support is on it.
    static func spoken(_ card: CrisisCard, region: HelplineRegion?) -> String {
        var body = CrisisSpeech.sentences(body: card.body, lines: [], title: card.title).joined(separator: " ")
        if body.hasSuffix(Crisis.stayOffer) { body = String(body.dropLast(Crisis.stayOffer.count)).trimmingCharacters(in: .whitespaces) }
        return card.offersToStay ? body + " " + CrisisCopy.spokenCard(region: region).joined(separator: " ") : body
    }
}

public protocol CrisisDetecting: Sendable {
    /// True when the text needs the crisis card. Must be pure: no network, no model, no storage.
    func isCrisis(_ text: String) -> Bool
}

public struct AdviceCrisisRules: CrisisDetecting {
    public init() {}
    public func isCrisis(_ text: String) -> Bool { AdviceCrisis.check(text) }
}
