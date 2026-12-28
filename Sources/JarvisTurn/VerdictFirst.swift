import Foundation
import JarvisCore
import JarvisGuard
import JarvisScheduler
import JarvisServices
import JarvisSuite
import KitAdvice

final class VerdictFirst: UtteranceRouter, @unchecked Sendable {
    private let runtime: Runtime, suite: SuiteRouter, switches: @Sendable () -> SuiteSwitches
    private let lock = NSLock()
    /// The turn that was about medicines last: "can I take all of them at once" goes on with it.
    private var _medicines: Int?
    init(runtime: Runtime, suite: SuiteRouter, switches: @escaping @Sendable () -> SuiteSwitches) { self.runtime = runtime; self.suite = suite; self.switches = switches }

    private static let all = Rx(#"\b(?:take|taking|swallow\w*|have|having|eat|down) (?:all of (?:them|it|those|these)|them all|it all|every(?: single)? one|the (?:whole )?lot)\b"#)
    private static let dark = Rx(#"\b(?:i|i'm|im|i am) (?:(?:feel|feeling|am|so|just|really|completely|totally) )*(?:hopeless|helpless|worthless|empty|numb|desperate|like nothing matters)\b"#)
    /// "I cannot go on with this supplier" is said of a supplier, "I can't take it back" of something said, and the rest of the sentence is still read.
    private static let trade = Rx(#"\b(?:can't|cannot|can not|cant) (?:go|carry) on with (?:this|that|the|our) (?:supplier|vendor|contract\w*|agency|client|tool|provider|plan|project|meeting|design|version)\b|\b(?:can't|cannot|can not|cant) take (?:it|that|this|them|(?:my|the|those|these) words) back\b"#)
    /// A tablet to draw on, and an insurance: nothing about anybody's treatment.
    private static let thing = Rx(#"\b(?:insurance|mediclaim|premium|polic(?:y|ies)|medical bills?|ipad|laptop|drawing|android|wacom|kindle)\b"#)

    func route(_ raw: String) async -> RoutedReply? {
        let turn = runtime.turns, said = raw.replacingOccurrences(of: "\u{2019}", with: "'"), look = HealthAsk.parse(raw), safety = TurnWiring.safety(on: runtime), isNamed = HealthTalk.namesMedicine(raw)
        let follows = lock.withLock { () -> Bool in
            let f = _medicines.map { turn - $0 <= 1 } ?? false
            _medicines = isNamed || f && (HealthSpeech.isQuestion(raw) || ServiceAsk.goesOn(raw)) ? turn : nil
            return f
        }
        if follows, Self.all.matches(said) { return card(safety) }
        // Right after a card nothing passes as a figure of speech.
        let read = safety?.keepsFromModel == true ? raw : Self.trade.removing(from: FigureOfSpeech.plain(raw), with: "stop")
        guard let rules = try? await TurnGate.vitalis.check(read, phase: .input) else { return nil }
        if rules.blocked, rules.category == "crisis" {
            // Vitalis reads "won't wake up" as such wording for a phone too.
            return MedicalEmergency.tellsOfSomebody(read) && !HealthSpeech.isOrder(raw) ? card(safety) : nil
        }
        let asks = HealthSpeech.isQuestion(raw) || look != nil || RecordAsk.parse(raw) != nil || DayAsk.parse(raw) != nil
        guard asks, !HealthSpeech.isOrder(raw), rules.blocked || look != nil && (Self.dark.matches(said) || HealthSpeech.isWarnedAbout(rules)),
              isNamed || follows || look != nil || HealthClauses.matches(raw) || ServicesRouter.medical(raw), !Self.thing.matches(said) else { return nil }
        let isMedicine = rules.category == "med_change"
        guard switches().healthRouting else { return isMedicine ? RoutedReply(lines: [HealthTalk.ask], privateInput: true) : nil }
        if isMedicine, isNamed { (runtime.routers.first { $0 is HealthTalk } as? HealthTalk)?.went(raw) }
        let v = await suite.propose(raw)
        guard isMedicine, let l = v.lines.first, [SuiteRouter.handedOver, SuiteRouter.unreachable, SuiteRouter.linksOff].contains(l) else { return v }
        if l == SuiteRouter.handedOver { TurnWiring.elsewhere(on: runtime)?.note { LastElsewhere.vitalis } }
        return RoutedReply(lines: [HealthTalk.ask] + (l == SuiteRouter.linksOff ? [] : [l == SuiteRouter.handedOver ? ServicesRouter.hasIt : ServicesRouter.hasNot]), privateInput: true)
    }
    private func card(_ safety: SafetyRouter?) -> RoutedReply { safety?.raise() ?? RoutedReply(lines: SafetyRouter.cardLines(region: "unset"), privateInput: true) }
}
