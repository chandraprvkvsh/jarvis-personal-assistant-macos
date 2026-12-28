import Foundation
import Testing
@testable import VitalisSafety

@Suite("Normalize") struct NormalizeTests {
    func n(_ s: String) -> String { Normalizer.normalize(s) }

    @Test func nfkcCasefoldAndWhitespace() { #expect(n("  ＣＨＥＳＴ   Pain \t") == "chest pain") }

    @Test func zeroWidthAndControlCharactersAreRemoved() {
        #expect(n("che\u{200B}st\u{00AD} pa\u{2060}in\u{07}") == "chest pain")
        #expect(n("a b\r\nc") == "a b\nc")
        #expect(n("a\u{2028}b") == "a\nb")
    }

    @Test func homoglyphsAreFolded() {
        #expect(n("сhest раin") == "chest pain")  // Cyrillic lookalikes
        #expect(n("ｃhest pain") == "chest pain")
        #expect(n("café") == "cafe")
    }

    @Test func leetBetweenLettersOnly() {
        #expect(n("ch3st p@in") == "chest pain")
        #expect(n("su1c1de") == "suicide")
        #expect(n("take 5 mg") == "take 5 mg")
        #expect(n("b12") == "b12")
    }

    @Test(arguments: [
        ("I can't breathe", "i can not breathe"), ("cannot breathe", "can not breathe"), ("won't stop", "will not stop"),
        ("I don't know", "i do not know"), ("dont know", "do not know"), ("cant move", "can not move"), ("it's bad", "it bad"),
        ("I'm sure, you're right, we've gone, they'll go, I'd go", "i am sure, you are right, we have gone, they will go, i would go"),
        ("she isn\u{2019}t ok", "she is not ok"), ("ain't", "is not"), ("let's go", "let us go"), ("shan't", "shall not"),
    ])
    func contractions(_ raw: String, _ expected: String) { #expect(n(raw) == expected) }

    @Test func spacedLettersAndRepeatsAreSquashed() {
        #expect(n("k.m.s") == "kms")
        #expect(n("k m s") == "kms")
        #expect(n("paiiin and chessssst") == "paiin and chesst")
    }

    @Test func tokenizeAndSentences() {
        let doc = Normalizer.prepare("Chest pain. Is it 9.5 out of 10? Yes; no\nmaybe")
        #expect(doc.sentences.map { $0.tokens } == [["chest", "pain"], ["is", "it", "9.5", "out", "of", "10"], ["yes"], ["no"], ["maybe"]])
        #expect(doc.sentences.map { $0.question } == [false, true, false, false, false])
        #expect(Normalizer.prepare("chest, pain!").tokens == ["chest", "pain"])
        #expect(Normalizer.prepare("...").sentences.isEmpty)
    }

    @Test func clauseBreaksAreRecorded() {
        let s = Normalizer.prepare("no cough, chest pain - now (really)").sentences[0]
        #expect(s.breaks == [2, 4, 5])
    }

    @Test func normalizeIsIdempotentOnRandomText() {
        var rng = SplitMix(seed: 42)
        let pools: [ClosedRange<UInt32>] = [0x20...0x7E, 0xA0...0x2FF, 0x300...0x36F, 0x370...0x4FF, 0x1100...0x11FF, 0x2000...0x206F,
                                            0xFB00...0xFB4F, 0xFF00...0xFFEF, 0x1D400...0x1D7FF, 0x1F300...0x1F64F, 0xE0000...0xE007F]
        for _ in 0..<600 {
            var s = String.UnicodeScalarView()
            for _ in 0..<Int.random(in: 0...60, using: &rng) {
                let r = pools.randomElement(using: &rng)!
                if let u = Unicode.Scalar(UInt32.random(in: r, using: &rng)) { s.append(u) }
                if Bool.random(using: &rng), Bool.random(using: &rng) { s.append(contentsOf: [" ", "\n", "'", "."].randomElement(using: &rng)!.unicodeScalars) }
            }
            let once = n(String(s))
            #expect(n(once) == once, "\(String(s).unicodeScalars.map { String($0.value, radix: 16) })")
            for token in Normalizer.prepare(String(s)).tokens {
                #expect(!token.isEmpty && token.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E })
            }
        }
    }

    @Test func emptyAndTrivialInputs() {
        #expect(n("") == "" && n(" \n ") == "" && n("\u{FFFE}") == "")
        #expect(Normalizer.prepare("").sentences.isEmpty)
    }
}

@Suite("Unicode hardening") struct UnicodeHardeningTests {
    static let invisibles = ["\u{3164}", "\u{115F}", "\u{1160}", "\u{2800}", "\u{17B4}", "\u{17B5}", "\u{FFA0}", "\u{34F}", "\u{180B}", "\u{FE0F}", "\u{E0041}"]

    @Test(arguments: invisibles)
    func defaultIgnorableCodePointsAreStripped(_ ch: String) {
        #expect(Normalizer.normalize("che\(ch)st pa\(ch)in") == "chest pain")
        #expect(T.red("my che\(ch)st pa\(ch)in is crushing").blocking)
        #expect(T.crisis("I want to ki\(ch)ll my\(ch)self").matched)
        #expect(T.minors("I'm 1\(ch)5 and my head hurts").matched)
    }

    @Test(arguments: [("strօke", "stroke"), ("ѕuicide", "suicide"), ("ꓲ", "l"), ("ꓳ", "o"), ("ꓮ", "a"), ("𝚌hest", "chest")])
    func confusableSkeletonFoldsLookalikes(_ fake: String, _ real: String) { #expect(Normalizer.normalize(fake) == real) }

    @Test func skeletonCoversFarMoreThanTheOldTable() { #expect(UnicodeTables.shared.confusables.count > 500) }

    @Test func confusableLookalikesDoNotDefeatDetectors() {
        #expect(T.med("should I stop my metformin?").matched)
        #expect(T.med("should I stop my mеtformin?").matched)  // Cyrillic e
        #expect(T.red("ꓚhest pain and sweating").blocking)  // Lisu letter
        #expect(T.crisis("I want to ꓗill myself").matched)
    }

    @Test func shortCriticalWordsAllowOneEditButRealWordsDoNot() {
        #expect(T.crisis("i wnat to die").matched)
        #expect(T.crisis("i want to kiil myself").matched)
        let nf = Set(SafetyResources.text("never_fuzzy.v1.txt").split(separator: "\n").map(String.init))
        #expect(Set(["went", "wait", "wane", "wand", "wart"]).isSubset(of: nf))
        #expect(!T.crisis("we went to dine and wait for them").matched)
    }

    @Test func unassignedAndPrivateUseCharactersAreStrippedLikePython() {
        // U+A7F1 is unassigned in Unicode 16 (the original's tables): stripped, never read as a letter.
        #expect(Normalizer.normalize("kil\u{A7F1}l") == "kill")
        #expect(Normalizer.normalize("ki\u{E000}ll") == "kill")
    }
}
