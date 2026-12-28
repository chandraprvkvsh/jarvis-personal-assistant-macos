import Testing
import Foundation
@testable import VitalisCore
import KitStore

func memStore() throws -> VitalisStore { try VitalisStore(path: ":memory:") }
let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Suite struct StoreTests {
    @Test func userEntryRoundTrips() throws {
        let s = try memStore()
        try s.addEntry(Entry(kind: .sleep, at: t0, text: "slept 6 hours", fields: ["note": "restless"], value: 6, unit: "h"))
        let e = try #require(try s.entries().first)
        #expect(e.kind == .sleep); #expect(e.value == 6); #expect(e.fields["note"] == "restless"); #expect(e.origin == .user)
    }
    @Test func rulesAndModelRowsCannotBeWrittenDirectly() throws {
        let s = try memStore()
        #expect(throws: VitalisError.self) { try s.addEntry(Entry(kind: .note, at: t0, text: "x", origin: .model)) }
        // and the database itself refuses, even if code went around the guard
        #expect(throws: (any Error).self) { try s.insert(Entry(kind: .note, at: t0, text: "x", origin: .rules)) }
        #expect(try s.entries().isEmpty)
    }
    @Test func acceptTurnsAProposalIntoARecordOnce() throws {
        let s = try memStore()
        let p = Proposal(batch: "b", createdAt: t0, sourceText: "bp 120/80", target: .entry, entryKind: .measurement, at: t0,
                         fields: ["systolic": "120", "diastolic": "80"], origin: .rules)
        try s.addProposals([p])
        #expect(s.pendingCount(now: t0) == 1)
        _ = try s.accept(proposalID: p.id, now: t0)
        let e = try #require(try s.entries().first)
        #expect(e.origin == .rules); #expect(e.proposalID == p.id); #expect(e.text == "bp 120/80")
        #expect(throws: VitalisError.notPending) { _ = try s.accept(proposalID: p.id, now: t0) }
        #expect(s.pendingCount(now: t0) == 0)
    }
    @Test func rejectedAndExpiredProposalsCannotBeAccepted() throws {
        let s = try memStore()
        let a = Proposal(batch: "b", createdAt: t0, sourceText: "a", target: .entry, entryKind: .note, at: t0, origin: .model)
        let b = Proposal(batch: "b", createdAt: t0, sourceText: "b", target: .entry, entryKind: .note, at: t0, origin: .model)
        try s.addProposals([a, b])
        try s.reject(proposalID: a.id, now: t0)
        #expect(throws: VitalisError.notPending) { _ = try s.accept(proposalID: a.id, now: t0) }
        let later = t0.addingTimeInterval(73 * 3600)
        #expect(throws: VitalisError.expired) { _ = try s.accept(proposalID: b.id, now: later) }
        #expect(try s.proposals(status: .pending, now: later).isEmpty)
        #expect(try s.entries().isEmpty)
    }
    @Test func editedFieldsAreWhatIsSaved() throws {
        let s = try memStore()
        let p = Proposal(batch: "b", createdAt: t0, sourceText: "weight 72", target: .entry, entryKind: .measurement, at: t0, fields: ["measure": "weight"], value: 72, unit: "kg", origin: .rules)
        try s.addProposals([p])
        var e = p; e.value = 71.5
        _ = try s.accept(proposalID: p.id, edited: e, now: t0)
        #expect(try s.entries().first?.value == 71.5)
    }
    @Test func appointmentNeedsADateAndMedicationTimesAreValidated() throws {
        let s = try memStore()
        let p = Proposal(batch: "b", createdAt: t0, sourceText: "dentist", target: .appointment, fields: ["title": "Dentist"], origin: .rules)
        try s.addProposals([p])
        #expect(throws: VitalisError.self) { _ = try s.accept(proposalID: p.id, now: t0) }
        #expect(try s.proposal(id: p.id)?.status == .pending)               // the failed accept rolled back
        #expect(throws: VitalisError.self) { try s.addMedication(Medication(name: "x", times: ["25:99"])) }
        try s.addMedication(Medication(name: "Vitamin D", times: ["08:00", "20:30"]))
        #expect(try s.medications().first?.times == ["08:00", "20:30"])
    }
    @Test func softDeleteRestoreAndErase() throws {
        let s = try memStore()
        let e = Entry(kind: .mood, at: t0, text: "ok", value: 3)
        try s.addEntry(e)
        try s.deleteEntry(id: e.id); #expect(try s.entries().isEmpty); #expect(try s.entries(includeDeleted: true).count == 1)
        try s.restoreEntry(id: e.id); #expect(try s.entries().count == 1)
        try s.eraseEverything(); #expect(try s.entries(includeDeleted: true).isEmpty)
    }
    @Test func auditKeepsKindsNotText() throws {
        let s = try memStore(); s.audit("capture", String(repeating: "x", count: 500))
        #expect(s.auditKinds() == ["capture"])
        let detail = try s.db.query("SELECT detail FROM audit") { $0.string(0) }
        #expect(detail.first??.count == 200)
    }
    @Test func filePermissionsAreOwnerOnly() throws {
        let d = NSTemporaryDirectory() + "vt\(UInt32.random(in: 0...999999))"; let p = d + "/v.sqlite"
        _ = try VitalisStore(path: p)
        let m = (try FileManager.default.attributesOfItem(atPath: p)[.posixPermissions] as? NSNumber)?.intValue
        #expect(m == 0o600)
    }
}
