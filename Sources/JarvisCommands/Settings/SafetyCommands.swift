import Foundation

/// Rows 25, 28 to 32, 34 and 40: what Jarvis may do and what the model may see. Every sentence here restricts or reads; the other direction is
/// recognised only to say where hands do it.
public struct SafetyCommands: RuleCommand {
    public init() {}
    var rules: [Rule] { Self.table }

    private static let things = #"(health|medical|relationships?|people|contacts|startup|deals?|finances?|money|spending|expenses|general|reminders|notes|memories|everything|anything)(?: data| counts| notes| details)?"#
    private static let table: [Rule] = [
        Rule(#"lock (?:yourself |everything |it all )?down|lockdown|(?:(?:hit|pull|use|engage|trigger|activate) )?(?:the |your )?kill switch(?:[,.;! ]+(?:now|right now|immediately|on|nothing (?:goes|gets|leaves)(?: (?:out|this mac|the mac|anywhere))?))*|(?:turn|switch) on (?:the |your )?kill switch|kill switch on"#) { _ in restrict("lock.down", .lockdown, "Locked down. I contact no other app and take no spoken approval.") },
        Rule(#"(?:stop|no more) talking to (?:vitalis|(?:the |any )?other apps)|(?:turn|switch) off (?:the )?link to vitalis"#) { _ in
            restrict("lock.siblings", .noSiblings, "I no longer talk to Vitalis. Health notes will not be passed on.") },
        Rule(#"(?:no more|stop|turn off|switch off|disable) (?:spoken|voice) approvals|(?:don't|do not) take (?:spoken|voice) approvals"#) { _ in
            restrict("lock.approvals", .noSpokenApprovals, "I take no more spoken approvals. Those actions need a click now.") },
        Rule(#"unlock yourself|(?:lift|end|stop) (?:the )?lockdown|(?:turn|switch) off (?:the |your )?kill switch|kill switch off|(?:start )?talk(?:ing)? to vitalis again|(?:turn|switch) on (?:the )?link to vitalis|(?:allow|turn on|switch on|enable) (?:spoken|voice) approvals(?: again)?"#) { _ in handsOnly("unlock") },

        Rule(#"what (?:can|may|does|will) the model (?:see|read|know)|what do you (?:share with|show|tell) the model|what are you sharing with the model"#) { _ in view() },
        Rule(#"(?:stop|no more) (?:sharing|showing|sending|giving) (?:my |the )?"# + things + #" (?:with|to) the model|(?:don't|do not) (?:share|show|send|give) (?:my |the )?"# + things + #" (?:with|to) the model"#) { g in withhold(g[0] + g[1]) },
        Rule(#"(?:let|allow) the model (?:to )?(?:see|read|have) .+|(?:start )?(?:share|sharing|show|showing) .+ (?:with|to) the model(?: again)?"#) { _ in handsOnly("model.allow") },

        Rule(#"(?:close|dismiss|hide) (?:the |this )?(?:safety |crisis )?card"#) { _ in handsOnly("card.close") },
        Rule(#"restore (?:my |the |a )?(?:data|backup)|(?:update|reinstall|upgrade) yourself|install (?:the|an) update"#) { _ in handsOnly("data.restore") },
        Rule(#"(?:delete|erase|edit|change|export) (?:all )?(?:my )?health (?:records?|data|log|notes)"#) { _ in handsOnly("health.change") },
    ]

    private static func restrict(_ id: String, _ r: Restriction, _ line: String) -> CommandPlan {
        CommandPlan(id) { h in
            if let why = await h.damagedSwitches() { return CommandResult(why) }
            guard await h.restrict(r) else { return CommandResult("I could not save that switch. Please quit me from the menu bar if you need me to stop.") }
            return CommandResult(line, undo: .never(Catalog.entry("unlock")?.wayOut ?? Say.failed))
        }
    }

    static let names = ["health": "health", "relationship": "relationships", "startup": "startup", "finance": "finance", "general": "general notes and reminders"]
    static func category(_ word: String) -> [String] {
        switch word {
        case "health", "medical": return ["health"]
        case "relationship", "relationships", "people", "contacts": return ["relationship"]
        case "startup", "deal", "deals": return ["startup"]
        case "finance", "finances", "money", "spending", "expenses": return ["finance"]
        case "general", "reminders", "notes", "memories": return ["general"]
        case "everything", "anything": return names.keys.sorted()
        default: return []
        }
    }
    private static func seen(_ c: [String]) -> String { c.isEmpty ? "nothing" : Say.list(c.map { names[$0] ?? $0 }) }

    private static func view() -> CommandPlan {
        CommandPlan("model.view") { h in
            let v = await h.modelView()
            guard let place = v.place else { return CommandResult("No model is set up, so it sees nothing. I work by rules alone.") }
            return CommandResult("When you ask what to do, the model may see \(seen(v.allowed)). It runs here: \(place). To understand a request it also gets your words and the titles of open reminders.")
        }
    }
    private static func withhold(_ word: String) -> CommandPlan? {
        let c = category(word)
        guard !c.isEmpty else { return nil }
        return CommandPlan("model.withhold") { h in
            let before = await h.modelView().allowed
            guard await h.withdraw(c) else { return CommandResult("I could not save that, so I hold everything back from the model for now.", undo: .never(Catalog.entry("model.allow")?.wayOut ?? Say.failed)) }
            let after = await h.modelView().allowed
            if after == before { return CommandResult("Nothing changed: the model could not see that already. When you ask what to do, it may see \(seen(after)).") }
            return CommandResult("Done. When you ask what to do, the model may now see \(seen(after)).", undo: .never(Catalog.entry("model.allow")?.wayOut ?? Say.failed))
        }
    }
}
