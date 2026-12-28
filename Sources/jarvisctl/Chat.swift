import Foundation
import JarvisCore
import JarvisSuite
import JarvisScheduler
import JarvisTurn

/// Prints reminders into the terminal as they fire.
final class TerminalSink: NotificationSink, @unchecked Sendable {
    func deliver(_ nag: Nag) async {
        let tag = ["", " !", " !!", " !!!"][min(3, max(0, nag.level))]
        print("\n  [Jarvis\(tag)] \(nag.line)")
        fputs("you> ", stdout); fflush(stdout)
    }
    func clear(taskId: UUID) async {}
}

/// Research that has ended, as the terminal shows it: the short answer, then the list and the links. nil: nothing new, or it is quiet now.
func finishedResearch(_ runtime: Runtime) async -> String? {
    let lines = await TurnWiring.findings(on: runtime)
    return lines.isEmpty ? nil : await TurnWiring.unasked(lines, on: runtime).whole
}

/// An interactive (or piped) conversation with Jarvis in the terminal. Same engine, same memory as the Mac app and the web page.
func runChat(_ o: Options) async -> Int32 {
    let dir = o.flags["data-dir"] ?? Runtime.defaultDataDir
    let tz = o.flags["tz"].flatMap { TimeZone(identifier: $0) } ?? .current
    let offline = o.switches.contains("offline")
    let runtime: Runtime
    do { runtime = try Runtime(RuntimeOptions(dataDir: dir, testMode: false, offline: offline, timeZone: tz), sink: TerminalSink(), speaker: nil) }
    catch { fputs("cannot open data: \(error)\n", stderr); return 2 }
    runtime.speechEnabled = false
    runtime.onProactive = { print("\n  [Jarvis] \($0)") }
    TurnWiring.install(on: runtime, allowLaunch: true, advisor: AdviceDesk.advisor(for: runtime))
    if let w = runtime.hostWarning { fputs("note: \(w)\n", stderr) }
    let scheduler = runtime.startTimer(every: 15)
    let interactive = isatty(STDIN_FILENO) != 0
    if interactive {
        print("Jarvis at your service. Brain: \(runtime.usesModel ? "local model" : "rules only")\(scheduler ? "" : " (the Mac app or another terminal is firing reminders)"). Type :help for commands.")
    }
    // Its own timer, not that of the reminders: the app may hold that role, and a finding of this process is known to nobody else.
    let findings = Task.detached {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if let found = await finishedResearch(runtime) { print("\n  [Jarvis] \(found)"); if interactive { fputs("you> ", stdout) }; fflush(stdout) }
        }
    }
    defer { findings.cancel() }
    func prompt() { if interactive { fputs("you> ", stdout); fflush(stdout) } }
    prompt()
    while let raw = readLine() {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { prompt(); continue }
        switch line {
        case ":quit", ":q", ":exit": runtime.stopTimer(); return 0
        case ":help":
            print("  Just talk. Commands: :tasks (open tasks), :memory (what I remember), :tick (check reminders now), :quit")
        case ":tasks", ":memory":
            guard await runtime.dataReadable() else { print("  " + Pipeline.unreadableLine); break }
            if line == ":memory" {
                let m = await runtime.memorySnapshot()
                if m.isEmpty { print("  nothing remembered yet") }
                for f in m { print("  - \(f)") }
                break
            }
            let open = await runtime.taskSnapshot().filter { $0["status"] == "open" }.sorted { ($0["due"] ?? "") < ($1["due"] ?? "") }
            if open.isEmpty { print("  nothing open") }
            for t in open { print("  - \(t["title"] ?? "")" + ((t["due"] ?? "").isEmpty ? "" : "  (due \(t["due"] ?? ""))") + ((t["level"] ?? "0") != "0" ? "  [level \(t["level"] ?? "0")]" : "")) }
        case ":tick": _ = await runtime.tick()
        // One word only: a sentence that begins with ":" still goes through the safety routing.
        case _ where line.hasPrefix(":") && !line.contains(" "): print("  Unknown command. Type :help.")
        default:
            let r = await runtime.handle(line, speak: false)
            for l in r.lines { print("  Jarvis: \(l)") }
        }
        prompt()
    }
    runtime.stopTimer()
    return 0
}
