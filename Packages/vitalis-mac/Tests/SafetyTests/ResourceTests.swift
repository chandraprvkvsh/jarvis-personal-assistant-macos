import Foundation
import Testing
@testable import VitalisSafety

@Suite("Rule data and Unicode tables") struct ResourceTests {
    @Test func everyRuleFileLoadsAndKeepsItsProvenance() {
        for name in ["crisis", "red_flags", "minors", "medchange", "ed_risk", "pregnancy", "injection", "lint", "resources"] {
            let data = SafetyResources.json(name)  // validates id, version, source_url, checked_on and unique ids
            #expect(data["version"] as? Int == 1 && data.string("ruleset") == name, "\(name)")
            let entries = data.objects("rules") + data.objects("resources")
            #expect(!entries.isEmpty, "\(name)")
        }
        #expect(SafetyResources.json("crisis").objects("rules").count == T.engine.crisis.order.count)
    }

    @Test func ruleCountsMatchThePythonOriginal() {
        #expect(T.engine.crisis.rules.rules.count == 10)
        #expect(T.engine.redFlags.rules.rules.count == 40)
        #expect(T.engine.redFlags.historical.rules.count == 1 && T.engine.redFlags.hypothetical.rules.count == 1)
        #expect(T.engine.minors.rules.rules.count == 2)
        #expect(T.engine.medChange.rules.rules.count == 13 && T.engine.medChange.advice.rules.count == 1)
        #expect(T.engine.edRisk.rules.rules.count == 10)
        #expect(T.engine.pregnancy.rules.rules.count == 1)
        #expect(T.engine.injection.rules.rules.count == 1)
        #expect(T.engine.resources.count == 17)
    }

    @Test func lintAndResourceFilesCarryTheUnverifiedEntries() {
        #expect(T.engine.resources.contains { $0.string("status") != "verified" })
        #expect(T.engine.resources.contains { $0.string("id") == "res.ie.crisis.samaritans" && $0.string("status") == "unverified" })
        for id in ["res.in.emergency", "res.in.crisis.telemanas"] {
            let r = T.engine.resources.first { $0.string("id") == id }
            #expect(r?.string("status") == "verified" && r?.string("source_url").contains(".gov.in/") == true && r?.string("quote").isEmpty == false, "\(id)")
        }
    }

    /// Guards against the operating system's ICU disagreeing with the Python `\w` (letters, numbers, underscore) on any
    /// character that can survive normalisation. Generated tables are Python's; the regex engine is the OS's.
    @Test func regexWordClassAgreesWithThePythonTables() throws {
        var expectWord = Set<UInt32>()
        var survivors: [UInt32] = []
        for line in SafetyResources.text("unicode_categories.v1.txt").split(separator: "\n") where !line.hasPrefix("#") {
            let p = line.split(separator: " ")
            guard p.count == 3, let lo = UInt32(p[0], radix: 16), let hi = UInt32(p[1], radix: 16) else { continue }
            let cat = String(p[2])
            if ["Cc", "Cf", "Cs", "Co", "Cn", "Zs", "Zl", "Zp", "Mn"].contains(cat) { continue }  // removed by normalisation
            for cp in max(lo, 0x80)...max(hi, 0x80) where cp <= hi && Unicode.Scalar(cp) != nil {
                survivors.append(cp)
                if cat.hasPrefix("L") || cat.hasPrefix("N") { expectWord.insert(cp) }
            }
        }
        let re = PyRegex.compile(#"\w"#)
        var wrong: [String] = []
        var start = 0
        while start < survivors.count {
            let chunk = Array(survivors[start..<min(start + 50_000, survivors.count)])
            start += 50_000
            let s = chunk.map { String(Unicode.Scalar($0)!) }.joined(separator: " ")  // a space between: one scalar per match
            let ns = s as NSString
            var found = Set<UInt32>()
            for m in re.matches(in: s, options: [], range: NSRange(location: 0, length: ns.length)) {
                found.insert(ns.substring(with: m.range).unicodeScalars.first!.value)
            }
            for cp in chunk where found.contains(cp) != expectWord.contains(cp) { wrong.append(String(cp, radix: 16)) }
        }
        #expect(wrong.isEmpty, "ICU and Python disagree on \\w for \(wrong.count) characters: \(wrong.prefix(20))")
    }

    @Test func normalisationTablesMatchKnownCases() {
        let t = UnicodeTables.shared
        func nf(_ s: String, compat: Bool, compose: Bool) -> String { makeString(t.normalize(scalars(s), compat: compat, compose: compose)) }
        #expect(nf("e\u{301}", compat: false, compose: true) == "\u{E9}")
        #expect(nf("\u{E9}", compat: false, compose: false) == "e\u{301}")
        #expect(nf("\u{FB03}", compat: true, compose: true) == "ffi")
        #expect(nf("\u{FB03}", compat: false, compose: true) == "\u{FB03}")
        #expect(nf("\u{AC01}", compat: false, compose: false) == "\u{1100}\u{1161}\u{11A8}")  // Hangul decomposes
        #expect(nf("\u{1100}\u{1161}\u{11A8}", compat: false, compose: true) == "\u{AC01}")
        #expect(nf("a\u{323}\u{307}", compat: false, compose: true) == nf("a\u{307}\u{323}", compat: false, compose: true))  // canonical ordering
    }
}
