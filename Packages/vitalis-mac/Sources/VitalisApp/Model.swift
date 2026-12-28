import Foundation
import SwiftUI
import VitalisCore

@MainActor
final class VitalisModel: ObservableObject {
    let engine: VitalisEngine
    let modelHost: String?
    let modelNote: String?
    @Published var banner: String?
    @Published var tab = Tab.log
    @Published var proposals: [Proposal] = []
    @Published var entries: [Entry] = []
    @Published var meds: [Medication] = []
    @Published var appts: [Appointment] = []
    @Published var today: DaySummary?
    @Published var trends: Trends?
    @Published var safetyMessages: [String] = []
    @Published var notes: [String] = []
    @Published var busy = false
    @Published var consentHost: String?
    @Published var modelDisabled = false
    @Published var notifyDetails = false
    @Published var jarvisAccess = true
    @Published var answer: AdvisorAnswer?
    @Published var advisorModelOn = false
    /// "" follows the region of this Mac.
    @Published var helplineRegion = ""

    init(engine: VitalisEngine, modelHost: String?, modelNote: String?) { self.engine = engine; self.modelHost = modelHost; self.modelNote = modelNote; refresh() }

    func refresh() {
        let s = engine.store
        proposals = (try? s.proposals()) ?? []
        entries = (try? s.entries(limit: 300)) ?? []
        meds = (try? s.medications()) ?? []
        appts = (try? s.appointments()) ?? []
        today = try? engine.insights.today(now: engine.clock.now())
        trends = try? engine.insights.trends(now: engine.clock.now())
        consentHost = s.pref(ConsentPolicy.consentKey)
        modelDisabled = s.pref(ConsentPolicy.disabledKey) == "1"
        notifyDetails = s.pref(Pref.notifyDetails) == "1"
        jarvisAccess = engine.suiteEnabled
        helplineRegion = s.pref(Pref.region) ?? ""
        advisorModelOn = s.pref(Advisor.enabledKey) == "1"
    }

    /// Jarvis asked for the window: when something waits for a click, that page comes first. Nothing is saved or discarded here.
    func showWaiting() { refresh(); if !proposals.isEmpty { tab = .log } }

    func submit(_ text: String) {
        guard !text.trimmed.isEmpty, !busy else { return }
        busy = true
        Task {
            let r = await engine.submit(text)
            safetyMessages = r.messages; notes = r.notes; busy = false; refresh()
        }
    }
    func ask(_ question: String) {
        guard !question.trimmed.isEmpty, !busy else { return }
        busy = true
        Task { answer = await engine.ask(question); busy = false }
    }
    func accept(_ p: Proposal) { do { try engine.accept(p.id); banner = nil } catch { banner = "Could not save that: \(error)" }; refresh() }
    func reject(_ p: Proposal) { try? engine.reject(p.id); refresh() }
    func acceptAllSafe() { if let r = try? engine.acceptAllSafe() { banner = "Saved \(r.accepted). \(r.left) need a look from you." }; refresh() }
    func set(_ key: String, _ v: String?) { try? engine.store.setPref(key, v); engine.changed(); refresh() }
    func delete(_ e: Entry) { try? engine.store.deleteEntry(id: e.id); engine.changed(); refresh() }
    func taken(_ m: Medication) { try? engine.logMedicineTaken(m); banner = "Logged \(m.name) as taken."; refresh() }
    func save(_ m: Medication) { do { try engine.store.addMedication(m); engine.changed() } catch { banner = "\(error)" }; refresh() }
    func update(_ m: Medication) { try? engine.store.updateMedication(m); engine.changed(); refresh() }
    func remove(_ m: Medication) { try? engine.store.deleteMedication(id: m.id); engine.changed(); refresh() }
    func save(_ a: Appointment) { try? engine.store.addAppointment(a); engine.changed(); refresh() }
    func update(_ a: Appointment) { try? engine.store.updateAppointment(a); engine.changed(); refresh() }
    func remove(_ a: Appointment) { try? engine.store.deleteAppointment(id: a.id); engine.changed(); refresh() }
    func eraseEverything() { try? engine.store.eraseEverything(); engine.changed(); banner = "Everything was erased."; refresh() }
}
