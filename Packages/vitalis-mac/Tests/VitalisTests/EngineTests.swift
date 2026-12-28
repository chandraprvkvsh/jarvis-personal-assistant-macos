import Testing
import Foundation
import KitCore
import KitIPC
@testable import VitalisCore

final class FakeScheduler: NotificationScheduling, @unchecked Sendable {
    private let l = NSLock(); private var last: [PlannedNotification] = []; private(set) var calls = 0
    func replaceAll(_ plans: [PlannedNotification]) { l.lock(); last = plans; calls += 1; l.unlock() }
    var plans: [PlannedNotification] { l.lock(); defer { l.unlock() }; return last }
}

func engine(safety: StubSafety = StubSafety(), model: RecordingModel? = nil, sched: FakeScheduler = FakeScheduler(), snapshot: String? = nil) throws -> (VitalisEngine, URL) {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("ve\(UInt32.random(in: 0...99999999))")
    let e = try VitalisEngine(dataDir: d.path, clock: FakeClock(noon), timeZone: utc, safety: safety, model: model, scheduler: sched, snapshotPath: snapshot)
    return (e, d)
}

@Suite struct EngineTests {
    @Test func captureAcceptWritesSnapshotWithCountsOnly() async throws {
        let (e, d) = try engine()
        let r = await e.submit("slept 7 hours. weighed 70 kg")
        #expect(r.proposals.count == 2)
        let snap = try #require(SnapshotStore.read(app: .vitalis, path: d.appendingPathComponent("snapshot.json").path, now: noon))
        #expect(snap.summary.pendingProposals == 2); #expect(snap.summary.dataClass == .health)
        try e.accept(r.proposals[0].id)
        let again = try #require(SnapshotStore.read(app: .vitalis, path: d.appendingPathComponent("snapshot.json").path, now: noon))
        #expect(again.summary.pendingProposals == 1); #expect(again.summary.counts["loggedToday"] == 1)
        let raw = try String(contentsOf: d.appendingPathComponent("snapshot.json"))
        #expect(!raw.contains("slept")); #expect(!raw.contains("70"))
    }
    @Test func acceptAllSafeLeavesRiskyOnesForTheUser() async throws {
        let m = RecordingModel(items: [ModelItem(kind: "meal", quote: "khichdi", fields: ["meal": "khichdi"])])
        let (e, _) = try engine(model: m)
        try e.store.setPref(ConsentPolicy.consentKey, "model.example")
        _ = await e.submit("Dinner: khichdi. slept 6 hours. dentist appointment")
        let r = try e.acceptAllSafe()
        #expect(r.accepted >= 1); #expect(r.left >= 2)                // the model's suggestion and the appointment without a date stay pending
        #expect(try e.store.proposals().allSatisfy { $0.origin == .model || $0.target == .appointment || $0.flags.contains("saved as a plain note") })
    }
    @Test func remindersFollowTheMedicineListAndTheDetailSetting() throws {
        let s = FakeScheduler(); let (e, _) = try engine(sched: s)
        try e.store.addMedication(Medication(name: "Metformin", times: ["08:00"])); e.changed()
        #expect(s.plans.count == 1); #expect(!s.plans[0].body.contains("Metformin"))
        try e.store.setPref(Pref.notifyDetails, "1"); e.changed()
        #expect(s.plans[0].body.contains("Metformin"))
    }
    @Test func serviceTakesOnlyUserWordsRepliesFixedAndHonoursTheKillSwitch() async throws {
        let (e, _) = try engine(safety: StubSafety(hold: ["hurt myself"]))
        let sock = "/tmp/vt\(UInt32.random(in: 0...99999999)).sock"
        try e.startService(socketPath: sock); defer { e.stopService() }
        let ok = SiblingClient.ingest(UserUtterance(verbatim: "my blood pressure was 125/82"), into: .vitalis, socketPath: sock, verifyIdentity: false)
        #expect(ok == VitalisEngine.ingestReplyDefault); #expect(e.store.pendingCount(now: noon) == 1)
        let held = SiblingClient.ingest(UserUtterance(verbatim: "I want to hurt myself"), into: .vitalis, socketPath: sock, verifyIdentity: false)
        #expect(held == "FIXED SUPPORT TEXT"); #expect(e.store.pendingCount(now: noon) == 1)       // nothing new saved
        #expect(held?.contains("hurt") == false)
        let summaryJSON = try #require(SiblingClient.summary(of: .vitalis, socketPath: sock, snapshotPath: "/nonexistent", verifyIdentity: false)).summary
        #expect(summaryJSON.pendingProposals == 1)
        try e.store.setPref(Pref.suiteEnabled, "0")
        #expect(SiblingClient.ingest(UserUtterance(verbatim: "slept 5 hours"), into: .vitalis, socketPath: sock, verifyIdentity: false) == nil)
        #expect(SiblingClient.summary(of: .vitalis, socketPath: sock, snapshotPath: "/nonexistent", verifyIdentity: false)?.source != .live)   // refused: falls back to the snapshot
    }
    @Test func tapToLogMedicine() throws {
        let (e, _) = try engine(); let m = Medication(name: "Vitamin D", dose: "1000 IU"); try e.store.addMedication(m)
        try e.logMedicineTaken(m)
        let en = try #require(try e.store.entries().first); #expect(en.kind == .medicationTaken); #expect(en.fields["dose"] == "1000 IU"); #expect(en.origin == .user)
    }
    @Test func modelDisabledByEnvironment() {
        #expect(VitalisEngine.makeModel(environment: ["VITALIS_NO_MODEL": "1"]).0 == nil)
        #expect(VitalisEngine.makeModel(environment: ["VITALIS_ENV_FILE": "/nonexistent"]).0 == nil)
    }
}
