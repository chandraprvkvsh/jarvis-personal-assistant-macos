import Foundation

public enum Catalog {
    public static func entry(_ id: String) -> CatalogEntry? { byID[id] }
    private static let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })

    public static let macApprovals: [String: Confirmation] = Dictionary(uniqueKeysWithValues:
        entries.filter { [.command, .ownerList].contains($0.availability) && ($0.tier == .A || $0.tier == .B) }.map { ($0.tool, $0.confirm) })

    private static func e(_ row: Int, _ id: String, _ area: CommandArea, _ title: String, _ tier: Tier, _ phrases: [String], _ a: Availability = .command, out: String? = nil) -> CatalogEntry {
        CatalogEntry(row: row, id: id, area: area, title: title, phrases: phrases, tier: tier, tool: "jarvis." + id, availability: a, wayOut: out)
    }
    private static let inVitalis = "That is done by hand, in Vitalis."
    private static let byFile = "Only your hands can turn that back on: change it in the file suite.json in my support folder."

    public static let entries: [CatalogEntry] = [
        // 3.1 tasks, memory, people, notes, advice
        e(1, "reminders.write", .reminders, "add, finish or move a reminder; remember a fact", .A, ["remind me to call the bank at 5", "move the bank to Friday", "remember that the gate code changed"], .elsewhere),
        e(2, "reminders.delete", .reminders, "delete or forget something (read back first, then a \"yes\"; \"restore ...\" brings it back)", .A, ["delete the bank reminder"], .elsewhere),
        e(3, "undo", .reminders, "take back the last thing", .L, ["undo", "undo that"], .elsewhere),
        e(3, "correct", .reminders, "change the last thing", .A, ["no, I meant Friday", "not Asha, Anita"], .elsewhere),
        e(3, "point", .reminders, "point at something from the list I just gave", .A, ["the second one is done", "move that one to Friday", "delete both"], .elsewhere),
        e(4, "log.write", .reminders, "log a note, an expense, a decision or a contact", .A, ["note that the demo went well", "I spent 400 on lunch"], .elsewhere),
        e(5, "day.brief", .day, "the day in brief, the week, the weekly review", .R, ["brief me", "how was my week"], .elsewhere),
        e(6, "suggest.today", .day, "what to do today, why, and what else", .R, ["what should I do today"], .elsewhere),
        e(7, "list.read", .reminders, "read a list aloud; then next, more, the rest", .R, ["read the overdue ones", "read today's list", "read my list", "read the done ones"]),
        e(7, "speech.repeat", .reminders, "say the last answer again", .R, ["say that again", "repeat that"]),
        e(7, "speech.pace", .settings, "speak slower, faster or normally", .L, ["slower", "speak faster", "normal speed"]),
        e(8, "heard.last", .safety, "what I heard last", .R, ["what did you hear"]),
        e(8, "used.last", .safety, "what the last suggestion was built from (counts)", .R, ["what did you use for that"]),

        // 3.2 windows, menu, settings
        e(9, "day.window", .day, "show or hide the day window", .R, ["show my day", "close the dashboard"], .elsewhere),
        e(10, "window.panel", .settings, "show or hide the small panel", .R, ["show the panel", "hide the panel"]),
        e(10, "window.setup", .safety, "show or hide the sheet for what the model may see", .R, ["show advice setup", "close advice setup"]),
        e(11, "speech.off", .settings, "answer on screen only", .L, ["mute yourself", "stop speaking replies"]),
        e(11, "speech.on", .settings, "speak replies again", .L, ["speak again", "unmute yourself"]),
        e(12, "voice.change", .settings, "change the voice", .L, ["change your voice", "use a different voice"]),
        e(13, "quiet.switch", .settings, "quiet hours on or off, gentle mode", .L, ["quiet hours off", "be nice to me"], .elsewhere),
        e(13, "quiet.times", .settings, "set the quiet hours", .L, ["quiet hours from ten to seven", "set quiet hours from 11 pm to 6 am"]),
        e(14, "battery.on", .settings, "keep listening on battery", .A, ["keep listening on battery"]),
        e(14, "battery.off", .settings, "stop listening on battery", .L, ["save battery", "stop listening on battery"]),
        e(15, "wake.strict", .settings, "answer only when you say hey first", .L, ["only answer to hey Jarvis"]),
        e(15, "wake.plain", .settings, "answer to the name alone", .A, ["plain Jarvis is fine", "your name is enough"]),
        e(16, "language", .settings, "change the English you speak", .A, ["use Indian English", "use British English"]),
        e(17, "listen.off", .settings, "stop listening until the hotkey", .L, ["stop listening", "pause Jarvis"], .elsewhere),
        e(17, "listen.pause", .settings, "stop listening for a while", .L, ["stop listening for an hour", "stop listening until five"], .elsewhere),
        e(18, "listen.on", .settings, "listen again after stop listening", .H, [], out: "Press the hotkey, or use the menu bar item Hands-free."),
        e(19, "speech_model.download", .settings, "download the speech model from Apple", .A, ["download the speech model"]),
        e(20, "permissions.check", .settings, "which permissions I have", .R, ["check permissions"]),
        e(20, "permissions.open", .settings, "open the settings page of a permission", .L, ["open microphone settings", "open notification settings"]),
        e(21, "login.check", .settings, "whether I start at login", .R, ["do you start at login"]),
        e(21, "login.change", .settings, "start me at login", .H, ["start at login"], out: "That needs one click: the menu bar item Open at login."),
        e(22, "app.quit", .settings, "quit", .A, ["quit"]),
        e(22, "app.restart", .settings, "restart me", .A, ["restart yourself"]),
        e(23, "health_check.all", .settings, "check that I work", .R, ["are you all right", "check yourself"]),
        e(23, "health_check.model", .settings, "check that the model answers", .R, ["is the model up"]),
        e(24, "data.backup", .safety, "back up my own data", .L, ["back up my data"]),
        e(25, "data.restore", .safety, "restore a backup, install an update", .H, ["restore my data", "update yourself"], out: "That is done in the terminal, with the scripts in my project folder."),
        e(26, "help", .settings, "what I can do", .R, ["what can you do", "help with reminders", "what needs my hands"]),

        // 3.3 safety switches, consent, approvals
        e(27, "approve", .safety, "answer a waiting question", .A, ["yes", "no"], .elsewhere),
        e(28, "lock.down", .safety, "contact no other app and take no spoken approval", .L, ["lock down"]),
        e(28, "lock.siblings", .safety, "stop talking to Vitalis", .L, ["stop talking to Vitalis"]),
        e(28, "lock.approvals", .safety, "take no more spoken approvals", .L, ["no more spoken approvals"]),
        e(29, "unlock", .safety, "lift the lockdown, talk to Vitalis again, allow spoken approvals", .H, ["lift the lockdown", "start talking to Vitalis again", "allow spoken approvals"], out: byFile),
        e(30, "model.view", .safety, "what the model may see", .R, ["what can the model see"]),
        e(31, "model.withhold", .safety, "take something away from the model", .L, ["stop sharing health with the model", "stop sharing everything with the model"]),
        e(32, "model.allow", .safety, "let the model see more", .H, ["let the model see my health"], out: "That has to be typed by hand. Say show advice setup, and I will open the sheet."),
        e(33, "card.answer", .safety, "answer the safety card", .R, [], .elsewhere),
        e(34, "card.close", .safety, "close the safety card", .H, ["close the card"], out: "Please close the card with its button, once you have read it."),
        e(35, "speech.stop", .settings, "stop talking", .L, ["stop"], .elsewhere),

        // 3.4 Vitalis
        e(36, "health.pass", .health, "pass a health note to Vitalis; you save it there", .A, ["I slept six hours", "I took my evening tablets"], .elsewhere),
        e(37, "health.waiting", .health, "say that something waits in Vitalis, after a health note was passed on", .R, [], .elsewhere),
        e(38, "health.open", .health, "open Vitalis", .L, ["open Vitalis"]),
        e(39, "health.counts", .health, "how many items wait in Vitalis", .R, ["what is waiting in Vitalis"], .elsewhere),
        e(40, "health.change", .health, "change, export or erase health records", .H, ["delete my health records", "export my health data"], out: inVitalis),

        // 3.5 services, apps, links, Shortcuts
        e(41, "services.status", .apps, "what is running", .R, ["is the planner running", "what is running"], .planned("planned")),
        e(42, "services.start", .apps, "start a service", .L, ["start the planner"], .planned("planned")),
        e(43, "services.stop", .apps, "stop a service", .H, ["stop the planner"], .planned("planned"), out: "Stopping a service needs a click."),
        e(44, "launch.app", .apps, "open an app from your list", .L, ["open Calendar"], .ownerList),
        e(45, "launch.link", .apps, "open a link from your list", .L, ["open the investor tracker"], .ownerList),
        e(46, "launch.shortcut", .apps, "run a Shortcut from your list", .A, ["run evening lights"], .ownerList),
        e(46, "launch.shortcut.safe", .apps, "run a Shortcut that you marked as safe", .L, ["run desk lamp"], .ownerList),
        e(46, "launch.list", .apps, "what is on your list", .R, ["what can you open", "help with apps"], .ownerList),

        // 3.6 digest, rituals, calendar
        e(47, "digest", .day, "the daily digest now, later or not today", .L, ["give me my digest", "skip today's digest"], .planned("planned")),
        e(48, "nudges.fewer", .day, "fewer nudges", .L, ["no nudges for two hours"], .planned("planned")),
        e(49, "evening.review", .day, "the evening review", .A, ["start my evening review"], .planned("planned")),
        e(50, "people.dates", .day, "dates of your people", .R, ["what is coming up for my people"], .planned("planned")),
        e(51, "calendar.read", .day, "your calendar", .R, ["am I free at four"], .planned("planned")),
    ]

    public static var document: String {
        func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|") }
        func how(_ x: CatalogEntry) -> String {
            if x.availability == .elsewhere { return "as before" }
            switch x.confirm {
            case .none: return "nothing asked"
            case .yes: return "asks, then \"yes\""
            case .code: return "asks first"
            case .hands: return "hands only"
            }
        }
        var out = ["# What you can say", "",
                   "Generated from `Sources/JarvisCommands/Catalog/Catalog.swift`; a test compares the two. To write it again: `WRITE_DOCS=1 swift test --filter CatalogTests`.", "",
                   "Tiers: R reads, L is small and reversible or only restricts, A asks for a \"yes\", B is harder to take back, H needs hands. A sentence opened by the wake word reaches R, L and A at most.", ""]
        for a in CommandArea.allCases {
            let mine = entries.filter { $0.area == a }
            out += ["## \(a.rawValue.prefix(1).uppercased() + a.rawValue.dropFirst())", "", "| Row | Does | Say | Tier | Confirmed by | State |", "|---|---|---|---|---|---|"]
            for x in mine {
                let state: String
                switch x.availability {
                case .command, .elsewhere: state = x.tier == .H ? (x.wayOut ?? "") : "works"
                case .ownerList: state = x.tier == .R ? "works" : "for what is in launch.json (LAUNCH_ALLOWLIST.md)"
                case .planned(let u): state = "not yet (\(u))"
                }
                out.append("| \(x.row) | \(cell(x.title)) | \(cell(x.phrases.map { "\"\($0)\"" }.joined(separator: ", "))) | \(x.tier.rawValue) | \(how(x)) | \(cell(state)) |")
            }
            out.append("")
        }
        out += ["## Good to know", "",
                "- The whole sentence has to match. \"Remind me to mute yourself\" is a reminder.",
                "- \"undo\" takes back the last thing that was changed, for ten minutes, whichever part of me did it. Questions in between do not matter. What only restricts Jarvis is not taken back by voice.",
                "- \"No, I meant ...\" changes the last thing: \"use Indian English\", then \"no, I meant British\".",
                "- After reminders were listed, \"the second one is done\", \"move both to Friday\" and \"delete that one\" mean the items of that list, for ten minutes. When it is not clear which, I ask.",
                "- After a list was read, \"more\", \"next\" and \"the rest\" go on with it, also only until something else is said.",
                "- \"Lock down\" writes `killSwitch` to `suite.json`: Vitalis is not contacted and no spoken \"yes\" counts. The model and reminders go on. A person lifts it by editing the file; it counts from the next sentence on.",
                "- \"Back up my data\" copies Jarvis' own data into a folder beside it. Vitalis is not included.",
                "- These commands work in the menu bar app only, not in the terminal or on the web page.", ""]
        return out.joined(separator: "\n")
    }
}
