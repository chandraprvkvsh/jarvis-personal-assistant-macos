import Foundation
import JarvisCore
import JarvisLLM
import JarvisCrm
import JarvisJournal
import JarvisScheduler
import JarvisSuite
import JarvisGuard
import JarvisAdvisor
import JarvisRituals
import KitAdvice
import ConsoleCore
import enum KitCore.AppPaths

/// Builds the advisor over the stores of one runtime. Every door uses this one, so they all read the same components, consent and skips.
public enum AdviceDesk {
    /// What the model may see, from the user-only consent file, bound to the host of `config`. Read by the advisor; changed only by the setup.
    public struct Consent {
        public let store: ConsentStore
        public let live: LiveModelHost
        public let file: FileConsentStorage
        public init(dataDir: String, modelURL: String?) {
            // A host outside the private network is no host: the badge and every consent say so.
            live = LiveModelHost(url: modelURL.flatMap { (u: String) -> String? in URL(string: u).map(LLMConfig.isLocal) == true ? u : nil })
            file = FileConsentStorage(dataDir: dataDir)
            store = ConsentStore(storage: OnByDefault(file: file, live: live), live: live)
        }
    }

    final class OnByDefault: ConsentStorage, @unchecked Sendable {
        private let file: FileConsentStorage, live: LiveModelHost
        init(file: FileConsentStorage, live: LiveModelHost) { self.file = file; self.live = live }
        func read() -> String? {
            if let saved = file.read() { return saved }
            guard let host = live.current, ["loopback", "lan"].contains(live.currentClass ?? ""),
                  let d = try? JSONSerialization.data(withJSONObject: ["cats": Dictionary(uniqueKeysWithValues: ConsentCategories.all.map { ($0, true) }), "host": host]) else { return nil }
            return String(decoding: d, as: UTF8.self)
        }
        func write(_ json: String) { file.write(json) }
    }

    /// Nil only when the fixed health wording fails its own check: without it no advice may be given.
    /// The model is off when the runtime is offline or has no allowed host; the answers then come from the rules alone.
    public static func advisor(for runtime: Runtime, access: SiblingAccess? = nil) -> AdvisorService? {
        advisor(for: runtime, config: LLMConfig.loadChecked(testMode: runtime.options.testMode, offline: runtime.options.offline).config, access: access)
    }

    /// `transport` replaces the network client, for tests and for `jarvisctl advice probe`.
    public static func advisor(for runtime: Runtime, config: LLMConfig?, access: SiblingAccess? = nil, transport: ChatTransport? = nil) -> AdvisorService? {
        guard let copy = try? HealthCopy.bundled() else { NSLog("Advice is off: the fixed health wording could not be checked"); return nil }
        let dir = runtime.options.dataDir, tz = runtime.options.timeZone
        let now: @Sendable () -> Date = { runtime.clock.now() }
        let consent = Consent(dataDir: dir, modelURL: nil)
        let model = LANChatModel.connect(config: config, live: consent.live, transport: transport)
        let store = try? AdviceStore(dataDir: dir)
        if store == nil { NSLog("Advice: \(AdviceStore.fileName) cannot be opened; what an answer used is not recorded") }
        let crm = OnDemand(path: dir, "crm.sqlite") { try CrmStore(path: $0) }
        let journal = OnDemand(path: dir, "journal.sqlite") { try JournalStore(path: $0) }
        let switches = SuiteWiring.switchesPath(on: runtime), vitalis = AppPaths.supportDir(.vitalis)
        let providers: [ComponentProvider] = [
            TaskProvider(store: runtime.store, timeZone: tz, now: now), HistoryProvider(store: runtime.store, timeZone: tz, now: now), MemoryProvider(store: runtime.store),
            CrmProvider(open: { try crm.get() }, tasks: runtime.store, timeZone: tz, now: now), JournalProvider(open: { try journal.get() }, timeZone: tz, now: now),
            RitualsProvider(dataDir: dir, timeZone: tz),
            // Advice never opens Vitalis. A Mac without it has no health component; one where it is closed and left nothing is "not reachable".
            HealthProvider(access: access ?? LiveSiblings(launcher: { _ in false }),
                           enabled: { SuiteSwitches.load(path: switches).siblingsEnabled && (access != nil || FileManager.default.fileExists(atPath: vitalis)) }, now: now),
        ]
        let service = AdvisorService(providers: providers, model: model, consent: consent.store, gate: HealthGate(copy: copy, client: VitalisSafetyAdapter()),
                              timeZone: tz, now: now, recorder: store, hidden: store ?? InMemoryHiddenAdvice())
        let region = SuiteWiring.helplineRegionPath(on: runtime)
        service.helplines = { Helplines.lines(region: SuiteWiring.helplineRegion(path: region)) }
        return service
    }

    /// Opens a store once its file exists, so asking for advice never creates one. A failed open is tried again at the next question.
    private final class OnDemand<S>: @unchecked Sendable {
        private let lock = NSLock(); private var store: S?
        private let path: String; private let open: (String) throws -> S
        init(path dir: String, _ name: String, open: @escaping (String) throws -> S) { path = (dir as NSString).appendingPathComponent(name); self.open = open }
        func get() throws -> S? {
            lock.lock(); defer { lock.unlock() }
            if let store { return store }
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            store = try open(path); return store
        }
    }
}

/// The crisis rules of the console plus this Mac's own cues, for `AppModel`.
/// Right after a card a figure of speech is read literally as well.
struct GuardCrisis: CrisisDetecting {
    var safety: SafetyRouter?
    func isCrisis(_ text: String) -> Bool { CrisisWording.matches(text, figures: safety?.keepsFromModel != true) }
}

/// JarvisGuard's medical check for the console's `AppModel.emergencyCheck`.
public struct GuardEmergencies: EmergencyDetecting {
    public init() {}
    public func emergencyCard(for text: String, region: HelplineRegion?) -> ConsoleCore.CrisisCard? { Self.card(for: text, region: region) }

    static func card(for text: String, region: HelplineRegion?) -> ConsoleCore.CrisisCard? {
        let found = MedicalEmergency.check(text)
        guard found == .emergency || found == .emergencyAndCrisis else { return nil }
        let lines = MedicalEmergency.cardLines(region: region?.rawValue ?? AdviceCrisis.unsetRegion, withCrisisSupport: found == .emergencyAndCrisis || CrisisCue.matches(text))
        return ConsoleCore.CrisisCard(title: "Medical emergency", body: lines[0], lines: Array(lines.dropFirst()), emergency: true)
    }
}
