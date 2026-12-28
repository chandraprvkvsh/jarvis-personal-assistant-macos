import Foundation
import Testing
@testable import VitalisCore

struct SpokenNumbersTests {
    @Test(arguments: [
        ("I slept six hours", EntryKind.sleep, 6.0), ("slept six and a half hours", .sleep, 6.5), ("slept seven point five hours last night", .sleep, 7.5), ("slept from eleven to six", .sleep, 7),
        ("ran for twenty-eight minutes", .activity, 28), ("walked for half an hour", .activity, 30), ("yoga for an hour and a half", .activity, 90),
        ("blood pressure one twenty over eighty", .measurement, 120), ("BP was one hundred and thirty five over eighty five", .measurement, 135),
        ("my weight is seventy two kilos", .measurement, 72), ("pulse was sixty eight", .measurement, 68), ("headache, six out of ten", .symptom, 6),
    ]) func aSpokenNumberIsRead(_ c: (String, EntryKind, Double)) {
        let d = RuleParser.parse(c.0).first { $0.entryKind == c.1 }
        #expect(d?.value == c.2, "\(c.0): \(RuleParser.parse(c.0))"); #expect(d?.clause == c.0, "the words stay as said")
    }
    @Test func distanceAndTimeOfARun() {
        let d = RuleParser.parse("I ran five k this morning in twenty-eight minutes")[0]
        #expect(d.fields["distance"] == "5 km" && d.value == 28, "\(d)")
        #expect(RuleParser.parse("ran five and a half kilometres")[0].fields["distance"] == "5.5 kilometres")
    }
    @Test(arguments: ["had two parathas and chai", "one two three hours", "two three hours of nothing", "the one over there", "twenty hundred minutes"])
    func whatIsNoClearNumberStays(_ s: String) { #expect(SpokenNumbers.digits(in: s) == s) }
    @Test func digitsGiveTheSameAsBefore() {
        for s in ["slept 6 hours, BP 120/80", "ran 5 km in 28 minutes"] { #expect(SpokenNumbers.digits(in: s) == s) }
    }
    @Test func aLongTextIsQuick() {
        let t = Date(); _ = SpokenNumbers.digits(in: String(repeating: "one hundred and ", count: 300)); #expect(Date().timeIntervalSince(t) < 2)
    }
}
