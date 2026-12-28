import AppKit
import Foundation
import JarvisCommands

public enum LaunchOutcome: Equatable, Sendable { case done, failed, notInstalled, tooSlow }

/// What really opens something. Tests and test runs use one that only writes it down.
public protocol Launching: Sendable {
    func launch(_ t: LaunchTarget) async -> LaunchOutcome
}

/// Starts things without a shell. What a Shortcut prints is thrown away: nobody reads it, least of all a model.
public struct SystemLauncher: Launching {
    let shortcuts: String, limit: TimeInterval
    public init() { shortcuts = "/usr/bin/shortcuts"; limit = 30 }
    init(shortcuts: String, limit: TimeInterval) { self.shortcuts = shortcuts; self.limit = limit }

    public func launch(_ t: LaunchTarget) async -> LaunchOutcome {
        switch t {
        case .app(let id):
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return .notInstalled }
            return (try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())) == nil ? .failed : .done
        case .link(let u): return NSWorkspace.shared.open(u) ? .done : .failed
        case .shortcut(let name, _): return await run([ "run", name])
        }
    }
    func run(_ args: [String]) async -> LaunchOutcome {
        let p = Process(); p.executableURL = URL(fileURLWithPath: shortcuts); p.arguments = args
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let limit = limit
        return await withCheckedContinuation { c in
            let late = Flag()
            p.terminationHandler = { c.resume(returning: late.isUp ? .tooSlow : $0.terminationStatus == 0 && $0.terminationReason == .exit ? .done : .failed) }
            do { try p.run() } catch { p.terminationHandler = nil; c.resume(returning: .failed); return }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) { if p.isRunning { late.raise(); p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit + 2) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        }
    }
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var up = false
        var isUp: Bool { lock.withLock { up } }
        func raise() { lock.withLock { up = true } }
    }
}

/// Rows 44 to 46: apps, links and Shortcuts from the user's own list, by their exact name. An empty list opens nothing, and then every
/// sentence goes on to the others.
public struct LaunchCommands: Command {
    let list: @Sendable () throws -> LaunchList, launcher: any Launching
    public init(list: @escaping @Sendable () throws -> LaunchList, launcher: any Launching) { self.list = list; self.launcher = launcher }
    /// The file is read again for every such sentence, so a change in it counts at once.
    public init(dataDir: String, launcher: any Launching) {
        let path = (dataDir as NSString).appendingPathComponent(LaunchList.fileName)
        self.init(list: { try LaunchList.load(path: path) }, launcher: launcher)
    }

    public func match(_ text: String, context c: CommandContext) -> CommandPlan? {
        guard let r = text.range(of: #"^(?:open(?: up)?|launch|start|run) "#, options: .regularExpression) else { return nil }
        let running = text.hasPrefix("run "), said = String(text[r.upperBound...])
        // A list with a mistake in it opens nothing. "What can you open" says what is wrong.
        guard let entry = (try? list())?.entry(named: said) else { return nil }
        let name = entry.names[0], launcher = launcher, target = entry.target
        // Stricter than the tier: these reach outside of Jarvis.
        let refusal: String? = c.killSwitch ? "I am locked down, so I open nothing."
            : c.locked == true || (c.trigger != .typed && c.locked != false) ? "The screen is locked, or I cannot tell, so I open nothing."
            : c.tainted ? "Those are not only your own words, so I will not act on them." : nil
        @Sendable func go(_ done: String, _ undo: String) async -> CommandResult {
            switch await launcher.launch(target) {
            case .done: return CommandResult(done, undo: .never(undo))
            case .failed: return CommandResult("That did not work: \(name).")
            case .notInstalled: return CommandResult("That app is not on this Mac: \(name).")
            case .tooSlow: return CommandResult("\(name) was still running after thirty seconds, so I stopped it.", undo: .never("I cannot tell what it had already done."))
            }
        }
        switch target {
        case .app, .link:
            guard !running else { return nil }
            let id = if case .app = target { "launch.app" } else { "launch.link" }
            return CommandPlan(id) { _ in
                if let refusal { return CommandResult(refusal) }
                return await go("Opened: \(name).", "I only opened it. You can close it.")
            }
        case .shortcut(_, let safe):
            let run: @Sendable (any CommandHost) async -> CommandResult = { _ in
                if let refusal { return CommandResult(refusal) }
                return await go("Done: \(name).", "I cannot take back what a shortcut did.")
            }
            if safe { return CommandPlan("launch.shortcut.safe", run: run) }
            return CommandPlan("launch.shortcut", prepare: { _ in refusal.map { .answer(CommandResult($0)) } ?? .ask("I would run the shortcut \(name). I cannot take that back.") }, run: run)
        }
    }
}

/// "What can you open": reads the list, or says what is wrong with the file.
public struct LaunchHelp: Command {
    let list: @Sendable () throws -> LaunchList
    public init(list: @escaping @Sendable () throws -> LaunchList) { self.list = list }
    public init(dataDir: String) { let path = (dataDir as NSString).appendingPathComponent(LaunchList.fileName); self.init(list: { try LaunchList.load(path: path) }) }

    public func match(_ text: String, context: CommandContext) -> CommandPlan? {
        guard text.range(of: #"^(?:what can you (?:open|launch|run)|(?:which|what) (?:apps|links|shortcuts) (?:can you (?:open|run)|do you (?:know|have))|help(?: me)? with (?:the |my )?(?:apps|links|shortcuts)|what is on (?:the|your|my) launch list)$"#, options: .regularExpression) != nil else { return nil }
        return CommandPlan("launch.list") { _ in
            let entries: [LaunchEntry]
            do { entries = try list().entries } catch {
                return CommandResult("I cannot use the list of apps, so I open nothing. What is wrong is on screen.", screen: "launch.json: \((error as? LaunchList.Problem)?.description ?? "it could not be read")")
            }
            guard !entries.isEmpty else { return CommandResult("Nothing yet. You list what I may open in the file launch.json, by hand.") }
            let names = entries.map { e -> String in if case .shortcut = e.target { return "run " + e.names[0] } else { return "open " + e.names[0] } }
            let some = names.prefix(4).joined(separator: "; ")
            return CommandResult("You can say: \(some)." + (names.count > 4 ? " The other \(names.count - 4) are on screen." : ""), screen: names.joined(separator: "\n"))
        }
    }
}

public enum Launch {
    /// The help first, so that "help with apps" is answered from the list; the names last, so that none can hide a command of Jarvis itself.
    public static func around(_ others: [any Command], dataDir: String, launcher: any Launching) -> [any Command] {
        [LaunchHelp(dataDir: dataDir)] + others + [LaunchCommands(dataDir: dataDir, launcher: launcher)]
    }
}
