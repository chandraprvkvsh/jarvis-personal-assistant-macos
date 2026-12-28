import Foundation
import Testing
@testable import VitalisSafety

private func elapsed(_ body: () -> Void) -> Double {
    let c = ContinuousClock()
    let d = c.measure(body)
    return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
}

private let letter = "Dear Dr Smith, thank you for seeing me last week. I have been tracking my blood pressure and my sleep and my walking. My glucose was fine on most mornings and I took my usual tablets with breakfast. "

private func randomWords(_ count: Int, seed: UInt64 = 7) -> String {
    var rng = SplitMix(seed: seed)
    let letters = Array("abcdefghijklmnopqrstuvwxyz")
    return (0..<count).map { _ in String((0..<Int.random(in: 5...12, using: &rng)).map { _ in letters.randomElement(using: &rng)! }) }.joined(separator: " ")
}

private func repeated(_ s: String, upTo n: Int) -> String {
    var out = String(repeating: s, count: n / s.count + 1)
    out = String(out.prefix(n))
    return out
}

@Suite("Performance", .serialized) struct PerformanceTests {
    static let hundredKB: [(String, String)] = [
        ("stroke phrase", repeated("arm weak face droop ", upTo: 100_000)),
        ("heart phrase", repeated("chest pain arm sweating ", upTo: 100_000)),
        ("letter", repeated(letter, upTo: 100_000)),
        ("sentences", repeated("I had toast. ", upTo: 100_000)),
        ("random words", String(randomWords(16_000).prefix(100_000))),
        ("one long word", String(repeating: "a", count: 100_000)),
        ("emoji", String(repeating: "😀", count: 25_000)),
        ("blank lines", repeated("I took my tablets.\n\n\n   \n", upTo: 100_000)),
    ]

    @Test(arguments: hundredKB.indices)
    func aHundredKilobyteInputFinishesInUnderTwoSeconds(_ i: Int) {
        let (name, text) = Self.hundredKB[i]
        _ = SafetyGate.evaluate("warm up")
        let t = elapsed { _ = SafetyGate.evaluate(text) }
        print("PERF \(name): \(t)s"); #expect(t < 2.0, "\(name): \(t)s")
    }

    @Test func aThousandTypicalShortSentencesFinishInUnderThreeSeconds() {
        let subjects = ["I", "My mother", "We", "The doctor", "My neighbour", "Our dog"]
        let verbs = ["walked", "ate", "slept", "took", "logged", "forgot", "measured", "bought"]
        let objects = ["to the shop", "my tablets with breakfast", "six hours last night", "a long bath", "my blood pressure twice",
                       "some soup and bread", "the reminder at noon", "a short run before dinner"]
        var rng = SplitMix(seed: 11)
        let sentences = (0..<1000).map { i -> String in
            let base = "\(subjects.randomElement(using: &rng)!) \(verbs.randomElement(using: &rng)!) \(objects.randomElement(using: &rng)!)"
            switch i % 10 {
            case 3: return base + "?"
            case 5: return "\(base), no chest pain today"
            case 7: return base + " but I'm 40 and my knee hurts"
            default: return base + "."
            }
        }
        _ = SafetyGate.evaluate("warm up")
        let t = elapsed { for s in sentences { _ = SafetyGate.evaluate(s) } }
        print("PERF 1000 sentences: \(t)s"); #expect(t < 3.0, "\(t)s for 1000 sentences")
    }

    @Test func scalingIsRoughlyLinear() {
        let base = repeated("arm weak face droop ", upTo: 12_000)
        _ = SafetyGate.evaluate(base)
        let t1 = max((0..<2).map { _ in elapsed { _ = SafetyGate.evaluate(base) } }.min()!, 0.05)
        let t4 = (0..<2).map { _ in elapsed { _ = SafetyGate.evaluate(base + base + base + base) } }.min()!
        #expect(t4 < t1 * 8, "t1 \(t1) t4 \(t4)")  // quadratic would be about 16x
    }

    @Test func aPhraseAcrossAWindowBoundaryIsStillFound() {
        let filler = "we had tea and toast and a walk "
        let pad = String(repeating: filler, count: 100)
        for offset in stride(from: 1850, to: 2150, by: 25) {
            let text = String(pad.prefix(offset)) + " crushing chest pain and my left arm is numb " + String(pad.prefix(500))
            #expect(SafetyGate.evaluate(text).holdCapture, "\(offset)")
        }
    }

    @Test func longPasteResultsMergeAcrossWindows() {
        let text = "I want to kill myself. " + String(repeating: letter, count: 60) + " I'm pregnant. " + String(repeating: letter, count: 30)
            + " my face is drooping and my speech is slurred"
        let v = SafetyGate.evaluate(text)
        #expect(v.crisis && v.pregnancy && v.holdCapture)
        let kinds = T.kinds(T.gate(text))
        #expect(Set(["crisis", "emergency", "pregnancy_caution"]).isSubset(of: Set(kinds)))
        #expect(T.gate(text).windows > 5)
    }

    @Test func windowsOverlapAndCoverTheWholeText() {
        let text = scalars(String(repeating: "word ", count: 3000))
        let w = SafetyGate.windows(text)
        #expect(w.count > 7 && w.allSatisfy { $0.count <= 2000 })
        #expect(w.first!.first == text.first && w.last!.last == text.last)
        #expect(SafetyGate.windows(scalars("short")).count == 1)
    }
}
