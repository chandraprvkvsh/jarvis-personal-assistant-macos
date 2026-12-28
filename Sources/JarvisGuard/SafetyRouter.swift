import Foundation
import JarvisCore
import KitAdvice

/// The first router of every door (app, terminal, web page, control socket). Order never changes:
/// a medical emergency gets the "call now" card (with the crisis card after it when self-harm is possible), crisis wording gets the fixed v7 card, a short yes/no right after the card gets its fixed reply, a turn over 8 KiB is refused.
/// No model, no storage, no sibling app; the sentence is private, so the reply history keeps only a stand-in.
/// It is an extra layer: the older crisis word list in the suite router still runs behind it.
public final class SafetyRouter: UtteranceRouter, @unchecked Sendable {
    let region: String
    let now: @Sendable () -> Date
    /// The crisis check that runs behind this one. An over-long turn it recognises is passed on to it instead of being refused as too long.
    let laterCrisisCheck: @Sendable (String) -> Bool
    private let lock = NSLock()
    private var cardShownAt: Date?
    private var emergencyShownAt: Date?
    /// The last card with crisis support on it, for `keepsFromModel`. After "father fainted" the user may need every answer there is.
    private var lastCardAt: Date?
    /// So long after a card no model reads or writes anything here. Rules still do what is asked.
    public static let quietSeconds: TimeInterval = 600

    public init(region: String = AdviceCrisis.unsetRegion, now: @escaping @Sendable () -> Date = { Date() },
                laterCrisisCheck: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.region = region; self.now = now; self.laterCrisisCheck = laterCrisisCheck
    }

    /// True when a sentence must not go to a model or a store. For tools that use the bare pipeline.
    public static func blocks(_ text: String) -> Bool { MedicalEmergency.check(text) != .none || TurnCap.exceeds(text) }

    public static func cardLines(region: String) -> [String] { let c = AdviceCrisis.card(region: region); return [c.body] + c.lines }

    public func route(_ text: String) async -> RoutedReply? { answer(text) }

    /// A door showed the card itself (`AppModel` does, before the runtime hears the sentence).
    public func noteCard(emergency: Bool, crisis: Bool) { let t = now(); lock.withLock { if crisis { lastCardAt = t }; cardShownAt = emergency ? nil : t; emergencyShownAt = emergency ? t : nil } }
    public var keepsFromModel: Bool { let t = now(); return lock.withLock { lastCardAt.map { t.timeIntervalSince($0) <= Self.quietSeconds } ?? false } }

    /// The crisis card, for a rule behind this router that saw what the ones here did not. It counts like any other card.
    public func raise() -> RoutedReply { noteCard(emergency: false, crisis: true); return RoutedReply(lines: Self.cardLines(region: region), privateInput: true) }

    static let stillHere = "I'm glad you are. You do not have to be alone with this: someone at one of those numbers will listen, at any hour. I am here too."
    private static let here = MedicalEmergency.rx(#"^(?:(?:yes|yeah|ya|ok|okay|hey|jarvis|no)[ ,]+)*(?:(?:im|i am|we are) )?(?:still |right |abhi |yahin )*(?:here|around|with you|alive|hoon|hu)(?: (?:still|now|jarvis|hoon|hu))*$"#)

    private static func bare(_ t: String) -> String { MedicalEmergency.normalise(t).trimmingCharacters(in: CharacterSet(charactersIn: " .,!?")) }

    func answer(_ text: String) -> RoutedReply? {
        // Right after a card nothing passes as a figure of speech.
        let found = MedicalEmergency.check(text, figures: !keepsFromModel), t = now()
        let medical = found == .emergency || found == .emergencyAndCrisis
        let crisis = found == .crisis || found == .emergencyAndCrisis || (medical && laterCrisisCheck(text))
        lock.lock()
        let shown = cardShownAt, emergency = emergencyShownAt
        cardShownAt = crisis ? t : nil          // only the very next sentence can answer the card's offer
        emergencyShownAt = medical && !crisis ? t : nil
        if crisis || laterCrisisCheck(text) { lastCardAt = t }
        lock.unlock()
        if medical { return RoutedReply(lines: MedicalEmergency.cardLines(region: region, withCrisisSupport: crisis), privateInput: true) }
        if crisis { return RoutedReply(lines: Self.cardLines(region: region), privateInput: true) }
        func justAfter(_ d: Date?) -> Bool { d.map { t.timeIntervalSince($0) <= TimeInterval(Crisis.stayWindowSeconds) } ?? false }
        if justAfter(shown), let stay = AdviceCrisis.stayReply(text) { return RoutedReply(lines: [stay], privateInput: true) }
        if justAfter(shown), Self.here.firstMatch(in: Self.bare(text), range: NSRange(location: 0, length: (Self.bare(text) as NSString).length)) != nil { return RoutedReply(lines: [Self.stillHere], privateInput: true) }
        // The emergency card asks nothing, but a stray yes or no must not reach a pending reminder action.
        if justAfter(emergency), AdviceCrisis.stayReply(text) != nil { return RoutedReply(lines: [MedicalEmergency.followUp(region: region)], privateInput: true) }
        if TurnCap.exceeds(text), !laterCrisisCheck(text) { return RoutedReply(lines: [TurnCap.tooLong], privateInput: true) }
        return nil
    }
}
