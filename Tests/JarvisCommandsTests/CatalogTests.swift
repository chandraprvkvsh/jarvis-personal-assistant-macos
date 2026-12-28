import Testing
import Foundation
import JarvisCore
import KitVoice
import ConsoleCore
@testable import JarvisCommands

@Suite struct CatalogTests {
    static let mine = Catalog.entries.filter { $0.availability == .command }
    static let others = Catalog.entries.filter { $0.availability != .command }
    static func plan(_ s: String) -> CommandPlan? {
        CommandRouter.standard.lazy.compactMap { $0.match(CommandText.plain(s), context: CommandContext(trigger: .wakeWord)) }.first
    }

    @Test func everyRowOfTheDesignIsThereOnceInOrder() {
        #expect(Set(Catalog.entries.map(\.row)) == Set(1...51)); #expect(Catalog.entries.map(\.row) == Catalog.entries.map(\.row).sorted())
        #expect(Set(Catalog.entries.map(\.id)).count == Catalog.entries.count); #expect(Set(Catalog.entries.map(\.tool)).count == Catalog.entries.count)
    }
    @Test(arguments: mine) func everyPhraseReachesItsEntry(_ e: CatalogEntry) {
        for p in e.phrases {
            for form in [p, "Jarvis, \(p).", "Hey Jarvis, please \(p)", p.uppercased() + "!"] { #expect(Self.plan(form)?.id == e.id, "\(form)") }
        }
        #expect(!e.phrases.isEmpty || e.tier == .H)
    }
    /// What other parts of Jarvis answer, or nobody yet, is left alone.
    @Test(arguments: others) func otherPhrasesAreNotTaken(_ e: CatalogEntry) { for p in e.phrases where e.id != "launch.list" { #expect(Self.plan(p) == nil, "\(p)") } }
    @Test(arguments: ["remind me to mute yourself", "remind me to back up my data", "quit smoking", "help me", "help with the homework", "read the contract before Monday", "I want to change my voice lessons to Friday",
                      "restart the router at five", "show me the panel notes", "lock the door", "stop sharing", "quiet hours tomorrow", "close the deal with Acme", "stop", "yes", "no", "more", "next", "the second one",
                      "undo", "what should I do", "what else", "hide it", "note that the model can see everything", "I quit my gym", "delete the health insurance reminder", "the model must be up by nine", "call the bank and quit"])
    func ordinarySentencesAreNotTaken(_ s: String) { #expect(Self.plan(s) == nil) }

    @Test func confirmationFollowsTheTier() {
        for e in Catalog.entries { #expect(e.confirm == e.tier.confirmation); if e.tier == .H { #expect(e.wayOut != nil, "\(e.id)") } }
    }
    @Test func theMacTableAddsToTheLinuxTableAndNeverOverlapsIt() {
        #expect(Set(Catalog.macApprovals.keys).isDisjoint(with: VoiceApprovalPolicy.table.keys))
        #expect(Set(Catalog.macApprovals.keys) == Set(["battery.on", "wake.plain", "language", "speech_model.download", "app.quit", "app.restart", "launch.shortcut"].map { "jarvis." + $0 }))
        for e in Catalog.entries { #expect(VoiceApprovalPolicy.voiceClass(tool: e.tool, dataClass: .general, origin: "router") == .physical, "the console's own manager still refuses it") }
    }
    @Test func noToolNameIsAboutConsentOrAdvice() { for e in Catalog.entries { #expect(e.tool.range(of: "consent|advice", options: .regularExpression) == nil) } }

    // Help
    @Test func helpIsShortAndPromisesOnlyWhatWorks() async throws {
        let d = Desk()
        let h = try #require(await d.say("what can you do"))
        #expect(h.spoken.split(separator: " ").count <= 40, "\(h.spoken)"); #expect(!h.spoken.contains("apps"), "nothing there works yet")
        let hands = try #require(await d.say("what needs my hands"))
        for e in Catalog.entries {
            let planned = if case .planned = e.availability { true } else { false }
            #expect(!(planned && (h.screen + hands.screen).contains(e.title + ":")), "\(e.id)")
            if e.tier == .H, !planned { #expect(hands.screen.contains(e.title)) }
        }
        for a in ["reminders", "settings", "safety", "health", "my day"] { #expect(await d.say("help with \(a)")?.spoken.hasPrefix("For ") == true) }
        #expect(await d.say("help with apps")?.spoken.contains("yet") == true, "the list of the owner answers this in the app")
    }

    @Test func theDocumentIsUpToDate() throws {
        let f = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("docs/VOICE_COMMANDS.md")
        if ProcessInfo.processInfo.environment["WRITE_DOCS"] == "1" { try Catalog.document.write(to: f, atomically: true, encoding: .utf8) }
        #expect(try String(contentsOf: f, encoding: .utf8) == Catalog.document)
    }
}
