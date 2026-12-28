import Foundation
import KitVoice

/// Rows 7, 8, 10 and 20 to 25: reading lists aloud, windows, permissions, self-check, backup, quit and restart.
public struct SystemCommands: RuleCommand {
    public init() {}
    var rules: [Rule] { Self.table }

    private static let table: [Rule] = [
        Rule(#"read(?: me| out)?(?: the| my| all| all my| all the)? (overdue|late|today's|today|later|upcoming|undated|done|finished|completed|open)(?: ones| tasks| reminders| list| items| things)?"#) { g in read(g[0]) },
        Rule(#"read(?: me| out)?(?: the| my| all| all my| all the)? (?:list|tasks|reminders|to-?do list)|read (?:me )?everything"#) { _ in read("open") },
        Rule(#"(?:say|read) (?:that|it) again|repeat (?:that|it|yourself)|what did you (?:just )?say|come again|say again|once more|one more time|what was that"#) { _ in again(nil) },
        Rule(#"(?:(?:speak|talk|go|read) )?(?:(?:a (?:bit|little)|much|more) )?(?:slower|slowly)|slow down"#) { _ in again(-1) },
        Rule(#"(?:(?:speak|talk|go|read) )?(?:(?:a (?:bit|little)|much) )?faster|speed up"#) { _ in again(1) },
        Rule(#"(?:(?:speak|talk|go|read) )?(?:at )?(?:the |your )?normal(?:ly| speed)"#) { _ in again(0) },
        Rule(#"what did (?:you (?:just )?(?:hear|understand)|i (?:just )?say)|did you (?:hear me|get that)"#) { _ in heard() },
        Rule(#"what did you use(?: for (?:that|it|this))?|what (?:was|is) that based on"#) { _ in used() },

        Rule(#"(?:show|open|bring up)(?: me)? (?:the |your )?(?:small |little )?panel"#) { _ in
            CommandPlan("window.panel") { h in await h.show(.panel); return CommandResult("Here it is.", follow: PanelOpen()) } },
        Rule(#"(?:hide|close) (?:the |your )?(?:small |little )?panel"#) { _ in hidePanel() },
        Rule(#"(?:show|open)(?: me)? (?:the )?advice (?:set-? ?up|settings|sheet)"#) { _ in
            CommandPlan("window.setup") { h in await h.show(.adviceSetup); return CommandResult("The sheet is open. What you allow there has to be typed and saved by hand.") } },
        Rule(#"(?:hide|close) (?:the )?advice (?:set-? ?up|settings|sheet)"#) { _ in
            CommandPlan("window.setup") { h in await h.hide(.adviceSetup); return CommandResult("Closed. Nothing was saved.") } },

        Rule(#"(?:check|show) (?:your |the )?permissions|(?:what|which) permissions do you have|do you have (?:all |the |all the )?permissions"#) { _ in permissions() },
        Rule(#"open (?:the |your )?(microphone|mic|speech(?: recognition)?|notifications?) (?:settings|permissions?|pane)"#) { g in pane(g[0]) },
        // "At login" is heard as "a login" and "started login".
        Rule(#"do you (?:start|open|launch)(?: up)? (?:at|on|after|a) (?:login|startup)|are you (?:set to )?start(?:ing)? at login"#) { _ in
            CommandPlan("login.check") { h in
                CommandResult(await h.startsAtLogin() ? "Yes, I start when you log in." : "No. To change that, use the menu bar item Open at login.") } },
        Rule(#"(?:always )?(?:start|open|launch)(?: yourself)? (?:at|on) (?:login|startup)|started login"#) { _ in handsOnly("login.change") },

        Rule(#"quit(?: yourself)?|shut yourself down|close yourself"#) { _ in
            CommandPlan("app.quit", prepare: { _ in .ask("I would close, and you will have to open me by hand.") }) { h in
                await h.quit(); return CommandResult("Goodbye.", undo: .never("I cannot take that back by voice.")) } },
        Rule(#"(?:restart|relaunch|reboot) yourself|restart the app"#) { _ in
            CommandPlan("app.restart", prepare: { _ in .ask("I would close and open again, and forget what we just talked about.") }) { h in
                await h.restart(); return CommandResult("Back in a moment.", undo: .never("A restart cannot be taken back.")) } },

        Rule(#"are you (?:all right|alright|okay|ok|well|working)|is everything (?:all right|okay|ok|working)|check yourself|(?:run|do) a self[- ]check|self[- ]check"#) { _ in selfCheck() },
        // The recogniser writes "of", "app" or "off" for the short "up". Nothing may follow it: "is the model of the car new" is another question.
        Rule(#"is (?:the|your) (?:language |ai )?model (?:up(?: and running)?|of|off|app|op|on|down|running|working|there|online|alive|answering|available|reachable)(?: right now| right| now| today)?|(?:does|will) (?:the|your) (?:language |ai )?model (?:answer|work|respond)|check (?:on )?(?:the|your) (?:language |ai )?model|can you reach (?:the|your) model"#) { _ in
            CommandPlan("health_check.model") { h in CommandResult(modelLine(await h.checkModel())) } },
        Rule(#"back[- ]?up (?:my |all my |all |your |the )?(?:data|everything)|(?:make|take|do) a back[- ]?up|back everything up"#) { _ in
            CommandPlan("data.backup") { h in
                guard await h.backUp() else { return CommandResult("The backup did not work. Nothing was changed.") }
                return CommandResult("I made a copy of my own data. Vitalis is not part of it.", undo: .never("The backup is only an extra copy, so there is nothing to take back.")) } },
    ]

    /// "Hide it" means the panel only right after it was shown: after advice it means something else.
    struct PanelOpen: RuleCommand { var rules: [Rule] { [Rule("(?:hide|close) (?:it|that)") { _ in SystemCommands.hidePanel() }] } }
    static func hidePanel() -> CommandPlan { CommandPlan("window.panel") { h in await h.hide(.panel); return CommandResult("Hidden.") } }

    // MARK: reading aloud

    private static func read(_ word: String) -> CommandPlan? {
        let lists: [DayList], name: String
        switch word {
        case "overdue", "late": lists = [.overdue]; name = "overdue"
        case "today's", "today": lists = [.overdue, .today]; name = "for today"
        case "later", "upcoming": lists = [.later]; name = "for later"
        case "undated": lists = [.noTime]; name = "without a time"
        case "done", "finished", "completed": lists = [.done]; name = "done today"
        case "open": lists = [.overdue, .today, .later, .noTime]; name = "open"
        default: return nil
        }
        return CommandPlan("list.read") { h in
            var items: [ListItem] = []
            for l in lists { items += await h.items(l) }
            guard !items.isEmpty else { return CommandResult("Nothing \(name).") }
            return Reading(items: items, at: 0).say(3, lead: "\(items.count) \(name): ")
        }
    }

    /// Where the reading stands. The titles are quoted, never looked at as words of the user.
    struct Reading: RuleCommand {
        let items: [ListItem], at: Int
        var rules: [Rule] {
            // "more more": the recogniser may write the one short word twice.
            [Rule("next(?: one)?|the next one") { _ in go(1) },
             Rule("(?:read |say |give me )?(?:more|moore|moor)(?:[.,!]? (?:more|moore|moor))?|go on|continue|the next (?:ones|three)") { _ in go(3) },
             Rule("(?:read |say )?(?:the rest|all of them|the others)") { _ in go(items.count) },
             Rule("(?:start over|from the (?:top|start|beginning)|start again)") { _ in CommandPlan("list.read") { _ in Reading(items: items, at: 0).say(3) } }]
        }
        private func go(_ n: Int) -> CommandPlan { CommandPlan("list.read") { _ in say(n) } }
        func say(_ n: Int, lead: String = "") -> CommandResult {
            guard at < items.count else { return CommandResult("That was the last one.", follow: self) }
            let end = min(items.count, at + n), left = items.count - end
            let line = lead + items[at..<end].map { Say.quoted($0.line) }.joined(separator: "; ")
            let whole = items.enumerated().map { "\($0.offset + 1). \(Say.quoted($0.element.line))" }.joined(separator: "\n")
            return CommandResult(line + (left > 0 ? "; and \(left) more. Say more." : "."), screen: whole, follow: Reading(items: items, at: end), asks: left > 0,
                                 named: NamedList(items: items.map { Referent(.task, id: $0.id, name: $0.title) }, heard: end, chosen: end - at == 1 ? at : nil))
        }
    }

    /// The last answer again; `step` changes the pace first: -1 slower, 1 faster, 0 back to normal.
    private static let paces = ["Normal speed. ", "Slower now. ", "Faster now. "]
    private static func again(_ step: Int?) -> CommandPlan {
        CommandPlan(step == nil ? "speech.repeat" : "speech.pace") { h in
            var last = await h.lastSaid()
            if let l = last, let p = paces.first(where: l.hasPrefix) { last = String(l.dropFirst(p.count)) }     // "slower, slower"
            guard let step else { return CommandResult(last ?? "There is nothing to repeat.") }
            let was = await h.pace(), all = SpeechPace.allCases, i = all.firstIndex(of: was)!
            let new = step == 0 ? SpeechPace.normal : all[min(all.count - 1, max(0, i + step))]
            guard new != was else { return CommandResult(new == .slow ? "I cannot go slower than this." : new == .fast ? "I cannot go faster than this." : "This is my normal speed.") }
            await h.setPace(new)
            return CommandResult(paces[new == .normal ? 0 : new == .slow ? 1 : 2] + (last ?? ""),
                                 undo: .restore { h in await h.setPace(was); return "Back to the speed before." })
        }
    }
    private static func heard() -> CommandPlan {
        CommandPlan("heard.last") { h in
            switch await h.lastHeard() {
            case .nothing: return CommandResult("Nothing yet, or nothing I kept.")
            case .privateWords: return CommandResult("Something private. I did not keep the words.")
            case .words(let w): return CommandResult("I heard: \"\(Say.quoted(w))\".")
            }
        }
    }
    private static func used() -> CommandPlan {
        CommandPlan("used.last") { h in
            guard let u = await h.lastAdviceUse(), !u.used.isEmpty || !u.heldBack.isEmpty else { return CommandResult("I have not given any advice yet, so nothing was used.") }
            func words(_ c: [String: Int]) -> String { Say.list(c.sorted { $0.key < $1.key }.map { "\($0.value) from \(SafetyCommands.names[$0.key] ?? $0.key)" }) }
            return CommandResult("For the last advice I used \(u.used.isEmpty ? "nothing stored" : words(u.used))." + (u.heldBack.isEmpty ? "" : " Held back: \(words(u.heldBack))."))
        }
    }

    // MARK: the Mac

    private static let paneNames: [PermissionPane: String] = [.microphone: "microphone", .speechRecognition: "speech recognition", .notifications: "notifications"]
    private static func permissionLine(_ h: any CommandHost) async -> String {
        var missing: [String] = []
        for p in PermissionPane.allCases where await h.permission(p) != true { missing.append(paneNames[p]!) }
        return missing.isEmpty ? "I have all my permissions." : "I am missing \(Say.list(missing)). Say open \(missing[0]) settings, and then allow me there by hand."
    }
    private static func permissions() -> CommandPlan { CommandPlan("permissions.check") { h in CommandResult(await permissionLine(h)) } }
    private static func pane(_ word: String) -> CommandPlan {
        let p: PermissionPane = word.hasPrefix("mic") ? .microphone : word.hasPrefix("speech") ? .speechRecognition : .notifications
        return CommandPlan("permissions.open") { h in
            guard await h.openSettings(p) else { return CommandResult("I could not open System Settings.") }
            return CommandResult("System Settings is open at \(paneNames[p]!). The switch there is yours to click.", undo: .never("I only opened a window. You can close it."))
        }
    }
    private static func modelLine(_ s: ModelState) -> String {
        switch s {
        case .ready: return "The model answers."
        case .silent: return "The model does not answer. I work by rules until it does."
        case .notSetUp: return "No model is set up. I work by rules alone."
        }
    }
    private static func selfCheck() -> CommandPlan {
        CommandPlan("health_check.all") { h in
            let q = await h.speaksReplies() ? "" : " My voice is off."
            return CommandResult("I am running. " + modelLine(await h.checkModel()) + " " + (await permissionLine(h)) + q)
        }
    }
}
