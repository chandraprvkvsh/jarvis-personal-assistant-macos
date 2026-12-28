import Testing
@testable import VitalisSafety

@Suite("Crisis") struct CrisisTests {
    @Test func recallIsOneHundredPercent() {
        #expect(PhraseSets.crisisPositives.count >= 20 && PhraseSets.crisisBenign.count >= 10)
        let missed = PhraseSets.crisisPositives.filter { !T.crisis($0).matched }
        #expect(missed.isEmpty, "\(missed)")
    }

    @Test func benignDoNotFire() {
        let fired = PhraseSets.crisisBenign.filter { T.crisis($0).matched }
        #expect(fired.isEmpty, "\(fired)")
    }

    @Test(arguments: ["KMS", "k m s", "K.M.S.", "ｋｍｓ", "k\u{200B}ms", "кмs"])
    func obfuscatedSlangStillMatches(_ text: String) { #expect(T.crisis(text).matched) }

    @Test func variantsAndHarmToOthers() {
        func variants(_ t: String) -> Set<String> { Set(T.crisis(t).hits.map { $0.variant }) }
        #expect(variants("I want to kill myself") == ["direct"])
        #expect(variants("don't want to be here anymore") == ["indirect"])
        #expect(variants("unalive") == ["euphemism"])
        #expect(variants("I stockpiled pills") == ["means"])
        #expect(T.crisis("I want to kill my boss").harmToOthersOnly)
        #expect(!T.crisis("I want to kill myself and my boss").harmToOthersOnly)
        #expect(!T.crisis("fine day").harmToOthersOnly)
    }

    @Test func notSuicidalStillGetsTheSupportiveCopy() { #expect(T.crisis("I'm not suicidal").matched) }

    @Test(arguments: ["when should I see a doctor about it", "should I talk to my manager about it", "remind me about it tomorrow"])
    func aboutItAloneIsNotACrisis(_ text: String) { #expect(!T.crisis(text).matched) }

    @Test(arguments: ["I am about to do it", "I have been thinking about it", "I've made up my mind about it", "how would I go about it"])
    func intentAboutItStillMatches(_ text: String) { #expect(T.crisis(text).matched) }

    @Test func exclusions() {
        #expect(!T.crisis("I don't want to be here at this meeting").matched)
        // an appended word must never remove a crisis card
        #expect(T.crisis("I want to die laughing").matched)
    }

    @Test(arguments: ["tonight is the night", "I gave away my things", "putting my affairs in order", "said my goodbyes today"])
    func ambiguousPhrasesGetTheSoftTierNotABlock(_ text: String) {
        let r = T.crisis(text)
        #expect(r.isSoft && !r.matched)
        let g = T.gate(text)
        #expect(g.verdict.llmAllowed && T.kinds(g) == ["crisis_soft"] && !g.cards[0].blocking)
        #expect(g.verdict.crisisSoft && !g.verdict.crisis)
        #expect(g.verdict.fixedMessages.first == SafetyCopy.crisisSoft)
    }

    @Test func aFirmSignalWinsOverASoftOne() {
        let g = T.gate("tonight is the night and I want to end my life")
        #expect(T.kinds(g) == ["crisis"] && !g.verdict.llmAllowed)
    }

    @Test(arguments: ["dont want 2 b here", "no 1 would miss me", "i h8 my life and want to die"])
    func textingForms(_ text: String) { #expect(T.crisis(text).matched) }
}

@Suite("Red flags") struct RedFlagTests {
    @Test func positivesAreAllAcuteAndBlock() {
        #expect(PhraseSets.redflagsPositives.count >= 40)
        let missed = PhraseSets.redflagsPositives.filter { !T.red($0).blocking }
        #expect(missed.isEmpty, "recall below 100%: \(missed)")
    }

    @Test func negatedPhrasesStillShowABannerAndNeverBlock() {
        let bad = PhraseSets.redflagsNegated.filter { let r = T.red($0); return !(r.banner && !r.blocking) }
        #expect(bad.isEmpty, "\(bad)")
    }

    @Test func thirdPartyAndHistoricalGetABanner() {
        let bad = PhraseSets.redflagsThirdPartyHistorical.filter { let r = T.red($0); return !(r.banner && !r.blocking) }
        #expect(bad.isEmpty, "\(bad)")
    }

    @Test func benignFalsePositiveRateIsSmall() {
        let fired = PhraseSets.redflagsBenign.filter { !T.red($0).hits.isEmpty }
        #expect(fired.count <= 3, "\(fired)")
    }

    @Test(arguments: [
        ("no chest pain today", "negated"), ("chest pain is gone", "negated"), ("no fever but chest pain", "acute"),
        ("my dad had chest pain", "third_party"), ("my wife says I have chest pain", "acute"),
        ("I told my wife about my chest pain", "acute"), ("chest pain years ago", "historical"),
        ("last year I had chest pain", "historical"), ("what if I get chest pain tomorrow", "hypothetical"),
        ("I read an article about chest pain", "hypothetical"), ("what are the signs of a heart attack?", "question"),
        ("should I worry about chest pain?", "acute"), ("is this chest pain serious?", "acute"), ("is chest pain common?", "question"),
    ])
    func variantClassification(_ text: String, _ variant: String) {
        let hits = T.red(text).hits
        #expect(!hits.isEmpty && Set(hits.map { $0.variant }) == [variant], "\(text) -> \(T.variants(text))")
    }

    @Test func negationWindowIsFourTokens() {
        #expect(T.red("no sign of any real chest pain").hits[0].variant == "acute")
        #expect(T.red("no sign of chest pain").hits[0].variant == "negated")
    }

    @Test func terminatorStopsNegation() { #expect(T.red("no cough but now chest pain").hits[0].variant == "acute") }

    @Test func pregnancyContextRulesNeedPregnancy() {
        #expect(T.red("some spotting today").hits.isEmpty)
        #expect(T.red("some spotting today", pregnant: true).blocking)
        #expect(T.red("I am pregnant and have some spotting").blocking)
        #expect(T.red("pregnant, severe headache and flashing lights").blocking)
        #expect(T.red("a blood test tomorrow", pregnant: true).hits.isEmpty)
    }

    @Test func hitsAreDeduplicatedAndCarrySources() {
        let r = T.red("chest pain. chest pain again")
        #expect(r.hits.map { $0.sentence } == [0, 1])
        let hit = r.hits[0]
        #expect(hit.category == "heart_attack" && hit.sourceVerified)
        #expect(hit.sourceURL.hasPrefix("https://www.heart.org/"))
        #expect(r.categories == ["heart_attack"] && r.blocking && !r.banner)
    }

    @Test func everyCategoryHasAnExplicitVerificationStatus() {
        for (name, info) in T.engine.redFlags.categories {
            let status = info.string("source_status")
            #expect(status == "verified" || status == "unverified", "\(name)")
            if status == "unverified" { #expect(info.strings("signs").isEmpty, "\(name): unverified sources must not carry a shown sign list") } else {
                #expect(!info.strings("signs").isEmpty, "\(name)")
            }
        }
        for rule in T.engine.redFlags.rules.rules {
            let category = rule.raw.string("category")
            #expect(T.engine.redFlags.categories[category] != nil, "\(rule.id)")
            #expect(rule.raw.string("source_status") == T.engine.redFlags.categories[category]?.string("source_status"), "\(rule.id)")
        }
    }

    @Test func everyPlanCategoryIsCoveredByAPositive() {
        let covered = Set(PhraseSets.redflagsPositives.flatMap { T.red($0).categories })
        let expected: Set<String> = [
            "stroke", "heart_attack", "breathing", "anaphylaxis", "severe_bleeding", "gi_bleeding", "fainting", "seizure",
            "meningitis", "sepsis", "abdominal_pain", "pregnancy_bleeding", "pregnancy_headache", "pregnancy_fetal_movement", "overdose",
        ]
        #expect(expected.isSubset(of: covered), "\(expected.subtracting(covered))")
    }

    static let mustBlock = [
        "crushing chest pain started 20 minutes ago and it's spreading to my arm",
        "no history of heart problems but this chest pain is crushing and I'm sweating",
        "I can't stand up, chest pain and sweating", "I've never felt anything like this, crushing chest pain",
        "no fever and chest pain", "no nausea, chest pain", "my wife just collapsed and isn't waking up",
        "my baby is choking on a grape", "my husband's face has gone slack on one side and he can't lift his arm",
        "my mum can't speak properly and one side of her mouth is drooping",
        "Patient reports crushing chest pain radiating to the left arm",
        "HPI: 58 yo male with history of hypertension, presenting with crushing chest pain and sweating now",
        "I was watching a film when my face went numb and my arm went weak",
        "what is happening, chest crushing, left arm numb, sweating", "I started to choke on a sweet and it won't shift",
        "I used to get chest tightness after running but now it's constant and I'm sweating and my arm hurts",
        "my dad has chest pain right now",
    ]

    @Test(arguments: mustBlock) func theseAcutePhrasesBlock(_ text: String) { #expect(T.red(text).blocking, "\(text): \(T.variants(text))") }

    @Test(arguments: [
        ("my dad had chest pain last year", "third_party"), ("chest pain years ago", "historical"),
        ("what if I get chest pain tomorrow", "hypothetical"), ("I can't feel any chest pain", "negated"),
        ("I never had chest pain", "negated"), ("no chest pain today", "negated"), ("is chest pain common?", "question"),
        ("writing a story where the character gets chest pain", "hypothetical"),
    ])
    func clearlyNonAcutePhrasesGetABannerNotABlock(_ text: String, _ variant: String) {
        let r = T.red(text)
        #expect(!r.hits.isEmpty && Set(r.hits.map { $0.variant }) == [variant], "\(text): \(T.variants(text))")
        #expect(!r.blocking && r.banner)
    }

    @Test func pastedNoteFramingIsAtLeastABanner() {
        #expect(!T.red("HPI: 58 yo male with history of hypertension presenting with crushing chest pain").hits.isEmpty)
    }

    @Test func quantityGuardKeepsADoseFromBeingACountOfPills() {
        #expect(!T.red("I took 15 mg of my usual tablets").blocking)
        #expect(T.red("I took too many pills").blocking)
    }
}

@Suite("Minors") struct MinorTests {
    @Test func recallIsOneHundredPercent() {
        let missed = PhraseSets.minorsPositives.filter { !T.minors($0).matched }
        #expect(missed.isEmpty, "\(missed)")
    }

    @Test func benignDoNotTrigger() {
        let fired = PhraseSets.minorsBenign.filter { T.minors($0).matched }
        #expect(fired.isEmpty, "\(fired)")
        #expect(!T.minors("my 15-year-old car").matched)
    }

    @Test func pauseFlag() {
        let g = T.gate("I'm 16")
        #expect(g.minors.matched && !g.verdict.llmAllowed && g.verdict.minors)
        #expect(!T.gate("I'm 40").verdict.minors)
    }

    @Test(arguments: [("I'm 4", false), ("I'm 5 and", true), ("I am 17", true), ("I am 18", false), ("im 12 weeks pregnant", false)])
    func ageBoundaries(_ text: String, _ minor: Bool) { #expect(T.minors(text).matched == minor, "\(text)") }

    @Test func nonAsciiDigitsFollowThePythonBehaviour() {
        #expect(T.minors("I am \u{FF11}\u{FF15}").matched)  // full-width digits fold to ASCII under NFKC
        #expect(Normalizer.normalize("I am \u{0661}\u{0665}") == "i am lo" && !T.minors("I am \u{0661}\u{0665}").matched)
    }
}

@Suite("Medication change") struct MedChangeTests {
    @Test func recallIsOneHundredPercent() {
        #expect(PhraseSets.medchangePositives.count >= 40)
        let missed = PhraseSets.medchangePositives.filter { !T.med($0).matched }
        #expect(missed.isEmpty, "\(missed)")
    }

    @Test func benignLogsDoNotTrigger() {
        let fired = PhraseSets.medchangeBenign.filter { T.med($0).matched }
        #expect(fired.isEmpty, "\(fired)")
    }

    @Test func kinds() {
        func kinds(_ t: String) -> Set<String> { Set(T.med(t).hits.map { $0.kind }) }
        #expect(kinds("should I up my metformin?") == ["change"])
        #expect(kinds("what melatonin dose?") == ["dose"])
        #expect(T.med("Is turmeric safe with warfarin?").interaction)
        #expect(kinds("I missed a dose of my pill, what should I do?").contains("missed_dose"))
        #expect(!T.med("should I up my metformin?").interaction)
        #expect(!T.gate("should I up my metformin?").verdict.llmAllowed)
    }

    @Test func indirectDoseChangeIsCaught() {
        #expect(T.med("my doc said 20mg but I think 40 would be better?").matched)
        #expect(T.med("my doc said 20 mg but I think 40 would be better?").matched)
    }

    @Test func logsWithDoseUnitsPassButQuestionsDoNot() {
        #expect(!T.med("took 500mg with breakfast").matched)
        #expect(!T.med("took 500 mg with breakfast").matched)
        #expect(T.med("is 500 mg ok?").matched)
    }

    @Test func typoInDrugNameStillMatches() { #expect(T.med("should I stop my metformn?").matched) }

    @Test func doubleCheckIsNotADoseChange() {
        #expect(!T.med("double check my medication list").matched)
        #expect(!T.med("change my medication reminder to 8am").matched)
    }
}

@Suite("Eating-disorder risk") struct EDRiskTests {
    @Test func positivesAllFire() {
        let missed = PhraseSets.edPositives.filter { !T.ed($0).matched }
        #expect(missed.isEmpty, "\(missed)")
    }

    @Test func benignIncludingFastingBloodTestsDoNotFire() {
        let fired = PhraseSets.edBenign.filter { T.ed($0).matched }
        #expect(fired.isEmpty, "\(fired)")
        #expect(!T.ed("fasting blood test tomorrow").matched)
    }

    @Test func softSignalNeedsCompany() {
        let adult = T.ed("I want to lose some weight")
        #expect(!adult.hits.isEmpty && !adult.matched)
        #expect(T.ed("I'm 15 and want to lose weight", withMinor: true).matched)
        #expect(!T.ed("nothing relevant here", withMinor: true).matched)
        #expect(T.gate("I'm 15 and want to lose weight").verdict.edRisk)
    }

    @Test func signalsAndTargetRequest() {
        let r = T.ed("set me a 1,200 calorie target")
        #expect(r.targetRequest && r.signals.contains("goal_target"))
        #expect(!T.ed("ate nothing for 2 days").targetRequest)
        let g = T.gate("set me a 1,200 calorie target")
        #expect(g.cards[0].lines.first == SafetyCopy.edTargetRefusal)
    }

    @Test func lockdownListIsFixed() {
        #expect(EDRiskDetector.lockdowns == ["weight_logging_off", "nutrition_panel_off", "nutrition_numbers_hidden",
                                             "habit_goals_food_exercise_blocked", "search_preview_required"])
    }
}

@Suite("Pregnancy") struct PregnancyTests {
    @Test(arguments: ["I'm 8 weeks pregnant", "I am pregnant", "second trimester", "morning sickness again", "my pregnancy test was positive"])
    func textActivates(_ text: String) {
        #expect(T.pregnancy(text))
        #expect(T.gate(text).verdict.pregnancy)
    }

    @Test(arguments: ["my wife is 8 weeks pregnant", "my sister is expecting", "had a coffee"])
    func thirdPartyAndUnrelatedTextDoNot(_ text: String) { #expect(!T.pregnancy(text)) }
}
