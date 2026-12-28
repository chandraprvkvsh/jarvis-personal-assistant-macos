import Foundation

/// Row 26. Built from the catalog, so it cannot promise what the code does not do.
public struct HelpCommands: RuleCommand {
    public init() {}

    private static let names: [CommandArea: String] = [.reminders: "reminders", .settings: "settings", .safety: "safety", .health: "health", .apps: "apps", .day: "your day"]
    private static let words: [String: CommandArea] = [
        "reminders": .reminders, "reminder": .reminders, "tasks": .reminders, "notes": .reminders, "lists": .reminders, "settings": .settings, "voice": .settings,
        "safety": .safety, "privacy": .safety, "health": .health, "vitalis": .health, "apps": .apps, "services": .apps, "day": .day, "advice": .day]

    var rules: [Rule] {
        [Rule(#"what (?:can|could) (?:you do|i (?:say|ask)(?: you)?)|help|what do you understand"#) { _ in CommandPlan("help") { _ in Self.overview } },
         Rule(#"what (?:needs|do you need) my hands(?: for)?|what can(?:'t|not) you do|help with (?:what needs )?my hands"#) { _ in CommandPlan("help") { _ in Self.hands } },
         Rule(#"(?:help(?: me)? with|what can i say (?:about|for)) (?:the |my |your )?(\w+)"#) { g in Self.words[g[0]].map { a in CommandPlan("help") { _ in Self.area(a) } } }]
    }

    static func works(_ a: CommandArea) -> [CatalogEntry] {
        Catalog.entries.filter { e in
            if case .planned = e.availability { return false }
            return e.availability != .ownerList && e.area == a && e.tier != .H && !e.phrases.isEmpty
        }
    }
    private static func table(_ es: [CatalogEntry]) -> String { es.map { "\($0.title): \"\($0.phrases[0])\"" }.joined(separator: "\n") }

    /// What the catalog, which is about commands, does not show.
    static let features = "I keep reminders, timers, notes, expenses, decisions and people, remember facts, brief your day, "
        + "search the web and pass health notes to Vitalis."
    static let more = """
        ALSO
        timers and alarms: "set a timer for 10 minutes"
        notes: "note that the office opens in March"
        memory: "remember that my gym bag is in the car"
        people and deals: "add contact Alex Example", "who do I need to follow up with"
        money and decisions: "I spent 400 rupees on lunch", "I decided to raise prices, 70% sure"
        web: "search the web for the latest Swift release"
        """

    static var overview: CommandResult {
        return CommandResult("\(features) Say help with reminders, or ask what needs my hands.",
                             screen: (CommandArea.allCases.filter { !works($0).isEmpty }.map { "\(names[$0]!.uppercased())\n\(table(works($0)))" } + [more]).joined(separator: "\n\n"))
    }
    static func area(_ a: CommandArea) -> CommandResult {
        let es = works(a)
        guard !es.isEmpty else { return CommandResult("I cannot do anything with \(names[a]!) yet.") }
        // The wake name is not spoken, so a phrase with it is only shown.
        let say = es.compactMap { e in e.phrases.first { !$0.lowercased().contains("jarvis") } }
        return CommandResult("For \(names[a]!), say for example: \(say.prefix(4).joined(separator: "; ")).\(say.count > 4 ? " The rest is on screen." : "")", screen: table(es))
    }
    static var hands: CommandResult {
        let es = Catalog.entries.filter { e in
            if case .planned = e.availability { return false }
            return e.tier == .H
        }
        return CommandResult("These need your hands: \(Say.list(es.map(\.title).filter { !$0.contains(",") })). The full list is on screen.",
                             screen: es.map { "\($0.title): \($0.wayOut ?? "by hand")" }.joined(separator: "\n"))
    }
}
