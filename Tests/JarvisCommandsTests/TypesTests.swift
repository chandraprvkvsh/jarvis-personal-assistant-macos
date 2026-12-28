import Testing
import JarvisCommands

@Suite struct TypesTests {
    @Test func tiersAreOrderedAndNameTheirConfirmation() {
        #expect(Tier.allCases.sorted() == [.R, .L, .A, .B, .H])
        #expect(Tier.allCases.map(\.confirmation) == [.none, .none, .yes, .code, .hands])
    }
    @Test func noTriggerReachesHandsOnlyAndTheWakeWordStopsAtA() {
        for t in CommandTrigger.allCases { #expect(t.highestTier < .H) }
        #expect(CommandTrigger.wakeWord.highestTier == .A); #expect(CommandTrigger.followUp.highestTier == .A); #expect(CommandTrigger.hotkey.highestTier == .B)
    }
    @Test(arguments: ["Hey Jarvis, please mute yourself now.", "mute yourself", "  Mute  yourself, thank you! ", "Jarvis. Could you mute yourself?", "Okay Jarvis, mute yourself"])
    func politenessAndTheNameAreTakenOff(_ s: String) { #expect(CommandText.plain(s) == "mute yourself") }
    @Test func theNameInsideASentenceStays() { #expect(CommandText.plain("only answer to hey Jarvis when I say so") == "only answer to hey jarvis when i say so") }
}
