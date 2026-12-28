import Testing
@testable import KitVoice

@Suite struct EchoGuardTests {
    @Test func tokensInsideTheIntervalOrTailAreEcho() {
        var g = EchoGuard()
        g.began(at: 10, text: "Done."); g.ended(at: 12)
        #expect(!g.isEcho(9.9, tail: 0.6))
        #expect(g.isEcho(10, tail: 0.6)); #expect(g.isEcho(12.5, tail: 0.6))
        #expect(!g.isEcho(12.7, tail: 0.6)); #expect(!g.isEcho(12.3, tail: 0.25))
    }
    @Test func anOpenIntervalCoversEverythingAfterIt() {
        var g = EchoGuard(); g.began(at: 10, text: "x")
        #expect(g.isEcho(500, tail: 0)); #expect(g.isSpeaking)
    }
    @Test func selfTextNeedsSixtyPercentOverlapWithinTenSeconds() {
        var g = EchoGuard(); g.began(at: 0, text: "I will remind you to call the bank at five."); g.ended(at: 3)
        let c = WakeConfig()
        #expect(g.isSelfText("remind you to call the bank", now: 5, config: c))
        #expect(!g.isSelfText("remind you to call the bank", now: 14, config: c))
        #expect(!g.isSelfText("what is the weather in Delhi", now: 5, config: c))
        #expect(!g.isSelfText("the bank", now: 5, config: c), "short answers are left to the time guard")
    }
    @Test func oldIntervalsAreForgotten() {
        var g = EchoGuard()
        for i in 0..<500 { g.began(at: Double(i) * 10, text: "a"); g.ended(at: Double(i) * 10 + 1) }
        #expect(g.count < 20)
    }
}

@Suite struct WakeBudgetTests {
    @Test func moreThanSixCandidatesInAMinutePause() {
        var b = WakeBudget()
        let started = (0..<7).map { b.recordUnconfirmed(at: Double($0)) }
        #expect(started == [false, false, false, false, false, false, true])
        #expect(b.isPaused(at: 100)); #expect(!b.isPaused(at: 307))
    }
    @Test func slowCandidatesDoNotPause() {
        var b = WakeBudget()
        let started = (0..<50).map { b.recordUnconfirmed(at: Double($0) * 11) }
        #expect(!started.contains(true))
    }
    @Test func threeBareWakesInARowRequireThePrefix() {
        var b = WakeBudget()
        var started = [b.recordBareWake(at: 1), b.recordBareWake(at: 2)]
        b.recordCommand()
        started += [3, 4, 5].map { b.recordBareWake(at: $0) }
        #expect(started == [false, false, false, false, true])
        #expect(b.prefixRequired(at: 600)); #expect(!b.prefixRequired(at: 606))
    }
    @Test func bareWakesFarApartDoNotAsk() {
        var b = WakeBudget()
        let started = [0.0, 1000, 2000, 3000, 3100, 3200].map { b.recordBareWake(at: $0) }
        #expect(started == [false, false, false, false, false, true])
    }
}

@Suite struct SpokenTextPolicyTests {
    @Test(arguments: [
        "I'm Jarvis, your assistant.", "Jarvis here.", "JARVIS's list", "Say \"Hey Jarvis\" to start", "J.A.R.V.I.S. is on", "J a r v i s",
        "ＪＡＲＶＩＳ", "Jar\u{200B}vis", "JarvisReminder is running", "jarvisctl", "Járvis", "जार्विस सुनो", "Jarvis Jarvis",
        "Jar-vis", "J-A-R-V-I-S", "JarJarvisvis", "Hey\nJarvis",
    ]) func theNameNeverSurvives(_ t: String) {
        let out = SpokenTextPolicy.scrub(t)
        #expect(!SpokenTextPolicy.containsWakeName(out), "\(out)")
        #expect(SpokenTextPolicy.scrub(out) == out)
        #expect(WakeMatcher().volatileMatch(out.split(separator: " ").map(String.init)) == nil)
    }
    @Test(arguments: ["Two reminders are overdue.", "Travis called at 5:30.", "The jar visibly broke.", "Ajar, visit later", ""])
    func otherTextIsUntouched(_ t: String) { #expect(SpokenTextPolicy.scrub(t) == t) }
    @Test func possessiveReadsNaturally() { #expect(SpokenTextPolicy.scrub("Open Jarvis's menu") == "Open my menu") }
    @Test func fixedLinesAreClean() {
        for l in FixedLine.allCases { #expect(!SpokenTextPolicy.containsWakeName(l.rawValue)) }
    }
}
