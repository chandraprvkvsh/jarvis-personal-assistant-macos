import Testing
@testable import KitVoice

private func tokens(_ spec: String, confidence: Double? = 0.9) -> [HeardToken] {
    spec.split(separator: " ").map { w in
        let p = w.split(separator: "@"); let r = p[1].split(separator: "-").map { Double($0)! }
        return HeardToken(String(p[0]), start: r[0], end: r[1], confidence: confidence)
    }
}
private func text(_ m: WakeMatch?) -> String? { m.map { $0.command.map(\.text).joined(separator: " ") } }

@Suite struct WakeMatcherTests {
    let m = WakeMatcher()

    @Test func wakeThenCommand() {
        let r = m.match(tokens("Jarvis,@1-2 call@2-2.3 the@2.3-2.5 bank@2.5-3"), previousSpeechEnd: nil)
        #expect(text(r) == "call the bank")
        #expect(r?.start == 1)
    }

    @Test(arguments: ["Hey", "Hello", "OK", "Okay", "Hi", "hey,"]) func prefixes(_ p: String) {
        let r = m.match(tokens("\(p)@1-1.3 JARVIS.@1.3-2 stop@2-2.4"), previousSpeechEnd: nil)
        #expect(text(r) == "stop")
        #expect(r?.hasPrefix == true)
        #expect(r?.start == 1)
    }

    @Test(arguments: ["Travis", "Jarvik", "Davis", "service", "harvest", "Jarvi", "Jar", "Java"]) func nearNames(_ n: String) {
        #expect(m.match(tokens("\(n),@1-2 stop@2-2.4"), previousSpeechEnd: nil) == nil)
    }

    @Test func deniedWordsCanNeverBeAliases() {
        var c = WakeConfig(); c.aliases = ["travis", "service", "jarvus"]
        let m = WakeMatcher(config: c)
        #expect(m.match(tokens("Travis@1-2"), previousSpeechEnd: nil) == nil)
        #expect(m.match(tokens("service@1-2"), previousSpeechEnd: nil) == nil)
        #expect(m.match(tokens("Jarvus@1-2"), previousSpeechEnd: nil) != nil)
    }

    @Test(arguments: ["Jarvis's", "Jarvis\u{2019}s", "Jargis.", "Yarbus,"]) func measuredAliases(_ n: String) {
        #expect(m.match(tokens("\(n)@1-2 stop@2-2.4"), previousSpeechEnd: nil) != nil)
    }

    @Test func nameInsideASentenceNeverWakes() {
        #expect(m.match(tokens("I@1-1.3 told@1.3-1.5 Jarvis@1.5-2.2 yesterday@2.2-2.6"), previousSpeechEnd: nil) == nil)
    }

    @Test func nameRightAfterEarlierSpeechNeverWakes() {
        #expect(m.match(tokens("Jarvis@5.2-5.8 yesterday@5.8-6.2"), previousSpeechEnd: 5.0) == nil)
        #expect(m.match(tokens("Jarvis@5.6-6.1 stop@6.1-6.4"), previousSpeechEnd: 5.0) != nil)
    }

    /// The recogniser stretches a word over the pause that follows it ("something." 1.56-2.94 for a 0.6 s word).
    @Test func pauseHiddenInAStretchedWordStillCounts() {
        let r = m.match(tokens("saying@1.44-1.56 something.@1.56-2.94 Jarvis,@2.94-3.9 stop.@3.9-4.8"), previousSpeechEnd: nil)
        #expect(text(r) == "stop.")
    }

    @Test func lowConfidenceWakeIsRefusedAndMissingConfidenceIsNot() {
        #expect(m.match(tokens("Jarvis@1-2", confidence: 0.05), previousSpeechEnd: nil) == nil)
        #expect(m.match(tokens("Jarvis@1-2", confidence: nil), previousSpeechEnd: nil) != nil)
    }

    @Test(arguments: ["Jarvis,@1-1.5 Jarvis,@1.6-2.1 stop@2.2-2.5", "Jarvis@1-1.5 hey@1.6-1.8 Jarvis@1.8-2.2 stop@2.2-2.5"])
    func theNameSaidAgainIsNotPartOfTheCommand(_ spec: String) {
        #expect(text(m.match(tokens(spec), previousSpeechEnd: nil)) == "stop")
    }

    @Test func prefixCanBeRequired() {
        #expect(m.match(tokens("Jarvis@1-2 stop@2-3"), previousSpeechEnd: nil, prefixRequired: true) == nil)
        #expect(m.match(tokens("Hey@1-1.3 Jarvis@1.3-2 stop@2-3"), previousSpeechEnd: nil, prefixRequired: true) != nil)
    }

    @Test func notAllowedTokensAreSkipped() {
        let r = m.match(tokens("Jarvis@1-2 stop@2-2.4 Jarvis@5-6 go@6-6.3"), previousSpeechEnd: nil) { $0.start > 4 }
        #expect(text(r) == "go")
    }

    @Test func volatileTextMustBeginWithTheName() {
        #expect(m.volatileMatch(["Jarvis,", "call"])?.command == ["call"])
        #expect(m.volatileMatch(["hey", "Jarvis"])?.command == [])
        #expect(m.volatileMatch(["I", "told", "Jarvis"]) == nil)
        #expect(m.volatileMatch(["Jar"]) == nil)
        #expect(m.volatileMatch(["hey"]) == nil)
    }
}

@Suite struct BuiltInCommandTests {
    @Test(arguments: ["stop", "Stop.", "stopped.", "Cancel", "quiet", "be quiet", "enough", "that's enough", "Stop, please."])
    func stop(_ t: String) { #expect(BuiltInCommand.match(t) == .stop) }

    @Test(arguments: ["stop listening", "Stopped listening.", "go to sleep", "Go to sleep now"])
    func sleep(_ t: String) { #expect(BuiltInCommand.match(t) == .handsFreeOff) }

    @Test(arguments: ["never mind", "Nevermind.", "Never mind that"])
    func drop(_ t: String) { #expect(BuiltInCommand.match(t) == .neverMind) }

    @Test func listen() {
        #expect(BuiltInCommand.match("listen") == .listen(rest: ""))
        #expect(BuiltInCommand.match("Listen, I need to call the bank") == .listen(rest: "I need to call the bank"))
        #expect(BuiltInCommand.match("listen to the voicemail") == nil)
    }

    @Test(arguments: ["cancel my meeting", "stop the timer", "quiet hours start when", "remind me to stop", "", "enough milk?"])
    func commandsThatOnlyStartLikeOne(_ t: String) { #expect(BuiltInCommand.match(t) == nil) }
}
