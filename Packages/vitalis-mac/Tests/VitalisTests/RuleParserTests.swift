import Testing
import Foundation
@testable import VitalisCore

@Suite struct RuleParserTests {
    func kinds(_ s: String) -> [String] { RuleParser.parse(s).map { $0.entryKind?.rawValue ?? $0.target.rawValue } }
    func one(_ s: String) -> Draft { RuleParser.parse(s)[0] }

    @Test func bloodPressure() {
        let d = one("BP was 128/82 this morning")
        #expect(d.entryKind == .measurement); #expect(d.fields["systolic"] == "128"); #expect(d.fields["diastolic"] == "82"); #expect(d.unit == "mmHg")
        #expect(kinds("bp 80/120") == ["note"])      // diastolic above systolic is not a blood pressure
        #expect(kinds("bp 900/20") == ["note"])
    }
    @Test func weightTemperaturePulseGlucoseOxygen() {
        #expect(one("weighed 72.4 kg today").value == 72.4)
        #expect(one("my weight is 160 lbs").unit == "lb")
        #expect(one("temperature 99.1 F").unit == "°F")
        #expect(one("temp 37.8").unit == "°C")
        #expect(one("pulse 64").fields["measure"] == "heart rate")
        #expect(one("blood sugar 5.6 mmol/L").unit == "mmol/L")
        #expect(one("spo2 97%").fields["measure"] == "oxygen saturation")
        #expect(kinds("pulse 400") == ["note"])
    }
    @Test func sleepHoursAndRange() {
        #expect(one("slept 6.5 hours").value == 6.5)
        #expect(one("I got 7 hours of sleep").value == 7)
        #expect(one("slept from 11pm to 6:30am").value == 7.5)
        #expect(one("slept from 11 to 6").value == 7)
    }
    @Test func moodNumberWordsAndNoInvention() {
        #expect(one("mood 4/5").value == 4)
        let d = one("feeling really anxious today")
        #expect(d.entryKind == .mood); #expect(d.value == nil); #expect(d.fields["mood"] == "anxious")
    }
    @Test func symptomWithSeverityAndNegation() {
        let d = one("headache since morning, 6/10")
        #expect(d.entryKind == .symptom); #expect(d.fields["symptom"] == "headache"); #expect(d.value == 6)
        #expect(kinds("no headache today") == ["note"])
        #expect(one("my knee hurts").fields["symptom"] == "knee pain")
    }
    @Test func medicineTakenKeepsWordsAsStated() {
        let d = one("took ibuprofen 400mg after lunch")
        #expect(d.entryKind == .medicationTaken); #expect(d.fields["name"] == "ibuprofen"); #expect(d.fields["dose"] == "400mg")
        #expect(one("I took my vitamin D this morning").fields["name"] == "vitamin D")
        #expect(kinds("took a shower") != ["medication_taken"])
        #expect(kinds("took the train to work") != ["medication_taken"])
    }
    @Test func newMedicineOnTheList() {
        let d = one("I was prescribed metformin 500 mg twice daily")
        #expect(d.target == .medication); #expect(d.fields["name"] == "metformin"); #expect(d.fields["dose"] == "500 mg"); #expect(d.fields["schedule"] == "twice daily")
    }
    @Test func mealsAndActivity() {
        #expect(one("had dal and rice for lunch").fields["meal"] == "dal and rice")
        #expect(one("breakfast was two idlis and chutney").fields["slot"] == "breakfast")
        let a = one("ran 5 km in 30 minutes")
        #expect(a.entryKind == .activity); #expect(a.value == 30); #expect(a.fields["distance"] == "5 km")
        #expect(one("yoga for an hour").entryKind == .activity)
    }
    @Test func labsAreCopiedAsPrinted() {
        let d = one("HbA1c 6.1 % in the report")
        #expect(d.entryKind == .lab); #expect(d.fields["value_as_printed"] == "6.1"); #expect(d.unit == "%")
        let e = one("LDL < 100 mg/dL")
        #expect(e.fields["value_as_printed"] == "<100"); #expect(e.fields["comparator"] == "<")
    }
    @Test func appointmentsAreFutureVisitsAreNotes() {
        let a = one("I have a dentist appointment on Friday at 4")
        #expect(a.target == .appointment); #expect(a.future); #expect(a.fields["title"]?.lowercased().contains("dentist") == true)
        #expect(kinds("went to the doctor yesterday") == ["note"])
    }
    @Test func severalThingsInOneMessage() {
        let k = kinds("Slept 6 hours. BP 120/80. Took paracetamol 500mg for a headache 4/10")
        #expect(k.contains("sleep")); #expect(k.contains("measurement")); #expect(k.contains("medication_taken")); #expect(k.contains("symptom"))
    }
    @Test func unknownTextBecomesANoteProposalNotNothing() {
        let d = RuleParser.parse("felt strange after the wedding")
        #expect(d.count == 1); #expect(d[0].entryKind == .note)
        #expect(RuleParser.parse("   ").isEmpty)
    }
    @Test func hugeInputDoesNotHang() {
        let big = String(repeating: "bp 120/80 and a headache, ", count: 4000)
        let t0 = Date(); _ = RuleParser.parse(big); #expect(Date().timeIntervalSince(t0) < 5)
    }
    // MARK: exercise, as it is said

    func activities(_ s: String) -> [Draft] { RuleParser.parse(s).filter { $0.entryKind == .activity } }

    /// What was skipped is never proposed as done. The words are kept, so nothing is lost.
    @Test(arguments: ["skipped the gym today", "skipped my run", "didn't go to the gym", "did not run today", "no gym today", "missed yoga again", "couldn't work out this week", "haven't been to the gym since Monday",
                      "never made it to the gym", "too tired for the gym", "should have gone to the gym", "didn\u{2019}t go for a walk", "aaj gym nahi gaya", "gym skip kar diya", "instead of the gym I slept", "I cancelled yoga",
                      "need to go to the gym", "going to run tomorrow", "will walk in the evening"])
    func whatWasNotDoneIsNoActivity(_ s: String) {
        #expect(activities(s).isEmpty, "\(s)"); #expect(!RuleParser.parse(s).isEmpty, "\(s)")
    }
    @Test func theSkippedPartDoesNotHideTheDoneOne() {
        #expect(activities("skipped the gym but walked 30 minutes").map { $0.fields["activity"] } == ["walked"])
        #expect(activities("skipped the gym but walked 30 minutes").first?.value == 30)
        #expect(RuleParser.parse("skipped the gym but walked 30 minutes").contains { $0.entryKind == .note && $0.fields["text"] == "skipped the gym" }, "kept, not lost")
        #expect(activities("ran 3 km, no yoga").map { $0.fields["activity"] } == ["ran"])
        #expect(activities("no headache after yoga").count == 1, "the no belongs to the headache")
        #expect(activities("didn't sleep well but did yoga").count == 1); #expect(activities("no pain, ran 5 km").count == 1)
    }
    @Test func aDistanceOnItsOwnIsAnActivity() throws {
        let d = RuleParser.parse("Went for a 5k this morning, ate junk at night")
        try #require(d.map(\.entryKind) == [.meal, .activity], "\(d)")
        #expect(d[1].fields == ["activity": "5k", "distance": "5 km"]); #expect(d[1].value == nil); #expect(d[0].fields["meal"] == "junk")
        for (s, km) in [("did a 10k yesterday", "10 km"), ("5k this morning in 28 minutes", "5 km"), ("finished my first 5 k", "5 km"), ("did 7.5k before work", "7.5 km")] { #expect(activities(s).first?.fields["distance"] == km, "\(s)") }
        #expect(activities("5k this morning in 28 minutes").first?.value == 28)
        let r = activities("ran a 5k"); #expect(r.count == 1 && r[0].fields == ["activity": "ran", "distance": "5 km"], "\(r)")
        #expect(activities("walked 10k steps").first?.fields["distance"] == "10k steps")
    }
    /// 5k is also money and a number of anything.
    @Test(arguments: ["paid 5k to the physio", "5k for the blood test", "spent 10k on medicine", "the clinic bill was 5k", "10k rupees for the scan", "took 5k IU of vitamin D"])
    func moneyIsNoRun(_ s: String) { #expect(activities(s).isEmpty, "\(s)") }
    /// The hours belong to the sleep.
    @Test func aRunDoesNotTakeTheHoursOfTheSleep() {
        let d = RuleParser.parse("yesterday I went for a run and slept 6 hours")
        #expect(d.first { $0.entryKind == .sleep }?.value == 6); #expect(d.first { $0.entryKind == .activity }.map { $0.value == nil } == true)
        #expect(activities("slept 6 hours and ran for 30 minutes").first?.value == 30)
    }
    @Test(arguments: ["went to the gym", "going to the gym was hard", "hit the gym for 45 minutes", "went for a run, 5 km, 30 minutes", "I ran before breakfast"]) func whatWasDoneStaysOne(_ s: String) { #expect(activities(s).count == 1, "\(s)") }
    @Test func twoActivitiesKeepTheirOwnNumbers() {
        let a = activities("ran 5 km in 30 minutes and did yoga for 20 minutes")
        #expect(a.map { $0.value } == [30, 20], "\(a)"); #expect(a.map { $0.fields["distance"] } == ["5 km", nil])
    }
}
