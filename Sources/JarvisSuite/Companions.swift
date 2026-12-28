import Foundation
import JarvisCore
import enum KitCore.SuiteApp

/// The three apps Jarvis works with.
public enum Companion: String, CaseIterable, Sendable {
    case momentum = "Momentum", wellbeing = "Wellbeing", vitalis = "Vitalis"
}
public enum CompanionState: Equatable, Sendable {
    case unknown, starting, up
    /// The reason, for the menu.
    case down(String)
    public var words: String {
        switch self { case .unknown: "not checked yet"; case .starting: "starting"; case .up: "running"; case .down(let why): why }
    }
}

public protocol CompanionHost: Sendable {
    func answers(_ c: Companion) async -> Bool
    /// The exit code; nil when the program is missing or took too long.
    func run(_ c: CompanionCommand) async -> Int32?
    func sleep(_ seconds: TimeInterval) async
}
public enum CompanionCommand: Equatable, Sendable {
    case openDocker, dockerAnswers
    /// Starts a container that exists. It never makes, builds, pulls or removes one.
    case startContainer(Container)
    /// Only looks whether it was made.
    case containerExists(Container)
    case agentIsLoaded, kickstartAgent
    case openVitalis
    public enum Container: String, Sendable { case database = "project-wellbeing-jarvis-db-1", app = "project-wellbeing-jarvis-app-1" }

    static let agent = "dev.local.momentum-jarvis"
    static let appFolders = ["/Applications", ("~/Applications" as NSString).expandingTildeInPath]
    /// Docker Desktop, for all accounts or for this one.
    static func dockerApp(in folders: [String] = appFolders) -> String? { folders.map { $0 + "/Docker.app" }.first(where: FileManager.default.fileExists(atPath:)) }
    /// Program and arguments. nil: not installed.
    var line: (String, [String])? {
        switch self {
        case .openDocker: return Self.dockerApp().map { ("/usr/bin/open", ["-g", "-j", $0]) }
        case .dockerAnswers: return Self.dockerTool.map { ($0, ["version", "--format", "{{.Server.Version}}"]) }
        case .startContainer(let c): return Self.dockerTool.map { ($0, ["start", c.rawValue]) }
        case .containerExists(let c): return Self.dockerTool.map { ($0, ["container", "inspect", "--format", "{{.Id}}", c.rawValue]) }
        case .agentIsLoaded: return ("/bin/launchctl", ["print", "gui/\(getuid())/\(Self.agent)"])
        // Without -k: one that runs is left alone.
        case .kickstartAgent: return ("/bin/launchctl", ["kickstart", "gui/\(getuid())/\(Self.agent)"])
        case .openVitalis: return AppLauncher.path(for: .vitalis).map { ("/usr/bin/open", ["-g", "-j", $0]) }
        }
    }
    private static var dockerTool: String? {
        (["/usr/local/bin/docker", "/opt/homebrew/bin/docker"] + [dockerApp()].compactMap { $0.map { $0 + "/Contents/Resources/bin/docker" } }).first(where: FileManager.default.isExecutableFile(atPath:))
    }
    var limit: TimeInterval { if case .startContainer = self { return 30 }; return 10 }
}

/// Brings Momentum, Project Wellbeing and Vitalis up in the background when Jarvis starts, and again when one is found down as it is needed.
/// What is installed is started; nothing is installed, built, downloaded, loaded or stopped here.
public actor Companions {
    /// Only the installed Jarvis on the user's own data. The test bundles have the same id, so the rest is what tells them apart (`OneAssistant`).
    public static func allowed(bundleID: String?, testMode: Bool, dataDir: String, defaultDataDir: String, environment: [String: String]) -> Bool {
        bundleID == OneAssistant.jarvis && !testMode && environment["JARVIS_SUITE_HOME"] == nil && environment["JARVIS_NO_LAUNCH"] == nil
            && (dataDir as NSString).standardizingPath == (defaultDataDir as NSString).standardizingPath
    }

    /// Seconds a service gets from the first try to its first answer. Docker needs most of it after a restart of the Mac.
    static let limits: [Companion: TimeInterval] = [.wellbeing: 180, .momentum: 40, .vitalis: 20]
    /// Not again so soon after a try that failed.
    static let rest: TimeInterval = 60
    static let step: TimeInterval = 2
    static let startTries = 5

    private let host: any CompanionHost, switches: @Sendable () -> SuiteSwitches, now: @Sendable () -> Date
    private var states: [Companion: CompanionState] = [:], tried: [Companion: Date] = [:], running: Set<Companion> = []
    private var changed: (@Sendable ([Companion: CompanionState]) -> Void)?

    public init(host: any CompanionHost, switches: @escaping @Sendable () -> SuiteSwitches, now: @escaping @Sendable () -> Date = { Date() }) { self.host = host; self.switches = switches; self.now = now }
    public func onChange(_ f: @escaping @Sendable ([Companion: CompanionState]) -> Void) { changed = f; f(states) }
    public var all: [Companion: CompanionState] { states }

    private func set(_ c: Companion, _ s: CompanionState) { if states[c] != s { states[c] = s; changed?(states) } }
    private func wanted(_ c: Companion) -> Bool { let s = switches(); return s.siblingsEnabled && !s.killSwitch && (c == .vitalis || s.services) }

    public func startAll() async {
        await withTaskGroup(of: Void.self) { g in for c in Companion.allCases { g.addTask { await self.start(c) } } }
    }
    /// Only looks, for the menu.
    public func look() async {
        for c in Companion.allCases where !running.contains(c) {
            guard wanted(c) else { set(c, .down("switched off")); continue }
            if await host.answers(c) { set(c, .up) } else if !running.contains(c), states[c] == .up || states[c] == nil { set(c, .down("not running")) }
        }
    }
    /// Returns when the service answers, or its time is up. One try at a time for each.
    public func start(_ c: Companion) async {
        guard wanted(c) else { set(c, .down("switched off")); return }
        guard !running.contains(c) else { return }
        running.insert(c); defer { running.remove(c) }
        if await host.answers(c) { set(c, .up); tried[c] = nil; return }
        // Counted from the end of the last try. A request that comes too early does not put the next try off.
        if let t = tried[c], now().timeIntervalSince(t) < Self.rest { return }
        set(c, .starting)
        let end = await attempt(c)
        tried[c] = end == .up ? nil : now(); set(c, end)
    }
    private func attempt(_ c: Companion) async -> CompanionState {
        let end = now().addingTimeInterval(Self.limits[c]!)
        if let why = await bringUp(c, end) { return .down(why) }
        while now() < end {
            if await host.answers(c) { return .up }
            // Switched off meanwhile: it stays as it is.
            guard wanted(c) else { return .down("switched off") }
            await host.sleep(Self.step)
        }
        // launchd keeps the agent running, so it is there and hangs, or ends again and again. Ending it by force could cut off something it is
        // writing, so that is left to the user.
        return .down(c == .momentum ? "loaded, but does not answer" : "did not start")
    }
    /// The reason when there is nothing that could be started.
    private func bringUp(_ c: Companion, _ end: Date) async -> String? {
        switch c {
        case .vitalis:
            guard let code = await host.run(.openVitalis) else { return "not installed" }
            return code == 0 ? nil : "could not be opened"
        case .momentum:
            guard await host.run(.agentIsLoaded) == 0 else { return "not installed or stopped" }
            _ = await host.run(.kickstartAgent); return nil
        case .wellbeing:
            if await host.run(.dockerAnswers) != 0 {
                guard let code = await host.run(.openDocker) else { return "Docker is not installed" }
                guard code == 0 else { return "Docker could not be opened" }
                while await host.run(.dockerAnswers) != 0 {
                    guard now() < end, wanted(c) else { return "Docker did not start" }
                    await host.sleep(Self.step)
                }
            }
            for x in [CompanionCommand.Container.database, .app] { if let why = await startContainer(x, end) { return why } }
            return nil
        }
    }
    /// Just after Docker came up a start can be slow or fail once. Only a Docker that answers and does not know the container means "not installed".
    private func startContainer(_ x: CompanionCommand.Container, _ end: Date) async -> String? {
        for _ in 0..<Self.startTries {
            if await host.run(.startContainer(x)) == 0 { return nil }
            if let there = await host.run(.containerExists(x)), there != 0, await host.run(.dockerAnswers) == 0 { return "not installed" }
            guard now() < end, wanted(.wellbeing) else { break }
            await host.sleep(Self.step)
        }
        return "its container did not start"
    }
}

/// Runs a program without a shell, its output and our secrets, and never waits longer than `limit`.
enum QuietProcess {
    /// The exit code; nil when it could not be started or took too long.
    static func run(_ tool: String, _ arguments: [String], limit: TimeInterval) async -> Int32? {
        let p = Process(); p.executableURL = URL(fileURLWithPath: tool); p.arguments = arguments
        p.environment = SecretEnvironment.without()       // `open` hands it on to the app
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        return await withCheckedContinuation { go in
            // Off the cooperative threads: this waits.
            DispatchQueue.global(qos: .utility).async {
                let ended = DispatchSemaphore(value: 0)
                p.terminationHandler = { _ in ended.signal() }
                do { try p.run() } catch { go.resume(returning: nil); return }
                if ended.wait(timeout: .now() + limit) == .timedOut { p.terminate(); go.resume(returning: nil) } else { go.resume(returning: p.terminationStatus) }
            }
        }
    }
}

/// This Mac.
public struct LiveCompanionHost: CompanionHost {
    let probe: @Sendable (Companion) async -> Bool
    public init(probe: @escaping @Sendable (Companion) async -> Bool) { self.probe = probe }
    public func answers(_ c: Companion) async -> Bool { await probe(c) }
    public func sleep(_ seconds: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    public func run(_ c: CompanionCommand) async -> Int32? {
        guard ProcessInfo.processInfo.environment["JARVIS_NO_LAUNCH"] == nil, let (tool, arguments) = c.line else { return nil }
        return await QuietProcess.run(tool, arguments, limit: c.limit)
    }
}
