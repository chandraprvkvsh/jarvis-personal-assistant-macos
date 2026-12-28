import Foundation
import Testing
@testable import KitProactive

@Suite struct ProactiveSafetyTests {
    @Test func unknownKindsCanNeverBeP0() {
        for k in ["", "reminder.due ", "Reminder.Due", "x.y", "safety.alert\u{200B}"] { #expect(Policy.priority(ofKind: k) != .p0 || k == "") }
        #expect(Policy.priority(ofKind: "reminder.due") == .p0)
        #expect(Policy.priority(ofKind: "Reminder.Due") == .p2)
    }

    @Test func budgetIsNeverExceededByNonP0() {
        var g = BudgetGate(budgetPerDay: 3, tz: TimeZone(identifier: "UTC")!)
        var delivered = 0
        for i in 0..<50 where g.admit(Nudge(key: "k\(i)", priority: .p2), quiet: false, now: 1_800_000_000 + Double(i)) == .deliver { delivered += 1 }
        #expect(delivered == 3)
        #expect(g.usedToday(now: 1_800_000_100) == 3)
    }

    @Test func p0ReminderNeverSpokenInQuietHoursOnlyEmergencyIs() {
        let r = Nudge(key: "r", priority: .p0)
        let e = Nudge(key: "e", priority: .p0, emergency: true)
        #expect(Policy.decide(r, now: 0, quiet: true, usedToday: 0, budget: 5) == .deliverSilent)
        #expect(Policy.decide(e, now: 0, quiet: true, usedToday: 0, budget: 5) == .deliver)
        #expect(Policy.decide(Nudge(key: "p1", priority: .p1, emergency: true), now: 0, quiet: true, usedToday: 0, budget: 5) == .holdQuiet)
    }

    @Test func staleNeverDeliveredEvenIfEmergency() {
        let e = Nudge(key: "e", priority: .p0, emergency: true, validUntil: 10)
        #expect(Policy.decide(e, now: 11, quiet: false, usedToday: 0, budget: 5) == .dropStale)
        #expect(Policy.decide(e, now: 10, quiet: false, usedToday: 0, budget: 5) == .deliver)
    }

    @Test func malformedQuietWindowsAreRefusedNotGuessed() {
        #expect(Quiet.inQuiet(minutes: 0, start: "abc", end: "07:00") == nil)
        #expect(Quiet.inQuiet(minutes: 30, start: "22:00", end: "07:00") == true)
        #expect(Quiet.inQuiet(minutes: 12 * 60, start: "22:00", end: "07:00") == false)
        #expect(Quiet.inQuiet(minutes: 5, start: "07:00", end: "07:00") == false)
    }

    @Test func templatesAndHeldLinesAreCalm() {
        for line in [ProactiveData.Templates.GREETING_MORNING, ProactiveData.Templates.EMPTY_OTHER, Policy.collapseLine(1), Policy.collapseLine(7)] {
            #expect(Wording.isCalm(line), "\(line)")
        }
        #expect(!Wording.isCalm("You are BEHIND"))
        #expect(!Wording.isCalm("keep it up"))
        #expect(Wording.isCalm("latest news"))
    }

    @Test func genericDigestShowsCountsOnly() {
        let tz = TimeZone(identifier: "UTC")!
        let s = DigestSources(tz: tz, tasks: [.object([("title", .string("SECRET-CANARY-TASK")), ("priority", .int(1))])],
                              rituals: [RitualItem(text: "CANARY-RITUAL", priority: 1, category: "general")])
        let d = DigestBuilder.build(now: 1_800_000_000, s)
        #expect(d.text.contains("SECRET-CANARY-TASK"))
        #expect(!d.genericText.contains("CANARY"))
        #expect(d.genericText.contains("1 task"))
        #expect(d.hasNames)
    }

    @Test func privateItemsNeedTheOwnersConsent() {
        let tz = TimeZone(identifier: "UTC")!
        var s = DigestSources(tz: tz, balance: [BalanceItem(label: "Gym", done: 1, target: 3, category: "health")],
                              rituals: [RitualItem(text: "PRIVATE-CANARY", priority: 1, category: "relationship")])
        var d = DigestBuilder.build(now: 1_800_000_000, s)
        #expect(!d.text.contains("PRIVATE-CANARY") && !d.hasPrivate && d.text.contains("You have 1 reminder for people you care about today"))
        s.speakPrivate = true
        d = DigestBuilder.build(now: 1_800_000_000, s)
        #expect(d.text.contains("PRIVATE-CANARY") && d.hasPrivate)
        #expect(!d.genericText.contains("PRIVATE-CANARY"))
    }

    @Test func pressuringTextFromElsewhereIsDropped() {
        let tz = TimeZone(identifier: "UTC")!
        let s = DigestSources(tz: tz, pipeline: ["Two deals are overdue", "Quiet week"],
                              rituals: [RitualItem(text: "You are behind", priority: 1, category: "general")])
        let d = DigestBuilder.build(now: 1_800_000_000, s)
        #expect(!d.text.lowercased().contains("overdue") && !d.text.lowercased().contains("behind"))
        #expect(d.text.contains("Quiet week"))
    }

    @Test func digestIsCappedAtMaxWords() {
        let tz = TimeZone(identifier: "UTC")!
        let long = (0..<5).map { _ in JSON.object([("title", .string("a b c d e f")), ("start_local", .string("10:30"))]) }
        let s = DigestSources(tz: tz, tasks: long, blocks: long, pipeline: [String(repeating: "p ", count: 30)], finishedYesterday: 3)
        #expect(DigestBuilder.build(now: 1_800_000_000, s).wordCount <= ProactiveData.Digest.MAX_WORDS)
    }

    @Test func speakableStripsLinksAddressesAndSecrets() {
        let t = PText.speakable("see https://x.example/a?b=1 or mail me@x.example key sk-canary-abc123")
        #expect(!t.contains("https") && !t.contains("@") && !t.contains("sk-"))
        #expect(PText.speakable("a\u{0}b\u{7}c") == "a b c")
    }

    @Test func templateValuesAreNotRescanned() {
        #expect(PText.fill("{title} at {time}", ["title": "{time}", "time": "5 pm"]) == "{time} at 5 pm")
    }

    @Test func settingsRefuseBadValuesAndFallBackToDefaults() {
        #expect(ProactiveSettings.load(raw: "{\"budget_per_day\": 51}") == ProactiveSettings())
        #expect(ProactiveSettings.load(raw: "garbage").digestEnabled == false)
        #expect(ProactiveSettings.load(raw: "{\"digest_enabled\": true, \"digest_time\": \"07:15\"}").digestTime == "07:15")
    }

    private func digest(_ rituals: [RitualItem], speak: Bool, carry: String? = nil) -> Digest {
        DigestBuilder.build(now: 1_800_000_000, DigestSources(tz: TimeZone(identifier: "UTC")!, rituals: rituals, carryOver: carry, speakPrivate: speak))
    }

    @Test func privateRitualsAreNeverNamedWhenPrivateSpeechIsOff() {
        let rows = [RitualItem(text: "Check back on: CANARY-HEALTH", priority: 1, category: "health", id: "a"),
                    RitualItem(text: "For the people you care about: CANARY-NAME's birthday is today.", priority: 2, category: "relationship", id: "b")]
        let off = digest(rows, speak: false)
        #expect(!(off.text + off.genericText).contains("CANARY"))
        #expect(off.sections.contains { $0.name == "rituals" } && off.ritualIds == ["a", "b"] && !off.hasPrivate)
        #expect(off.text.contains("You have 1 wellbeing reminder today") && off.text.contains("You have 1 reminder for people you care about today"))
        let on = digest(rows, speak: true)
        #expect(on.text.contains("CANARY-HEALTH") && on.hasPrivate)
        #expect(!on.genericText.contains("CANARY"))  // the generic line only counts rituals
    }

    @Test func aPrivateRitualWithItsOwnGenericWordingKeepsIt() {
        let g = RitualsDataProbe.decisionGeneric
        let d = digest([RitualItem(text: g, priority: 1, category: "health", id: "x")], speak: false)
        #expect(d.text.contains(g.dropLast()))
        #expect(!DigestBuilder.isGenericText(g + " CANARY") && DigestBuilder.isGenericText("You have 12 reminders for people you care about today."))
        #expect(!DigestBuilder.isGenericText("You have 1234 reminders for people you care about today."))
    }

    @Test func carryOverIsTheOwnersWordsOnlyAndCalm() {
        #expect(digest([], speak: false, carry: "send the deck").text.contains("From last night: send the deck."))
        #expect(!digest([], speak: false, carry: "I am so behind").text.contains("From last night"))
        let d = digest([], speak: false, carry: "send the deck")
        #expect(d.hasNames && d.sections.map(\.name) == ["carry_over"])
        #expect(digest([], speak: false, carry: "late\u{0301} again").empty)  // Python's \b sees a boundary before the combining mark
    }

    @Test func ritualIdsAreOnlyReportedWhenTheRitualsSectionIsSpoken() {
        let d = digest([RitualItem(text: "Hire", priority: 1, category: "general", id: "decision:1"), RitualItem(text: "x", priority: 2, category: "general", id: "")], speak: false)
        #expect(d.ritualIds == ["decision:1"])
        #expect(DigestDelivery.payload(d)["rituals"] == .array([.string("decision:1")]))
        #expect(digest([], speak: false).ritualIds.isEmpty)
    }
}

private enum RitualsDataProbe { static let decisionGeneric = ProactiveData.Digest.GENERIC_FIXED[0] }
