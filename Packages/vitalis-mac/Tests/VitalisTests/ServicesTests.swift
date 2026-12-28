import Testing
import Foundation
import KitIPC
@testable import VitalisCore

let utc = TimeZone(identifier: "UTC")!
let noon = Date(timeIntervalSince1970: 1_800_000_000)     // fixed instant

@Suite struct InsightsTests {
    @Test func todayCountsAndSevenDayTrends() throws {
        let s = try memStore()
        try s.addMedication(Medication(name: "Vitamin D", times: ["08:00"]))
        for i in 0..<3 {
            try s.addEntry(Entry(kind: .sleep, at: noon.addingTimeInterval(Double(-i) * 86400), tz: "UTC", text: "s", value: Double(6 + i), unit: "h"))
        }
        try s.addEntry(Entry(kind: .measurement, at: noon, tz: "UTC", text: "bp", fields: ["measure": "blood pressure", "systolic": "130", "diastolic": "85"], value: 130, unit: "mmHg"))
        try s.addEntry(Entry(kind: .measurement, at: noon.addingTimeInterval(-3600), tz: "UTC", text: "bp", fields: ["measure": "blood pressure", "systolic": "118", "diastolic": "76"], value: 118, unit: "mmHg"))
        try s.addEntry(Entry(kind: .medicationTaken, at: noon, tz: "UTC", text: "t", fields: ["name": "vitamin d"]))
        let ins = Insights(store: s, timeZone: utc)
        let t = try ins.trends(now: noon)
        #expect(t.sleepAverage == 7.0); #expect(t.bpRange?.min == "118/76"); #expect(t.bpRange?.max == "130/85")
        #expect(t.dosesLogged == 1); #expect(t.dosesScheduled == 7)
        let d = try ins.today(now: noon)
        #expect(d.byKind[.measurement] == 2); #expect(d.medicinesTaken == ["vitamin d"])
    }
    @Test func emptyStoreHasNoTrendsAndNoCrash() throws {
        let t = try Insights(store: try memStore(), timeZone: utc).trends(now: noon)
        #expect(t.sleepAverage == nil); #expect(t.bpRange == nil)
    }
}

@Suite struct SummaryTests {
    @Test func summaryHasCountsAndOnlyFlaggedItemsWithNeutralTitles() throws {
        let s = try memStore()
        try s.addMedication(Medication(name: "SecretMedicineName", times: ["09:00"], shareWithJarvis: true))
        try s.addMedication(Medication(name: "NotShared", times: ["10:00"]))
        try s.addAppointment(Appointment(title: "Cardiologist", at: noon.addingTimeInterval(86400), shareWithJarvis: true))
        try s.addAppointment(Appointment(title: "Private clinic visit", at: noon.addingTimeInterval(86400)))
        try s.addEntry(Entry(kind: .lab, at: noon, text: "LDL 130", fields: ["test": "ldl", "value_as_printed": "130"]))
        let sum = SummaryBuilder.build(store: s, now: noon, timeZone: utc)
        let json = try sum.json()
        #expect(sum.dataClass == .health); #expect(sum.counts["loggedToday"] == 1)
        #expect(sum.items.count == 2)
        for secret in ["SecretMedicineName", "NotShared", "Private clinic", "LDL", "130"] { #expect(!json.contains(secret), "leaked \(secret)") }
        #expect(json.contains("Cardiologist"))      // the user flagged this one
    }
}

@Suite struct ReminderPlannerTests {
    @Test func neutralWordingByDefaultAndNamesOnlyWhenAsked() {
        let m = Medication(name: "Metformin", times: ["08:00", "20:00"])
        let neutral = ReminderPlanner.plan(medications: [m], appointments: [], now: noon, showDetails: false)
        #expect(neutral.count == 2); #expect(neutral.allSatisfy { !$0.body.contains("Metformin") && $0.daily != nil })
        let named = ReminderPlanner.plan(medications: [m], appointments: [], now: noon, showDetails: true)
        #expect(named[0].body.contains("Metformin"))
    }
    @Test func appointmentsGetADayBeforeAndAnHourBeforeOnlyIfInTheFuture() {
        let a = Appointment(title: "Dentist", at: noon.addingTimeInterval(2 * 3600))
        let p = ReminderPlanner.plan(medications: [], appointments: [a], now: noon, showDetails: false)
        #expect(p.count == 1); #expect(p[0].at == noon.addingTimeInterval(3600))        // the day-before time has passed
        #expect(ReminderPlanner.plan(medications: [], appointments: [Appointment(title: "x", at: noon.addingTimeInterval(-60))], now: noon, showDetails: false).isEmpty)
    }
    @Test func neverMoreThanTheSystemAllows() {
        let ms = (0..<20).map { Medication(name: "m\($0)", times: ["01:00", "02:00", "03:00", "04:00"]) }
        #expect(ReminderPlanner.plan(medications: ms, appointments: [], now: noon, showDetails: false).count == ReminderPlanner.maxPending)
    }
}

@Suite struct ExportTests {
    @Test func jsonIsCompleteAndValid() throws {
        let s = try memStore()
        let e = Entry(kind: .note, at: noon, tz: "UTC", text: "hello"); try s.addEntry(e); try s.deleteEntry(id: e.id)
        try s.addMedication(Medication(name: "X")); try s.addAppointment(Appointment(title: "Y", at: noon))
        let obj = try #require(JSONSerialization.jsonObject(with: Exporter.json(store: s)) as? [String: Any])
        #expect((obj["entries"] as? [[String: Any]])?.count == 1)          // the deleted row is kept in a backup
        #expect((obj["medications"] as? [Any])?.count == 1); #expect((obj["appointments"] as? [Any])?.count == 1)
    }
    @Test func csvDefusesFormulasAndQuotes() throws {
        let s = try memStore()
        try s.addEntry(Entry(kind: .note, at: noon, tz: "UTC", text: "x", fields: ["text": "=HYPERLINK(\"http://bad\")"]))
        try s.addEntry(Entry(kind: .note, at: noon.addingTimeInterval(1), tz: "UTC", text: "x", fields: ["text": "+cmd|' /C calc'!A0"]))
        let csv = try Exporter.csv(store: s, timeZone: utc)
        #expect(!csv.contains(",\"=")); #expect(!csv.contains(",\"+")); #expect(csv.contains("'=HYPERLINK"))
    }
    @Test func markdownStatesItIsNotAdviceAndGroupsByKind() throws {
        let s = try memStore()
        try s.addEntry(Entry(kind: .sleep, at: noon, tz: "UTC", text: "s", value: 6, unit: "h"))
        let md = try Exporter.markdown(store: s, from: noon.addingTimeInterval(-86400), to: noon.addingTimeInterval(86400), timeZone: utc)
        #expect(md.contains("not medical advice")); #expect(md.contains("## Sleep")); #expect(md.contains("slept 6 hours"))
    }
}
