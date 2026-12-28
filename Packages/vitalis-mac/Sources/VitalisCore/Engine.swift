import Foundation
import KitCore
import KitLLM
import KitIPC
import VitalisSafety

/// Registers reminders with the system scheduler. The app implements this with UNUserNotificationCenter; tests use a fake.
public protocol NotificationScheduling: Sendable {
    func replaceAll(_ plans: [PlannedNotification])
}

public struct NoopScheduler: NotificationScheduling { public init() {}; public func replaceAll(_ plans: [PlannedNotification]) {} }

public enum Pref {
    public static let notifyDetails = "notify_details"        // "1": name the medicine or visit in notifications
    public static let suiteEnabled = "suite_enabled"          // "0": the kill switch for everything Jarvis can ask
    public static let region = "region"                      // helpline region ("IN", "OTHER" for no numbers); unset: the region of this Mac
}

/// The whole app minus the screens. The menu bar app and the terminal tool both drive this, so what the tests exercise is what runs.
public final class VitalisEngine: @unchecked Sendable {
    public static let ingestReplyDefault = "Proposal waiting in Vitalis."
    public let store: VitalisStore
    public let capture: CaptureService
    public let advisor: Advisor
    public let insights: Insights
    public let clock: KitCore.Clock
    public let timeZone: TimeZone
    let scheduler: NotificationScheduling
    let snapshotPath: String?
    private var service: SuiteService?
    public var onChange: (@Sendable () -> Void)?
    public var onOpenRequested: (@Sendable () -> Void)?

    /// `safety` nil: the rule engine with the helplines of the user's region.
    public init(dataDir: String, clock: KitCore.Clock = SystemClock(), timeZone: TimeZone = .current, safety: SafetyChecking? = nil,
                model: ModelExtracting?, scheduler: NotificationScheduling = NoopScheduler(), snapshotPath: String? = nil, advisorModel: AdvisorModel? = nil) throws {
        try AppPaths.ensureDir(dataDir)
        store = try VitalisStore(path: (dataDir as NSString).appendingPathComponent("vitalis.sqlite"))
        self.clock = clock; self.timeZone = timeZone; self.scheduler = scheduler
        self.snapshotPath = snapshotPath ?? (dataDir as NSString).appendingPathComponent("snapshot.json")
        let safety = safety ?? SafetyAdapter(region: { [store] in SafetyCopy.chosenRegion(setting: store.pref(Pref.region)) })
        capture = CaptureService(store: store, clock: clock, timeZone: timeZone, safety: safety, model: model)
        advisor = Advisor(store: store, clock: clock, timeZone: timeZone, safety: safety, model: advisorModel)
        insights = Insights(store: store, timeZone: timeZone)
        refreshSnapshot(); reschedule()
    }

    // MARK: capture and decisions
    public func submit(_ text: String) async -> CaptureResult {
        let r = await capture.capture(text)
        changed(); return r
    }
    public func accept(_ id: String, edited: Proposal? = nil) throws { try store.accept(proposalID: id, edited: edited, now: clock.now(), tz: timeZone.identifier); store.audit("accept", at: clock.now()); changed() }
    public func reject(_ id: String) throws { try store.reject(proposalID: id, now: clock.now()); store.audit("reject", at: clock.now()); changed() }
    /// Accepts every pending proposal except those the user should look at twice (model suggestions, guessed times, missing dates).
    @discardableResult
    public func acceptAllSafe() throws -> (accepted: Int, left: Int) {
        var accepted = 0, left = 0
        for p in try store.proposals(status: .pending, now: clock.now()) {
            let needsLook = p.origin == .model || p.target == .appointment || p.flags.contains("needs a date and time") || p.flags.contains("saved as a plain note")
            if needsLook { left += 1; continue }
            if (try? accept(p.id)) != nil { accepted += 1 } else { left += 1 }
        }
        return (accepted, left)
    }
    public func changed() { refreshSnapshot(); reschedule(); onChange?() }

    public var helplineRegion: String { SafetyCopy.chosenRegion(setting: store.pref(Pref.region)) }

    // MARK: Jarvis
    public var suiteEnabled: Bool { store.pref(Pref.suiteEnabled) != "0" }
    public func summary() -> SuiteSummary { SummaryBuilder.build(store: store, now: clock.now(), timeZone: timeZone) }
    /// With the kill switch off no snapshot is kept either: the fallback file must not outlive the switch.
    func refreshSnapshot() {
        guard let p = snapshotPath else { return }
        if suiteEnabled { try? SnapshotStore.write(summary(), path: p) } else { unlink(p) }
    }

    public func startService(socketPath: String? = nil, peerCheck: (@Sendable (pid_t) -> Bool)? = nil) throws {
        let svc = SuiteService(app: .vitalis, path: socketPath, now: { [clock] in clock.now() }, isEnabled: { [weak self] in self?.suiteEnabled ?? false }, peerCheck: peerCheck,
                               summary: { [weak self] in self?.summary() ?? SuiteSummary(app: .vitalis, generatedAt: Date(), headline: "unavailable") },
                               ingest: { [weak self] text in
                                   guard let self else { return "Vitalis is not available." }
                                   let r = await self.submit(text)
                                   if r.held, let m = r.messages.first {                    // fixed safety copy, never the user's words
                                       // The first line of the crisis card names no number, so its helplines go along.
                                       return ([m] + (m == SafetyCopy.crisisSupport ? SafetyCopy.crisisNumbers(region: self.helplineRegion) : [])).joined(separator: "\n")
                                   }
                                   if r.proposals.isEmpty { return r.notes.contains { $0.contains("already waiting") } ? Self.ingestReplyDefault : "Vitalis could not read that." }
                                   return Self.ingestReplyDefault
                               },
                               open: { [weak self] in self?.onOpenRequested?() })
        try svc.start(); service = svc
    }
    public func stopService() { service?.stop(); service = nil }

    // MARK: reminders
    public func reschedule() {
        let meds = (try? store.medications(activeOnly: true)) ?? []
        let appts = (try? store.appointments(upcomingFrom: clock.now(), includeDone: false)) ?? []
        scheduler.replaceAll(ReminderPlanner.plan(medications: meds, appointments: appts, now: clock.now(), showDetails: store.pref(Pref.notifyDetails) == "1"))
    }

    /// One tap: "I took it".
    public func logMedicineTaken(_ m: Medication) throws {
        try store.addEntry(Entry(kind: .medicationTaken, at: clock.now(), tz: timeZone.identifier, text: "Marked \(m.name) as taken", fields: ["name": m.name, "dose": m.dose]))
        changed()
    }

    public static func makeAdvisorModel(environment: [String: String] = ProcessInfo.processInfo.environment) -> AdvisorModel? {
        if environment["VITALIS_NO_MODEL"] == "1" { return nil }
        guard let c = LLMConfig.loadChecked(environment: environment, envFileVariable: "VITALIS_ENV_FILE").config else { return nil }
        return LLMAdvisor(config: c)
    }
    public func ask(_ question: String) async -> AdvisorAnswer { await advisor.ask(question) }
    public static func makeModel(environment: [String: String] = ProcessInfo.processInfo.environment) -> (ModelExtracting?, note: String?) {
        if environment["VITALIS_NO_MODEL"] == "1" { return (nil, "model disabled by VITALIS_NO_MODEL") }
        let r = LLMConfig.loadChecked(environment: environment, envFileVariable: "VITALIS_ENV_FILE")
        guard let c = r.config else { return (nil, r.note ?? "no model configured") }
        return (LLMExtractor(config: c), r.note)
    }
}
