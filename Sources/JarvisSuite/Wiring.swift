import Foundation
import JarvisCore
import JarvisScheduler
import JarvisGuard
import JarvisCrm
import JarvisJournal
import JarvisJournal
import KitIPC
import enum KitCore.SuiteApp
import enum KitCore.AppPaths
import enum KitCore.DataClass

/// Starts a sibling app in the background (no window stealing). Returns false when it is not installed or launching is switched off.
public enum AppLauncher {
    public static func path(for app: SuiteApp) -> String? {
        for base in [("~/Applications" as NSString).expandingTildeInPath, "/Applications"] {
            let p = (base as NSString).appendingPathComponent(app.bundleName + ".app")
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return nil
    }
    public static func launch(_ app: SuiteApp) async -> Bool {
        if ProcessInfo.processInfo.environment["JARVIS_NO_LAUNCH"] == "1" { return false }
        guard let p = path(for: app) else { return false }
        return await QuietProcess.run("/usr/bin/open", ["-g", "-j", p], limit: 10) == 0      // behind everything, and hidden
    }
}

/// What the "my day" window shows for another app. Shown on screen only; never spoken in detail, never sent to a model.
public struct SuiteCard: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var headline: String
    public var lines: [String]
    public var note: String?
    public var isHealth: Bool
}

public enum SuiteWiring {
    public static func switchesPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        (AppPaths.supportDir(.jarvis, environment: environment) as NSString).appendingPathComponent("suite.json")
    }

    /// The switches of this runtime. One in test mode never reads or writes the user's file, also when nobody set the folder.
    public static func switchesPath(on runtime: Runtime) -> String {
        guard runtime.options.testMode, (ProcessInfo.processInfo.environment["JARVIS_SUITE_HOME"] ?? "").isEmpty else { return switchesPath() }
        return switchesPath(environment: ["JARVIS_SUITE_HOME": (runtime.options.dataDir as NSString).appendingPathComponent("suite")])
    }

    /// The user's helpline region, one word ("IN", "US", "OTHER" for no numbers) in a file next to `suite.json`. Without it the region of this Mac counts.
    public static func helplineRegionPath(on runtime: Runtime) -> String {
        ((switchesPath(on: runtime) as NSString).deletingLastPathComponent as NSString).appendingPathComponent("helpline-region.txt")
    }
    public static func helplineRegion(path: String) -> String { Helplines.region(setting: try? String(contentsOfFile: path, encoding: .utf8)) }

    /// A test run gets an empty suite folder of its own unless the script names one, so it can never reach the user's Vitalis.
    /// Call before anything else at every door that has a test mode.
    public static func isolateTestRun(dataDir: String) {
        guard (ProcessInfo.processInfo.environment["JARVIS_SUITE_HOME"] ?? "").isEmpty else { return }
        setenv("JARVIS_SUITE_HOME", (dataDir as NSString).appendingPathComponent("suite"), 1)
    }

    /// What the app keeps after install, so the window can ask for the deals card.
    public struct Handles: Sendable { public let crmLines: @Sendable () async -> [String] }

    /// Puts the suite router in front of the model for this runtime. `allowLaunch` is false in test runs, so a test never starts a real app.
    /// `before` is asked after the crisis and health steps and before the deals and journal commands; `extra` after them.
    /// `ahead` is asked after the crisis step and before the health step: for routers that leave everything medical alone themselves.
    /// `modules: false` when `extra` brings its own deals and journal commands (`JarvisTurn.LogRouter`).
    @discardableResult
    public static func install(on runtime: Runtime, allowLaunch: Bool, showDay: @escaping @Sendable () async -> Void = {},
                               access: SiblingAccess? = nil, ahead: [UtteranceRouter] = [], before: [UtteranceRouter] = [], extra: [UtteranceRouter] = [], modules: Bool = true) -> Handles {
        let acc = access ?? LiveSiblings(launcher: { app in allowLaunch ? await AppLauncher.launch(app) : false })
        let tz = runtime.options.timeZone
        let path = switchesPath(on: runtime), regionPath = helplineRegionPath(on: runtime)
        let crm = crmRouter(for: runtime), journal = journalRouter(for: runtime)
        let facts: @Sendable (OtherWork?) async -> [String] = { await reviewFacts(runtime: runtime, crm: crm, journal: journal, other: $0) }
        let router = SuiteRouter(ahead: ahead, access: acc, switches: { SuiteSwitches.load(path: path) },
                                 upcoming: { days in await upcomingTitles(runtime: runtime, days: days, timeZone: tz) },
                                 overdue: { await runtime.daySummary().overdue.count },
                                 showDay: showDay, now: { runtime.clock.now() }, extra: before + (modules ? [crm, journal] : []) + extra, reviewFacts: facts, briefFacts: { await crm.get()?.card() ?? [] },
                                 region: { helplineRegion(path: regionPath) })
        // The safety router is always first: crisis wording and over-long turns stop there, whatever door they came through.
        runtime.routers = [SafetyRouter(now: { runtime.clock.now() }, laterCrisisCheck: CrisisCue.matches), router]
        return Handles(crmLines: { await crm.card() })
    }

    /// The week in numbers, computed by code from the stores. No model writes any of it.
    static func reviewFacts(runtime: Runtime, crm: LazyRouter<CrmRouter>, journal: LazyRouter<JournalRouter>, other: OtherWork? = nil) async -> [String] {
        let now = runtime.clock.now(); let since = now.addingTimeInterval(-7 * 86400)
        let all = (try? await runtime.store.allTasks()) ?? []
        let done = all.filter { $0.status == .done && ($0.completedAt ?? .distantPast) >= since }
        let open = all.filter { $0.status == .open }
        let overdue = open.filter { ($0.effectiveDue ?? .distantFuture) < now }
        let slipped = open.filter { $0.slipCount >= 2 }.sorted { $0.slipCount > $1.slipCount }
        // One count over both lists: "0 open" while Momentum has three is not true.
        let there = other.flatMap { $0.note == nil ? $0 : nil }, finished = done.sorted { ($0.completedAt ?? now) > ($1.completedAt ?? now) }.map(\.title) + (there?.doneTitles ?? [])
        var lines = ["Last 7 days: \(done.count + (there?.done ?? 0)) done, \(open.count + (there?.open ?? 0)) open, \(overdue.count + (there?.overdue ?? 0)) overdue."]
        if !finished.isEmpty { lines.append("You finished: \(OtherWork.some(finished)).") }
        if let t = there { if t.done == nil { lines.append("What you finished in Momentum is not counted, because its connection to me is an older one.") }; if !t.tasks.isEmpty { lines.append("Still open in Momentum: \(OtherWork.some(t.tasks.map(\.line))).") } }
        if let s = slipped.first { lines.append("Most slipped: \(s.title), \(s.slipCount) times. Do it or delete it.") }
        if let f = crm.get() {
            if let p = try? f.pipelineLine(), !p.hasPrefix("No open") { lines.append(p) }
            if let a = try? f.applicationsLine(), !a.hasPrefix("No open") { lines.append("Applications: " + a) }
        }
        if let j = journal.get(), let w = j.weekLine(since) { lines.append(w) }
        return lines
    }

    /// Opens a module on first use only, so a Jarvis that never hears such a sentence never touches its file.
    final class LazyRouter<R: UtteranceRouter>: UtteranceRouter, @unchecked Sendable {
        let lock = NSLock(); var router: R?
        let make: @Sendable () throws -> R
        init(make: @escaping @Sendable () throws -> R) { self.make = make }
        func get() -> R? {
            lock.lock(); defer { lock.unlock() }
            if let router { return router }
            // A file that was busy once is asked for again at the next use.
            do { router = try make() } catch { NSLog("Module unavailable: \(error)") }
            return router
        }
        func route(_ text: String) async -> RoutedReply? { await get()?.route(text) }
        func card() async -> [String] { await (get() as? CrmRouter)?.card() ?? [] }
    }

    static func journalRouter(for runtime: Runtime) -> LazyRouter<JournalRouter> {
        let dir = runtime.options.dataDir; let tz = runtime.options.timeZone
        return LazyRouter<JournalRouter> {
            JournalRouter(store: try JournalStore(path: (dir as NSString).appendingPathComponent("journal.sqlite")), timeZone: tz, now: { runtime.clock.now() })
        }
    }

    static func crmRouter(for runtime: Runtime) -> LazyRouter<CrmRouter> {
        let dir = runtime.options.dataDir
        let tz = runtime.options.timeZone
        return LazyRouter<CrmRouter> {
            let store = try CrmStore(path: (dir as NSString).appendingPathComponent("crm.sqlite"))
            return CrmRouter(store: store, timeZone: tz, now: { runtime.clock.now() },
                createReminder: { title, whenText in
                    let r = await runtime.pipeline.handle(utterance: "remind me to \(title) \(whenText)")
                    return r.outcomes.first(where: { $0.kind == .added })?.task?.id.uuidString
                },
                openTaskIDs: { ids in
                    let all = try await runtime.store.allTasks()
                    return Set(all.filter { $0.status == .open && ids.contains($0.id.uuidString) }.map { $0.id.uuidString })
                },
                dueDates: { ids in await dueDates(runtime: runtime, ids: ids) })
        }
    }

    public static func dueDates(runtime: Runtime, ids: [String]) async -> [String: Date?] {
        let all = (try? await runtime.store.allTasks()) ?? []
        return Dictionary(all.filter { ids.contains($0.id.uuidString) }.map { ($0.id.uuidString, $0.due) }, uniquingKeysWith: { a, _ in a })
    }

    static func upcomingTitles(runtime: Runtime, days: Int, timeZone: TimeZone) async -> [String] {
        let day = await runtime.daySummary()
        let f = DateFormatter(); f.timeZone = timeZone; f.dateFormat = "EEE h:mm a"
        let horizon = day.now.addingTimeInterval(Double(days) * 86400)
        let items = day.overdue + day.today + day.later
        return items.filter { ($0.due ?? .distantPast) <= horizon }.map { it in it.due.map { "\(it.title) (\(f.string(from: $0)))" } ?? it.title }
    }

    /// Cards for the window. Reads each sibling's live answer or its last snapshot; a closed or missing app simply has no card.
    public static func cards(access: SiblingAccess = LiveSiblings(launcher: { _ in false }), switches: SuiteSwitches, timeZone: TimeZone, now: Date = Date(), crm: [String] = []) -> [SuiteCard] {
        var out: [SuiteCard] = []
        if switches.damaged { out.append(SuiteCard(id: "switches", title: "Locked down", headline: "", lines: [SuiteSwitches.damagedLine], note: nil, isHealth: false)) }
        if !crm.isEmpty { out.append(SuiteCard(id: "crm", title: "People and deals", headline: "", lines: crm, note: nil, isHealth: false)) }
        guard switches.siblingsEnabled, let r = access.summary(of: .vitalis) else { return out }
        let f = DateFormatter(); f.timeZone = timeZone; f.dateFormat = "EEE h:mm a"
        var lines = r.summary.items.map { it in it.due.map { "\(it.title), \(f.string(from: $0))" } ?? it.title }
        let n = r.summary.pendingProposals
        lines.insert(n == 0 ? "Nothing waiting for your OK." : "\(n) item\(n == 1 ? "" : "s") waiting for your OK in Vitalis.", at: 0)
        var note: String? = nil
        if case .snapshot(let age) = r.source { note = age < 120 ? "Vitalis is closed. Last update just now." : age < 3600 ? "Vitalis is closed. Last update \(age / 60) minutes ago." : age < 86400 ? "Vitalis is closed. Last update \(age / 3600) hours ago." : "Vitalis is closed. Last update \(age / 86400) days ago." }
        return out + [SuiteCard(id: "vitalis", title: "Vitalis (private, on screen only)", headline: r.summary.headline, lines: lines, note: note, isHealth: r.summary.dataClass == .health)]
    }
}
