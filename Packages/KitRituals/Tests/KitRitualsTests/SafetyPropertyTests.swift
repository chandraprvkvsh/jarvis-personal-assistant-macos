import Foundation
import Testing
@testable import KitRituals

private let utc = TimeZone(identifier: "UTC")!
private func epoch(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 10) -> Double {
    var c = Calendar(identifier: .gregorian); c.timeZone = utc
    return c.date(from: DateComponents(year: y, month: m, day: d, hour: h))!.timeIntervalSince1970
}

@Suite struct RitualsSafetyTests {
    @Test func inputHygieneStripsControlAndBidiAndRefusesEmptyOrHuge() throws {
        let t = try Ritual.cleanText("a\u{0}b\u{1B}[31mc\u{202E}d\u{2066}e\u{7F}f\u{200B}g", 100, "f")
        #expect(!t.unicodeScalars.contains { $0.value < 32 || $0.value == 0x202E || $0.value == 0x7F || $0.value == 0x200B })
        #expect(throws: RitualError.self) { try Ritual.cleanText("\u{202E}", 10, "f") }
        #expect(throws: RitualError.self) { try Ritual.cleanText(String(repeating: "x", count: 11), 10, "f") }
        #expect(throws: RitualError.self) { try Ritual.cleanText(JSON.int(5), 10, "f") }
        #expect(try Ritual.cleanText("  a \n\t b  ", 50, "f") == "a b")
    }

    @Test func modelVisibleListNeverShowsPrivateCategories() {
        var snap = RitualsSnapshot()
        snap.decisions = [DecisionRecord(id: 1, decision: "CANARY-HEALTH", checkBack: "2026-12-01", category: "health", outcome: nil, premortemId: nil),
                          DecisionRecord(id: 2, decision: "CANARY-REL", checkBack: "2026-12-01", category: "relationship", outcome: nil, premortemId: nil),
                          DecisionRecord(id: 3, decision: "Hire", checkBack: "2026-12-01", category: "startup", outcome: nil, premortemId: nil)]
        snap.dates = [DateRecord(id: 1, name: "CANARY-NAME", kind: "birthday", label: "", month: 12, day: 22)]
        let eng = RitualsEngine(snapshot: snap, tz: utc)
        let out = eng.dueModelVisible(epoch: epoch(2026, 12, 22))
        let all = out.map { $0.text + $0.id }.joined()
        #expect(!all.contains("CANARY") && all.contains("Hire"))
    }

    @Test func privateWordingIsGenericUnlessTheOwnerAllowsIt() {
        var snap = RitualsSnapshot()
        snap.settingsRaw = "{\"weekly_review_enabled\": false}"
        snap.decisions = [DecisionRecord(id: 1, decision: "CANARY-HEALTH", checkBack: "2026-12-01", category: "health", outcome: nil, premortemId: nil)]
        snap.dates = [DateRecord(id: 1, name: "CANARY-NAME", kind: "birthday", label: "", month: 12, day: 22)]
        var eng = RitualsEngine(snapshot: snap, tz: utc)
        let hidden = eng.dueToday(epoch: epoch(2026, 12, 22), mark: false)
        #expect(hidden.count == 2 && !hidden.map(\.text).joined().contains("CANARY"))
        snap.settingsRaw = "{\"weekly_review_enabled\": false, \"speak_private\": true}"
        eng = RitualsEngine(snapshot: snap, tz: utc)
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22), mark: false).map(\.text).joined().contains("CANARY-NAME"))
    }

    @Test func nothingIsDueInQuietHoursAndEachPromptIsDeliveredOnce() {
        var snap = RitualsSnapshot()
        snap.decisions = [DecisionRecord(id: 1, decision: "Hire", checkBack: "2026-12-22", category: "general", outcome: nil, premortemId: nil)]
        var eng = RitualsEngine(snapshot: snap, tz: utc)
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22, 23)).isEmpty)
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22, 3)).isEmpty)
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22, 10)).count == 1)
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22, 11)).isEmpty)
    }

    @Test func dailyCapAndBudgetHookAreHonoured() {
        var snap = RitualsSnapshot()
        snap.settingsRaw = "{\"daily_prompt_cap\": 1}"
        snap.decisions = [DecisionRecord(id: 1, decision: "A", checkBack: "2026-12-22", category: "general", outcome: nil, premortemId: nil),
                          DecisionRecord(id: 2, decision: "B", checkBack: "2026-12-22", category: "general", outcome: nil, premortemId: nil)]
        var eng = RitualsEngine(snapshot: snap, tz: utc)
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22)).count == 1)
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22, 12)).isEmpty)
        let denyAll: @Sendable (String) -> Bool = { _ in false }
        var eng2 = RitualsEngine(snapshot: snap, tz: utc, budgetOK: denyAll)
        #expect(eng2.dueToday(epoch: epoch(2026, 12, 22)).isEmpty)
        #expect(eng2.snapshot.sent.isEmpty, "a prompt the budget refused must not be marked as sent")
    }

    @Test func recoveryNudgeStaysOffUntilEnabledAndBothThresholdsAreSet() throws {
        let rows = (0..<5).map { ActivityRow(day: CivilDate(2026, 12, 22)!.adding(days: -$0)!.iso, lastHour: 23, count: 3) }
        let t = CivilDate(2026, 12, 22)!
        #expect(!Recovery.state(settings: RitualSettings(), activity: rows, today: t).due)
        #expect(throws: RitualError.self) { try RitualSettings().updated(.object([("recovery_enabled", .bool(true))])) }
        let s = try RitualSettings().updated(.object([("recovery_enabled", .bool(true)), ("recovery_after_hour", .int(21)), ("recovery_max_days", .int(3))]))
        let st = Recovery.state(settings: s, activity: rows, today: t)
        #expect(st.due && st.streak == 5)
        #expect(Recovery.text(streak: 5, afterHour: 21).hasSuffix(Ritual.medicalNote))
    }

    @Test func fadingNeverStopsAndNeverExceedsEightTimesTheCadence() {
        for s in 0..<200 {
            let g = Relationships.fadeGap(cadenceDays: 7, successes: s, fadeAfter: 3)
            #expect(g >= 7 && g <= 56)
        }
        #expect(Relationships.fadeGap(cadenceDays: 7, successes: 2, fadeAfter: 3) == 7)
        #expect(Relationships.fadeGap(cadenceDays: 7, successes: 3, fadeAfter: 3) == 14)
    }

    @Test func calibrationShowsNothingUntilEnoughDecisionsAreReviewed() {
        let few = Decisions.calibration([(60, "worked"), (60, "worked"), (60, "did_not_work"), (70, "worked")])
        #expect(!few.enough && few.message.contains("too few"))
        let enough = Decisions.calibration(Array(repeating: (confidence: 70, outcome: "worked"), count: 5))
        #expect(enough.enough && enough.message.contains("61-80%"))
    }

    @Test func invalidSettingsFallBackToTheNudgeFreeDefaults() {
        #expect(RitualSettings.load(raw: "{\"unknown\": 1}") == RitualSettings())
        #expect(RitualSettings.load(raw: "garbage") == RitualSettings())
        #expect(RitualSettings.load(raw: "{\"review_weekday\": 9}") == RitualSettings())
        #expect(RitualSettings().recoveryEnabled == false && RitualSettings().appreciationEnabled == false)
    }

    @Test func nameMatchingIsWholeWordOnly() {
        #expect(Relationships.mentions(name: "Sam", in: "called Sam today"))
        #expect(!Relationships.mentions(name: "Sam", in: "Samuel"))
        #expect(!Relationships.mentions(name: "Sam", in: "xSam"))
        #expect(Relationships.mentions(name: "sam", in: "SAM!"))
    }

    @Test func datesAreStrictAndCalendarArithmeticIsRight() throws {
        #expect(throws: RitualError.self) { try Ritual.parseDate(.string("2027-02-29")) }
        #expect(try Ritual.parseDate(.string("2028-02-29")).iso == "2028-02-29")
        #expect(CivilDate(2026, 12, 22)!.weekday == 1)  // Tuesday
        #expect(CivilDate(2026, 12, 22)!.weekStart == "2026-12-21")
        #expect(CivilDate(2026, 12, 31)!.adding(days: 1)!.iso == "2027-01-01")
    }

    @Test func feb29FallsBackToFeb28InCommonYears() throws {
        #expect(try Relationships.nextOccurrence(month: 2, day: 29, today: CivilDate(2027, 1, 1)!).iso == "2027-02-28")
        #expect(try Relationships.nextOccurrence(month: 2, day: 29, today: CivilDate(2028, 1, 1)!).iso == "2028-02-29")
    }

    // MARK: evening review

    @Test func eveningTop3OnlyProposesAndAlwaysNeedsConfirmation() throws {
        var st = EveningStore()
        let r = try st.top3(.array([.string("a"), .string("b"), .string("c"), .string("d")]), today: CivilDate(2026, 12, 22)!)
        #expect(r.proposals.count == 3 && r.proposals.allSatisfy { $0.needsConfirm && $0.via == "POST /api/v1/console/quick/task" && $0.due == "2026-12-23" })
        #expect(throws: RitualError.self) { try st.top3(.array([]), today: CivilDate(2026, 12, 22)!) }
    }

    @Test func privateEveningAnswersNeverReachTheModelViewOrTheCarryOverLine() {
        var st = EveningStore()
        let today = CivilDate(2026, 12, 22)!
        st.put(day: "2026-12-21", question: "open", text: "CANARY-HEALTH", category: "health")
        st.put(day: "2026-12-21", question: "well", text: "CANARY-REL", category: "relationship")
        #expect(st.carryOver(on: nil, today: today) == nil)
        let h = st.history(days: 7, modelSafe: true)
        #expect(h.count == 1 && h[0].answers.isEmpty && h[0].withheld == 2)
        st.put(day: "2026-12-21", question: "open", text: "reply to Sam", category: "startup")
        #expect(st.carryOver(on: nil, today: today) == "reply to Sam")
    }

    @Test func carryOverIsCalmAndShort() {
        var st = EveningStore()
        st.put(day: "2026-12-21", question: "open", text: "I am so behind", category: "general")
        #expect(st.carryOver(on: nil, today: CivilDate(2026, 12, 22)!) == nil)
        st.put(day: "2026-12-21", question: "open", text: String(repeating: "x", count: 300), category: "general")
        #expect(Py.len(st.carryOver(on: nil, today: CivilDate(2026, 12, 22)!) ?? "") == 120)
    }

    @Test func calmCheckSurvivesPythonRegexQuirksICUDoesNotShare() {
        // Python's \b treats a combining mark as a non-word character; ICU's does not. Dotless i folds onto i under re.IGNORECASE.
        #expect(!Evening.isCalm("so late\u{0301} again"))
        #expect(!Evening.isCalm("fall\u{0131}ng apart"))
        #expect(!Evening.isCalm("gu\u{0130}lt"))
        #expect(Evening.isCalm("sla\u{200D}ck"))  // a joiner splits the word: no match in Python either
        #expect(Evening.isCalm("a calm evening"))
    }

    @Test func eveningPromptIsOffByDefaultAndRespectsQuietHours() {
        var snap = RitualsSnapshot()
        var eng = RitualsEngine(snapshot: snap, tz: utc)
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22, 21), mark: false).isEmpty)
        snap.settingsRaw = "{\"weekly_review_enabled\": false, \"evening_enabled\": true, \"evening_time\": \"22:30\"}"
        eng = RitualsEngine(snapshot: snap, tz: utc)
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22, 22), mark: false).isEmpty)  // before the time
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22, 23), mark: false).isEmpty)  // quiet hours (22:00-07:00)
        snap.settingsRaw = "{\"weekly_review_enabled\": false, \"evening_enabled\": true, \"evening_time\": \"21:00\"}"
        eng = RitualsEngine(snapshot: snap, tz: utc)
        #expect(eng.dueToday(epoch: epoch(2026, 12, 22, 21), mark: false).map(\.kind) == ["evening"])
    }
}
