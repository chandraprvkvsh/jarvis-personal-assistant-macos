import Foundation
import JarvisScheduler
import JarvisRituals
import KitRituals

/// `jarvisctl rituals`: the stored dates and evening answers in full, at the keyboard. Saying names aloud is switched on here only.
func runRituals(_ o: Options) -> Int32 {
    let dir = o.flags["data-dir"] ?? Runtime.defaultDataDir
    let usage = "usage: jarvisctl rituals list|export FILE|forget NAME|purge DAYS|speak-names on|off [--data-dir DIR]"
    do {
        guard FileManager.default.fileExists(atPath: (dir as NSString).appendingPathComponent(RitualStore.fileName)) else { print("Nothing has been saved yet."); return 0 }
        let s = try RitualStore(dataDir: dir), arg = o.positional.dropFirst().joined(separator: " ")
        switch o.positional.first {
        case "list": RitualsCommand.list(s).forEach { print($0) }
        case "export" where !arg.isEmpty: try s.export(to: arg); print("exported: \(arg)")
        case "forget" where !arg.isEmpty:
            let n = try s.count(naming: arg); try s.forget(person: arg, trash: .init(at: Date()))
            print("forgotten: \(n.dates) dates, \(n.evenings) evening answers, \(n.appreciations) appreciations. They stay in the trash for 30 days: tell Jarvis \"restore everything about \(arg)\". Memories, reminders, contacts, backups and exports are not touched.")
        case "purge":
            guard let d = Int(arg), d > 0 else { fail(usage) }
            print("deleted: \(try s.purgeEvenings(days: d, today: CivilDate.local(Date().timeIntervalSince1970, .current).date)) evening answers. The daily copies in the backups folder keep them for up to 30 days, the last two copies until newer ones take their place.")
        case "speak-names" where arg == "off": try s.updateRituals("speak_private", false); print("Names are not spoken.")
        case "speak-names" where arg == "on":
            guard isatty(STDIN_FILENO) != 0 else { fail("speak-names on needs a terminal. Nothing was changed.") }
            print("Jarvis will say names of people close to you out loud, also when others are in the room. Type yes to agree:", terminator: " "); fflush(stdout)
            guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else { print("Nothing was changed."); return 1 }
            try s.updateRituals("speak_private", true); print("Names are spoken.")
        default: fail(usage)
        }
        return 0
    } catch { fail("rituals: \(error)") }
}

enum RitualsCommand {
    static func list(_ s: RitualStore) -> [String] {
        let d = ((try? s.dates()) ?? []).map { "date      \($0.name)  \($0.label.isEmpty ? $0.kind : $0.label)  \($0.day)/\($0.month)\($0.year.map { "/\($0)" } ?? "") (day/month)" }
        let e = ((try? s.evenings().allRows) ?? []).map { "evening   \($0.day)  \($0.question)  \($0.text)" }
        let a = ((try? s.appreciations()) ?? []).map { "grateful  \($0.day)  \($0.text)" }
        return d + e + a
    }
}
