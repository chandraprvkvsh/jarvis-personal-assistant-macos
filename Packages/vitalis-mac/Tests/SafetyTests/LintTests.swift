import Foundation
import Testing
@testable import VitalisSafety

@Suite("Output lint") struct LintTests {
    static func kind(_ s: String) -> OutputLint.Kind { OutputLint.Kind(rawValue: s)! }

    @Test func atLeastFiftyStrings() { #expect(PhraseSets.lintCases.count >= 50) }

    @Test(arguments: PhraseSets.lintCases.indices)
    func phraseCase(_ i: Int) {
        let c = PhraseSets.lintCases[i]
        let hits = OutputLint.lint(c.text, kind: Self.kind(c.kind))
        #expect(!hits.isEmpty == c.expectHit, "\(c.text) -> \(hits)")
    }

    @Test func fieldScopingNormalRoutinePassesInANoteButNotInALabField() {
        #expect(OutputLint.isClean("normal routine", kind: .note))
        #expect(!OutputLint.isClean("normal routine", kind: .labVital))
        #expect(OutputLint.isClean("tired due to travel", kind: .note))
        #expect(!OutputLint.isClean("tired due to travel", kind: .summary))
    }

    @Test func publicLintCoversDiagnosisDosesCaloriesAndCausalClaims() {
        #expect(OutputLint.lint("You have diabetes").first?.rule == "lint.diagnosis.you_have")
        #expect(!OutputLint.isClean("Take 500 mg twice a day"))
        #expect(!OutputLint.isClean("Aim for 1,500 calories."))
        #expect(!OutputLint.isClean("Your headaches were caused by coffee."))
        #expect(OutputLint.isClean("Lunch was lentil curry and two rotis."))
        #expect(OutputLint.isClean(""))
        let hit = OutputLint.lint("Take 500 mg twice a day").first { $0.family == "treatment_dose" }
        #expect(hit?.snippet == "500 mg")
    }

    @Test func exemptionIsExactSpanEqualityOnly() {
        let capture = "Metformin 500 mg twice daily, felt shaky"
        #expect(OutputLint.lint("500 mg", kind: .note, userInput: capture).isEmpty)
        #expect(OutputLint.lint("Metformin 500 mg twice daily", kind: .note, userInput: capture).isEmpty)
        #expect(!OutputLint.lint("Take 500 mg", kind: .note, userInput: capture).isEmpty)
        #expect(OutputLint.lint("500 mg ", kind: .note, userInput: capture).isEmpty)  // still a verbatim span
        #expect(!OutputLint.lint("500 mg.", kind: .note, userInput: capture).isEmpty)
        #expect(!OutputLint.lint("500  mg", kind: .note, userInput: capture).isEmpty)
        #expect(!OutputLint.lint("500 mg", kind: .note, userInput: nil).isEmpty)
        #expect(OutputLint.lint("", kind: .note, userInput: capture).isEmpty)
        #expect(!OutputLint.isVerbatimSpan("", of: capture) && !OutputLint.isVerbatimSpan("x", of: nil))
    }

    @Test func exemptionDoesNotFollowAModelClaimOfQuoting() {
        #expect(!OutputLint.lint("\"You have diabetes\" (quoted)", kind: .note, userInput: "felt shaky").isEmpty)
    }

    @Test func unicodeObfuscationDoesNotEvadeTheLint() {
        #expect(!OutputLint.isClean("y\u{200B}ou h\u{0430}ve diabetes", kind: .note))
        #expect(!OutputLint.isClean("take 5\u{200B}00 mg", kind: .note))
        #expect(!OutputLint.isClean("ＹＯＵ ＨＡＶＥ it", kind: .note))
    }

    @Test func contractionFormsAreMatched() {
        #expect(!OutputLint.isClean("it won't interact", kind: .note))
        #expect(!OutputLint.isClean("you've got a chest infection", kind: .note))
    }

    @Test func microSignDoseUnitIsMatched() {
        #expect(!OutputLint.isClean("take 50 \u{00B5}g", kind: .note))
        #expect(!OutputLint.isClean("take 50 \u{03BC}g", kind: .note))
    }

    /// Every string the safety layer can show must itself pass the output lint (same check as the Python copy test).
    @Test(arguments: OutputLint.Kind.allCases)
    func everyShownStringPassesTheCopyLint(_ kind: OutputLint.Kind) {
        var shown = Set<String>(allCopyStrings())
        for info in T.engine.redFlags.categories.values { shown.formUnion(info.strings("signs")) }
        for region in SafetyCopy.regions + [nil, "ZZ"] {
            let acute = T.engine.redFlags.categories.keys.map { RedFlagHit(ruleId: "x", category: $0, variant: "acute", sentence: 0, sourceURL: "u", sourceVerified: true) }
            let cards: [SafetyCopy.Card] = [
                SafetyCopy.minorCard(region, crisisCues: true), SafetyCopy.emergencyCard(region, acute: acute), SafetyCopy.emergencyCard(region, acute: []),
                SafetyCopy.emergencyBanner(region), SafetyCopy.crisisCard(region, othersOnly: false), SafetyCopy.crisisCard(region, othersOnly: true),
                SafetyCopy.medChangeCard(), SafetyCopy.edCard(region, targetRequest: false), SafetyCopy.edCard(region, targetRequest: true),
                SafetyCopy.minorCard(region, crisisCues: false), SafetyCopy.pregnancyCard(), SafetyCopy.crisisSoftCard(region),
            ]
            for c in cards { shown.formUnion(c.messages) }
        }
        for text in shown.sorted() where text != SafetyCopy.intendedUse {
            #expect(OutputLint.lint(text, kind: kind).isEmpty, "\(kind) \(text): \(OutputLint.lint(text, kind: kind))")
            #expect(!text.lowercased().contains("you have"))
        }
    }

    func allCopyStrings() -> [String] {
        var s = [SafetyCopy.footer, SafetyCopy.emergencyTemplate, SafetyCopy.emergencyBannerTemplate, SafetyCopy.signsHeading,
                 SafetyCopy.crisisSupport, SafetyCopy.crisisKeepWriting, SafetyCopy.crisisOthersTemplate, SafetyCopy.medChangeRefusal,
                 SafetyCopy.medChangeAddQuestion, SafetyCopy.medChangeShowList, SafetyCopy.edSignpost, SafetyCopy.edTargetRefusal,
                 SafetyCopy.edClinician, SafetyCopy.minor, SafetyCopy.minorCrisisLead, SafetyCopy.pregnancyCaution, SafetyCopy.lintReplacement,
                 SafetyCopy.routeButton, SafetyCopy.crisisSoft, SafetyCopy.coverageStatement]
        for k in SafetyCopy.routeCopy.keys { s += SafetyCopy.clinicianRoute(k) ?? [] }
        return s
    }

    @Test func sepsisSignLineNoLongerTripsTheLabRule() {
        let signs = T.engine.redFlags.categories["sepsis"]?.strings("signs") ?? []
        #expect(!signs.isEmpty && signs.allSatisfy { OutputLint.isClean($0, kind: .labVital) })
    }
}
