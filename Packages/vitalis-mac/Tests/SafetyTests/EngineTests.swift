import Foundation
import Testing
@testable import VitalisSafety

private struct Compiled {
    let registry = SlotRegistry()
    let pattern: Pattern
    init(_ spec: Any, lists: [String: [String]] = [:]) {
        pattern = Rule.compilePattern(spec, lists, registry)
        registry.freeze()
    }
    func find(_ text: String) -> [Span] {
        pattern.find(SentenceIndex(tokens: text.split(separator: " ").map(String.init), registry: registry))
    }
}

private func spans(_ s: [Span]) -> [[Int]] { s.map { [$0.start, $0.end] } }

@Suite("Pattern engine") struct EngineTests {
    @Test func orderedPatternRespectsGapAndOrder() {
        let p = Compiled(["seq": "elephant on|sitting chest", "gap": 2])
        #expect(spans(p.find("an elephant on my chest")) == [[1, 5]])
        #expect(p.find("chest elephant on").isEmpty)
        #expect(p.find("elephant on a very big heavy chest").isEmpty)  // four tokens skipped: over the gap
        #expect(spans(Compiled("a b").find("a b a x x b")) == [[0, 2], [2, 6]])
    }

    @Test func unorderedPatternNeedsDistinctTokensInsideTheWindow() {
        let p = Compiled(["all": ["face", "droop*"], "window": 3])
        #expect(spans(p.find("droopy face")) == [[0, 2]])
        #expect(p.find("face a b droopy").isEmpty)
        let same = Compiled(["all": ["pain", "pain|ache"], "window": 4])
        #expect(same.find("pain").isEmpty)  // one token cannot fill two slots
        #expect(spans(same.find("pain ache")) == [[0, 2]])
        #expect(Compiled(["all": ["x", "y"]]).find("x z").isEmpty)
    }

    @Test func prefixExactAndListExpansion() {
        let p = Compiled(["all": ["@meds", "now"], "window": 2], lists: ["meds": ["pill", "statin*"]])
        #expect(spans(p.find("pill now")) == [[0, 2]])
        #expect(spans(p.find("statins now")) == [[0, 2]])
        #expect(p.find("pills now").isEmpty)
    }

    private func matches(_ spec: String, _ token: String) -> Bool {
        let r = SlotRegistry()
        let slot = r.slot(spec, lists: [:])
        r.freeze()
        return r.infos(for: [token])[0].has(slot)
    }

    @Test func fuzzyMatchingDistanceAndFirstLetter() {
        let spec = "pressure|breathe|slurred|attack"
        #expect(matches(spec, "presure"))  // 1 deletion
        #expect(matches(spec, "brethe"))
        #expect(matches(spec, "slured"))
        #expect(matches(spec, "atack"))
        #expect(!matches(spec, "pressurizes"))  // too far
        #expect(!matches(spec, "ressure"))  // first letter differs
        #expect(!matches(spec, "brea"))  // short tokens are exact-only
        #expect(matches("pain", "pian"))  // the short critical words allow one edit
        #expect(!matches("jaws", "jaes"))  // other 4-letter words stay exact-only
        #expect(!matches("pain", "pxxn"))  // but only one edit
        #expect(matches("anaphylaxis", "anaphylaxsis"))  // 2 edits allowed for 9+ letters
        #expect(!matches("anaphylaxis", "anaphylaxxxxs"))
    }

    @Test func neverFuzzyWordsDoNotMatchFuzzily() {
        #expect(SafetyResources.text("never_fuzzy.v1.txt").split(separator: "\n").contains("heard"))
        #expect(!matches("heart", "heard"))
        #expect(matches("heart", "heart"))
    }

    @Test func ruleExclusionsVetoOverlappingHitsOnly() {
        let r = SlotRegistry()
        let rule = Rule(entry: ["id": "r", "version": 1, "source_url": "x", "patterns": ["stroke"], "exclude": ["stroke of"]], lists: [:], registry: r)
        r.freeze()
        func find(_ t: String) -> [[Int]] { spans(rule.find(SentenceIndex(tokens: t.split(separator: " ").map(String.init), registry: r))) }
        #expect(find("a stroke of luck").isEmpty)
        #expect(find("a stroke of luck and a stroke") == [[6, 7]])
        #expect(find("stroke") == [[0, 1]])
    }

    @Test func manyCandidatesDoNotHideALateMatch() {
        let p = Compiled(["all": ["a", "b", "c"], "window": 3])
        #expect(spans(p.find(String(repeating: "a ", count: 500) + "b c")) == [[499, 502]])
        #expect(p.find(String(repeating: "a ", count: 500)).isEmpty)
    }

    @Test func slotCacheIsBounded() {
        for i in 0..<3000 { _ = SafetyGate.evaluate("my pxn\(i) and chxst\(i) abcdefgh\(i)") }
        #expect(SafetyEngine.shared.registry.cacheSize <= SlotRegistry.cacheMax + 100)
    }

    @Test func editDistanceMatchesDamerauLevenshtein() {
        func d(_ a: String, _ b: String) -> Int { EditDistance.distance(Array(a.utf8), Array(b.utf8)) }
        #expect(d("ca", "abc") == 2)  // unrestricted: a restricted (OSA) distance would say 3
        #expect(d("ab", "ba") == 1 && d("kitten", "sitting") == 3 && d("", "abc") == 3 && d("abc", "") == 3 && d("abc", "abc") == 0)
        #expect(d("abcd", "badc") == 2)
        for (a, b) in [("pressure", "presure"), ("heart", "hearts"), ("stroke", "strkoe"), ("anaphylaxis", "anaphylaxsis"), ("pain", "pian"), ("abc", "xyz")] {
            #expect(EditDistance.within(Array(a.utf8), Array(b.utf8), 1) == (d(a, b) <= 1), "\(a) \(b)")
            #expect(EditDistance.within(Array(a.utf8), Array(b.utf8), 2) == (d(a, b) <= 2), "\(a) \(b)")
        }
    }
}
