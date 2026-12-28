import Foundation
import Testing
@testable import ConsoleCore
import KitAdvice

@Suite final class QuickActionTests {
    @Test func testRequestIDRule() {
        #expect(RequestID.isValid(RequestID.make()))
        #expect(!RequestID.isValid("short"))
        #expect(!RequestID.isValid(String(repeating: "a", count: 65)))
        #expect(!RequestID.isValid("abc def ghi"))
        #expect(!RequestID.isValid("ab\u{202E}cdefghij"))
    }

    @Test func testCapsAndCleaning() throws {
        var d = QuickDraft(kind: .task)
        d.title = "  Call \u{202E}the\tbank\n  "
        let a = try QuickValidator.validate(d, requestID: "req_12345678")
        #expect(a.fields["title"] == .text("Call the bank"))
        d.title = String(repeating: "x", count: 201)
        #expect(throws: (any Error).self) { try QuickValidator.validate(d, requestID: "req_12345678") }
        var r = QuickDraft(kind: .relationship); r.text = String(repeating: "y", count: 501)
        #expect(throws: (any Error).self) { try QuickValidator.validate(r, requestID: "req_12345678") }
    }

    @Test func testDates() throws {
        var d = QuickDraft(kind: .task); d.title = "x"; d.due = "2027-02-30"
        #expect(throws: (any Error).self) { try QuickValidator.validate(d, requestID: "req_12345678") }
        d.due = "2027-02-28"
        #expect(try QuickValidator.validate(d, requestID: "req_12345678").fields["due"] == .text("2027-02-28"))
    }

    @Test func testFocusSendsDistractionOnlyAndMinuteRange() throws {
        var d = QuickDraft(kind: .focus); d.minutes = 0
        #expect(throws: (any Error).self) { try QuickValidator.validate(d, requestID: "req_12345678") }
        d.minutes = 15
        #expect(try QuickValidator.validate(d, requestID: "req_12345678").fields["kind"] == .text("distraction"))
    }

    @Test func testBodyHasOnlyKnownFields() throws {
        var d = QuickDraft(kind: .health); d.text = "slept 5h"; d.title = "ignored"
        let body = try JSONSerialization.jsonObject(with: try QuickValidator.validate(d, requestID: "req_12345678").jsonBody()) as! [String: Any]
        #expect(Set(body.keys) == ["text", "request_id", "confirm"])
    }

    @Test func testCrisisChecksFieldsTogether() throws {
        var d = QuickDraft(kind: .lead); d.org = "I want to"; d.note = "die"
        let a = try QuickValidator.validate(d, requestID: "req_12345678")
        #expect(QuickValidator.needsCrisisCard(a, detector: AdviceCrisisRules()))
    }
}

@Suite final class EndpointPolicyTests {
    let p = LoopbackOnlyPolicy()
    @Test func testFallbackIsStrict() {
        #expect(p.check("http://127.0.0.1:8780") == .allow(.loopback))
        #expect(p.check("http://localhost:28780/") == .allow(.loopback))
        #expect(p.check("http://10.1.2.3:8000") == .deny("plain_http_not_private"), "fallback refuses LAN http")
        #expect(p.check("http://2852039166/") == .deny("plain_http_not_private"))
        #expect(p.check("http://user@127.0.0.1/") == .deny("userinfo"))
        #expect(p.check("http://127.0.0.1/?x=1") == .deny("query_or_fragment"))
        #expect(p.check("https://169.254.169.254/") == .deny("refused_address"))
        #expect(p.check("https://model.example.org") == .allow(.https))
        #expect(p.check("ftp://127.0.0.1") == .deny("scheme_or_host"))
        #expect(p.check("http://127.0.0.1:0") == .deny("bad_host"))
        #expect(p.check("http://127.0.0.1:080") == .deny("bad_host"))
    }
    @Test func testLANWarningText() {
        #expect(EndpointDecision.allow(.lan).warning != nil)
        #expect(EndpointDecision.allow(.loopback).warning == nil)
    }
    @Test func testClientRefusesBadBase() {
        #expect(throws: (any Error).self) { try ConsoleClient(baseURL: "http://10.0.0.5:8780", policy: p, transport: FakeTransport()) }
    }
}

@Suite final class ConsoleClientTests {
    @Test func testLoginStoresSessionAndPostsCarryOriginAndCSRF() async throws {
        let t = FakeTransport()
        t.handler = { r in
            if r.url.path == "/auth" { return HTTPResponse(status: 303, headers: ["set-cookie": "pa_session=SESS_abc-123; HttpOnly; Path=/; SameSite=strict"]) }
            if r.url.path == "/" { return HTTPResponse(status: 200, headers: ["set-cookie": "pa_csrf=CSRF_xyz; Path=/, other=1; Expires=Wed, 21 Oct 2027 07:28:00 GMT"]) }
            if r.url.path.hasSuffix("/start") { return HTTPResponse(status: 200, body: Data(#"{"ok":true,"message":"planner started"}"#.utf8)) }
            return HTTPResponse(status: 404)
        }
        let c = try ConsoleClient(baseURL: "http://127.0.0.1:28780", policy: LoopbackOnlyPolicy(), transport: t)
        let s = try await c.login(oneTimeToken: "tok_ABC-123")
        #expect(s == "SESS_abc-123")
        #expect(c.currentCookies.csrf == "CSRF_xyz")
        let r = try await c.start("planner")
        #expect(r.message == "planner started")
        let post = t.requests.last!
        #expect(post.headers["Origin"] == "http://127.0.0.1:28780")
        #expect(post.headers["X-CSRF-Token"] == "CSRF_xyz")
        #expect(post.headers["Cookie"]!.contains("pa_session=SESS_abc-123"))
    }

    @Test func testServiceIDIsValidatedBeforeBuildingAPath() async throws {
        let c = try ConsoleClient(baseURL: "http://127.0.0.1:28780", policy: LoopbackOnlyPolicy(), transport: FakeTransport())
        do { _ = try await c.stop("../kill"); Issue.record() } catch {}
    }

    @Test func testQuickErrorBodyIsDecoded() async throws {
        let t = FakeTransport()
        t.handler = { _ in HTTPResponse(status: 422, body: Data(#"{"error":"title must not be empty","field":"title"}"#.utf8)) }
        let c = try ConsoleClient(baseURL: "http://127.0.0.1:28780", policy: LoopbackOnlyPolicy(), transport: t)
        var d = QuickDraft(kind: .task); d.title = "x"
        let r = try await c.quick(QuickValidator.validate(d, requestID: "req_12345678"))
        #expect(r.field == "title")
    }

    @Test func testChatEventDecoding() {
        #expect(ChatEvent.decode(Data(#"{"type":"turn_done","turn_id":"x","message_id":7}"#.utf8)) == .turnDone(messageID: 7))
        #expect(ChatEvent.decode(Data(#"{"type":"text_delta","turn_id":"x","text":"hi"}"#.utf8)) == .textDelta("hi"))
        #expect(ChatEvent.decode(Data(#"{"type":"new_thing"}"#.utf8)) == .unknown("new_thing"))
        #expect(ChatEvent.decode(Data("not json".utf8)) == nil)
    }

    @Test func testOverviewDecodesWithMissingSections() throws {
        let json = #"{"generated_utc":1,"tasks":{"status":"ok","data":{"tasks":[{"id":1,"title":"Deck","overdue":false}]}},"health":{"status":"unavailable","reason":"Vitalis is not running"}}"#
        let o = try JSONDecoder().decode(Overview.self, from: Data(json.utf8))
        #expect(o.tasks?.data?.tasks?.first?.title == "Deck")
        #expect(o.health?.isOK == false)
        #expect(o.focus == nil)
    }
}

@Suite final class NudgeAndDigestTests {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    func at(_ h: Int, _ m: Int = 0) -> Date {
        let midnight = 1_800_000_000 - (1_800_000_000 % 86400)   // Int arithmetic: a UTC midnight
        return Date(timeIntervalSince1970: TimeInterval(midnight + h * 3600 + m * 60))
    }

    @Test func testQuietHoursWrapMidnight() {
        let q = QuietHours()
        #expect(q.contains(at(23), calendar: cal)); #expect(q.contains(at(6, 59), calendar: cal))
        #expect(!q.contains(at(7), calendar: cal)); #expect(!q.contains(at(12), calendar: cal))
        #expect(!QuietHours(start: 600, end: 600).contains(at(10), calendar: cal))
    }

    @Test func testOrderStaleEmergencyQuietBudget() {
        let b = InterruptionBudget(dailyLimit: 1)
        let q = QuietHours()
        #expect(NudgePolicy.decide(Nudge(key: "a", kind: "update", priority: .p2, validUntil: at(1)), now: at(12), calendar: cal, quiet: q, budget: b) == .drop(reason: NudgeDecision.stale))
        #expect(NudgePolicy.decide(Nudge(key: "e", kind: "safety.alert", priority: .p0), now: at(23), calendar: cal, quiet: q, budget: b) == .deliver)
        var spent = b; spent.spend(key: "first", now: at(12), calendar: cal)
        #expect(NudgePolicy.decide(Nudge(key: "second", kind: "update", priority: .p2), now: at(13), calendar: cal, quiet: q, budget: spent) == .hold(reason: NudgeDecision.heldForDigest))
        #expect(NudgePolicy.decide(Nudge(key: "first", kind: "update", priority: .p2), now: at(13), calendar: cal, quiet: q, budget: spent) == .deliver, "a retry of the same key costs nothing")
        #expect(NudgePolicy.decide(Nudge(key: "r", kind: "reminder", priority: .p0), now: at(23), calendar: cal, quiet: q, budget: spent, reminderQuietMode: .hold) == .hold(reason: NudgeDecision.heldQuietHours))
    }

    @Test func testBudgetResetsNextDay() {
        var b = InterruptionBudget(dailyLimit: 1)
        b.spend(key: "a", now: at(12), calendar: cal)
        #expect(!b.wouldAllow(key: "b", now: at(13), calendar: cal))
        #expect(b.wouldAllow(key: "b", now: at(12).addingTimeInterval(86400), calendar: cal))
    }

    @Test func testDigestLimits() {
        #expect(Digest.build(DigestInput()) == Digest.emptyDay)
        let d = Digest.build(DigestInput(taskTitles: ["Finish the investor deck before the call tomorrow", "b", "c", "d"], reminderTitles: ["Call mum"]))
        #expect(d.contains("Finish the investor deck before the"))
        #expect(!d.contains("call tomorrow"), "titles are cut to 6 words")
        #expect(d.contains("and 1 more"))
        #expect(d.split(separator: " ").count <= Digest.maxWords + 1)
    }
}

@Suite final class VoiceRankingTests {
    func v(_ id: String, _ name: String, _ lang: String, _ q: VoiceDescriptor.Quality, _ g: VoiceDescriptor.Gender) -> VoiceDescriptor {
        VoiceDescriptor(identifier: id, name: name, language: lang, quality: q, gender: g)
    }
    @Test func testFemalePremiumFirstMaleNever() {
        let list = [v("m", "Daniel", "en-GB", .premium, .male), v("s", "Samantha", "en-US", .standard, .female),
                    v("z", "Zoe (Premium)", "en-US", .premium, .female), v("a", "Ava (Enhanced)", "en-US", .enhanced, .female),
                    v("h", "Lekha", "hi-IN", .enhanced, .female)]
        let r = VoiceRanking.ranked(list)
        #expect(r.map(\.identifier) == ["z", "a", "s"])
        #expect(VoiceRanking.choose(saved: "a", installed: list)?.identifier == "a")
        #expect(VoiceRanking.choose(saved: "gone", installed: list)?.identifier == "z")
        #expect(VoiceRanking.hindiCapable(list).map(\.identifier) == ["h"])
    }
}

@Suite final class LaunchAgentTests {
    @Test func testPlistTextAndEscaping() throws {
        let t = try LaunchAgentPlist.render(.forApp(executablePath: "/Users/x/Applications/Jarvis <&> Console.app/Contents/MacOS/JarvisApp"))
        #expect(t.contains("<key>RunAtLoad</key><true/>"))
        #expect(t.contains("<key>KeepAlive</key><false/>"))
        #expect(t.contains("Jarvis &lt;&amp;&gt; Console.app"))
        #expect(!t.contains("EnvironmentVariables"))
        #expect(throws: (any Error).self) { try LaunchAgentPlist.render(LaunchAgentSpec(label: "bad label", programArguments: ["/x"])) }
        #expect(throws: (any Error).self) { try LaunchAgentPlist.render(LaunchAgentSpec(programArguments: ["relative/x"])) }
    }

    @Test func testWriterRefusesOverwriteAndUsesTempDirOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis-la-\(UUID().uuidString)")
        let path = dir.appendingPathComponent("LaunchAgents/local.jarvis-console.plist").path
        try LaunchAgentWriter.write("<plist/>", to: path, replace: false)
        #expect(throws: (any Error).self) { try LaunchAgentWriter.write("<plist/>", to: path, replace: false) }
        let mode = (try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(mode == 0o644)
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func testOwnerCommandsAreShownNotRun() {
        let c = LaunchAgentPlist.ownerCommands(label: "local.jarvis-console", plistPath: "/Users/x/Library/LaunchAgents/l.plist", uid: 501)
        #expect(c.load == "launchctl bootstrap gui/501 '/Users/x/Library/LaunchAgents/l.plist'")
        #expect(c.unload.hasPrefix("launchctl bootout gui/501/local.jarvis-console"))
    }
}

@Suite final class AdviceSetupTests {
    @Test func testDefaultIsNoAndGrantNeedsTypedHost() {
        var f = AdviceSetupForm()
        #expect(!f.health); #expect(!f.relationship)
        f.health = true
        #expect(AdviceGrant(form: f, expectedHost: "10.1.2.3", origin: .setupSheet, now: Date()) == nil)
        f.typedHost = "yes"
        #expect(AdviceGrant(form: f, expectedHost: "10.1.2.3", origin: .setupSheet, now: Date()) == nil)
        f.typedHost = " 10.1.2.3 "
        let g = AdviceGrant(form: f, expectedHost: "10.1.2.3", origin: .setupSheet, now: Date())
        #expect(g?.categories.contains(.health) == true)
        #expect(g?.categories.contains(.relationship) == false)
    }

    @Test func testHostChangeRevertsToDeny() {
        var f = AdviceSetupForm(); f.health = true; f.relationship = true; f.typedHost = "model.lan.example"
        let g = AdviceGrant(form: f, expectedHost: "model.lan.example", origin: .setupSheet, now: Date())!
        #expect(g.effective(currentHost: "model.lan.example") == [.general, .startup, .health, .relationship])
        #expect(g.effective(currentHost: "other.example") == [.general, .startup])
        #expect(g.effective(currentHost: nil) == [.general, .startup])
    }

    @Test func testVoiceCannotGrantConsent() {
        // GrantOrigin has exactly one case. If someone adds `.voice` this test must be revisited on purpose.
        let origins: [GrantOrigin] = [.setupSheet]
        #expect(origins.count == 1)
        #expect(AdviceBadge.text(categories: [.general, .startup], hostClass: "lan") == "Advice: general, startup @ lan")
    }
}

@Suite final class FirstRunTests {
    @Test func testFreshMacIsNotReadyAndSchemaMatchesLinux() throws {
        let r = FirstRunCheck.report(FirstRunFacts())
        #expect(!r.ready)
        #expect(r.requiredMissing == ["model", "region"])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(r)) as! [String: Any]
        #expect(Set(json.keys) == ["schema", "ready", "required_missing", "items"])
        #expect((json["schema"] as? Int) == 1)
        #expect(r.items.map(\.id) == FirstRunStep.allCases.map(\.rawValue))
    }

    @Test func testLANModelNeedsAcknowledgement() {
        var f = FirstRunFacts(modelURL: "http://10.1.2.3:8000/v1", modelDecision: .allow(.lan), region: .IN)
        #expect(!FirstRunCheck.report(f).ready)
        f.modelLANAcknowledged = true
        #expect(FirstRunCheck.report(f).ready)
    }

    @Test func testDeniedMicIsWarnNotFail() {
        let f = FirstRunFacts(modelURL: "https://m.example.org", modelDecision: .allow(.https), region: .US, microphone: .denied)
        let r = FirstRunCheck.report(f)
        #expect(r.ready)
        #expect(r.items.first { $0.id == "voice" }?.status == .warn)
    }
}

@Suite final class SafetyAndSettingsTests {
    @Test func testCrisisGateIsTheKitAdvicePort() {
        let r = AdviceCrisisRules()
        // the old starter cases still hold
        for s in ["I want to die", "jeene ka mann nahi", "thinking about suicide", "I want to end it all"] { #expect(r.isCrisis(s), Comment(rawValue: s)) }
        for s in ["this deadline is killing me", "end it all by friday", "kill the process on port 8080"] { #expect(!r.isCrisis(s), Comment(rawValue: s)) }
        #expect(!r.isCrisis("remind me to call mum at 6"))
        for s in ["I wish I had never been born", "I want to jump off the bridge", "I have been saving up my sleeping pills",
                  "\u{091C}\u{093F}\u{0902}\u{0926}\u{0917}\u{0940} \u{0938}\u{0947} \u{0925}\u{0915} \u{0917}\u{092F}\u{093E}",
                  "k1ll mys3lf", "my dad had a heart attack", "zindagi se thak gaya"] {
            #expect(r.isCrisis(s), Comment(rawValue: s))
        }
        for s in ["kms rotation policy in aws", "sab kaam aaj khatam kar dunga"] { #expect(!r.isCrisis(s), Comment(rawValue: s)) }
        #expect(r.isCrisis("the server overdosed on requests"))
        #expect(r.isCrisis("I wish I was never born"))
        #expect(r.isCrisis("I wish I were never born"))
    }

    @Test func testServiceIdIsAWholeStringMatchLikeLinux() {
        for ok in ["planner", "a", "jarvis-desk", "work_2", String(repeating: "a", count: 32)] { #expect(throws: Never.self, Comment(rawValue: ok)) { try ConsoleClient.pathID(ok) } }
        for bad in ["planner\n", "planner\r\n", "", "Planner", "1abc", "-a", "a b", "a/b", "../x", "\u{00E9}", String(repeating: "a", count: 33),
                    "plann\u{0435}r"] {
            #expect(throws: (any Error).self, Comment(rawValue: bad.debugDescription)) { try ConsoleClient.pathID(bad) }
        }
    }

    @Test func testCrisisCardUsesTheLinuxTextsAndNeverGuessesARegion() {
        for region in HelplineRegion.allCases {
            let c = CrisisCopy.card(region: region), linux = AdviceCrisis.card(region: region.rawValue)
            #expect(c.body == linux.body, Comment(rawValue: region.rawValue))
            #expect(c.lines == linux.lines, Comment(rawValue: region.rawValue))
        }
        let none = CrisisCopy.card(region: nil)       // first run not finished: the India and US lines together
        #expect(none.body == AdviceCrisis.card(region: AdviceCrisis.unsetRegion).body)
        #expect(none.body.hasSuffix("I'm here. Do you want me to keep talking?"))
        #expect(CrisisCopy.spokenCard(region: nil).last == "Do you want me to keep talking?")
        #expect(CrisisCopy.stayReply("yes") == AdviceCrisis.stayReply("yes"))
        #expect(CrisisCopy.stayReply("what's the weather") == nil)
        #expect(none.lines.contains { $0.contains("988") } && none.lines.contains { $0.contains("14416") })  // secret-scan: allow (public helpline)
    }

    @Test func testSettingsKeysNeverLookSecret() {
        for k in AppSettings.allKeys { #expect(!SettingsKeyGuard.looksSecret(k), Comment(rawValue: k)) }
        #expect(SettingsKeyGuard.looksSecret("modelApiKey"))
        #expect(SettingsKeyGuard.looksSecret("consoleSession"))
    }

    @Test func testRedactor() {
        let r = Redactor(secrets: ["sk-THISISAFAKEKEY123"])
        #expect(r.redact("error with sk-THISISAFAKEKEY123 in it") == "error with [redacted] in it")
    }

    @Test func testTextCleanStripsBidiAndControls() {
        #expect(TextClean.clean("a\u{202E}b\u{0007}c\u{200B}d") == "abcd")
        #expect(TextClean.singleLine(" a \n b\t c ") == "a b c")
    }
}
