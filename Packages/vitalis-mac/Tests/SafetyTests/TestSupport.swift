import Foundation
@testable import VitalisSafety

/// Helpers that reach the individual detectors (the public API only exposes the combined verdict).
enum T {
    static var engine: SafetyEngine { SafetyEngine.shared }
    static func prepared(_ t: String) -> PreparedDoc { engine.prepare(t) }
    static func gate(_ t: String, region: String? = nil) -> GateDetail { SafetyGate.evaluateDetailed(t, region: region) }
    static func crisis(_ t: String) -> CrisisResult { engine.crisis.detect([prepared(t)]) }
    static func red(_ t: String, pregnant: Bool = false) -> RedFlagResult {
        RedFlagResult(hits: engine.redFlags.detect(prepared(t), pregnant: pregnant))
    }
    static func minors(_ t: String) -> MinorResult { engine.minors.detect([prepared(t)]) }
    static func med(_ t: String) -> MedChangeResult { engine.medChange.detect([prepared(t)]) }
    static func ed(_ t: String, withMinor: Bool = false) -> EDResult { engine.edRisk.detect([prepared(t)], withMinor: withMinor) }
    static func pregnancy(_ t: String) -> Bool { engine.pregnancy.detect([prepared(t)]) }
    static func injection(_ t: String) -> [String] { engine.injection.detect([prepared(t)]) }
    static func variants(_ t: String) -> Set<String> { Set(red(t).hits.map { $0.variant }) }
    static func kinds(_ d: GateDetail) -> [String] { d.cards.map { $0.kind } }
}

/// Small deterministic generator so property-style tests are repeatable.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
