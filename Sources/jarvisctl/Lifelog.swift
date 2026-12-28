import Foundation
import JarvisLifelog
import JarvisScheduler
import JarvisSuite
import JarvisTurn

/// The life log at the keyboard. Prints health entries, so it is for the user's own terminal.
func runLifelog(_ o: Options) async -> Int32 {
    let dir = o.flags["data-dir"] ?? Runtime.defaultDataDir, folder = LifelogDoor.folder(in: dir), path = SuiteWiring.switchesPath()
    let process = LifelogProcess(folder: folder), zone = o.flags["tz"].flatMap(TimeZone.init(identifier:)) ?? .current
    let log = Lifelog(link: process, zone: zone, now: { Date() }), words = LogWords(zone: zone, now: Date())
    let exists = FileManager.default.fileExists(atPath: folder + "/lifelog.db")
    do {
        switch o.positional.first {
        case "status":
            let s = SuiteSwitches.load(path: path)
            if s.damaged { print(SuiteSwitches.damagedLine) }
            print("life log: \(s.lifelog ? "on" : "off"), model part: \(s.lifelogModel ? "on" : "off"), lifelog: \(process.isInstalled ? "installed" : "NOT installed at \(LifelogProcess.python)")")
            guard exists, process.isInstalled else { print("no entries yet"); return 0 }
            let c = try await log.counts()
            for k in c.object.keys.sorted() { print("  \(k): \(Int(c[k].number ?? 0))") }
        case "on":
            guard process.isInstalled else { fail("lifelog is not installed at \(LifelogProcess.python); see docs/OPTIONAL_PARTS.md") }
            _ = try await log.counts()      // creates the database, and shows that it answers
            try SuiteSwitches.setLifelog(true, model: o.switches.contains("model"), path: path)
            print("The life log is on\(o.switches.contains("model") ? ", and the model may point at general activities the rules could not read" : ""). Its data: \(folder)")
        case "off": try SuiteSwitches.setLifelog(false, model: false, path: path); print("The life log is off. What is in it stays.")
        case "pending", "approve":
            let l = exists ? try await log.waiting() : []
            for b in l { print(words.entries(b.health)) }
            guard !l.isEmpty else { print("Nothing is waiting."); return 0 }
            guard o.positional.first == "approve" else { return 0 }
            guard isatty(0) == 1 else { fail("approving needs a person at the terminal") }
            print("Type yes to log all of it: ", terminator: ""); fflush(stdout)
            guard readLine()?.lowercased() == "yes" else { print("Nothing was logged."); return 1 }
            var n = 0
            for b in l { n += try await log.commit(b.id, .terminal, only: b.health.map(\.id)).entries.filter { e in e.isLive && b.health.contains { $0.id == e.id } }.count }
            print("Logged \(n).")
        default: fail("usage: jarvisctl lifelog status|on [--model]|off|pending|approve [--data-dir DIR]")
        }
        return 0
    } catch { fail("the life log did not answer: \(error)") }
}
