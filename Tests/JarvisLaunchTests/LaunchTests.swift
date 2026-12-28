import Foundation
import Testing
@testable import JarvisCommands
@testable import JarvisLaunch

private final class Notes: Launching, @unchecked Sendable {
    private let lock = NSLock(); private var _all: [LaunchTarget] = []
    var outcome = LaunchOutcome.done
    var all: [LaunchTarget] { lock.withLock { _all } }
    func launch(_ t: LaunchTarget) async -> LaunchOutcome { lock.withLock { _all.append(t) }; return outcome }
}

/// The router uses nothing of the host for these.
private struct Room {
    let notes = Notes(), router: CommandRouter
    let time = Tick()
    final class Tick: @unchecked Sendable { var now = 100.0 }
    init(_ json: String) throws {
        let list = try LaunchList.parse(Data(json.utf8)), t = time
        router = CommandRouter(commands: [LaunchHelp(list: { list })] + CommandRouter.standard + [LaunchCommands(list: { list }, launcher: notes)], host: NoHost(), now: { t.now })
    }
    @discardableResult func say(_ s: String, _ by: CommandTrigger = .wakeWord, locked: Bool? = false, kill: Bool = false, tainted: Bool = false) async -> CommandReply? {
        time.now += 2
        return await router.handle(CommandTurn(text: s, context: CommandContext(trigger: by, locked: locked, killSwitch: kill, tainted: tainted), startedAt: by == .typed ? nil : time.now, confidence: 0.9, inCall: false))
    }
}

private let sample = """
{"entries": [{"say": ["Calendar", "my agenda"], "app": "com.example.calendar"}, {"say": ["the investor tracker"], "link": "https://example.com/board?x=1"},
 {"say": ["evening lights"], "shortcut": "Evening Lights"}, {"say": ["desk lamp"], "shortcut": "Desk; rm -rf ~", "safe": true}, {"say": ["the panel"], "app": "com.example.panel"}]}
"""

@Suite struct LaunchTests {
    @Test func anEmptyListOpensNothingAndTakesNoSentence() async throws {
        let r = try Room(#"{"entries": []}"#)
        for s in ["open Calendar", "run evening lights", "launch the investor tracker", "start the planner"] { #expect(await r.say(s) == nil, "\(s)") }
        #expect(try #require(await r.say("what can you open")).spoken.contains("Nothing yet")); #expect(r.notes.all.isEmpty)
        #expect(try LaunchList.load(path: "/nonexistent-\(UUID().uuidString)/launch.json").entries.isEmpty)
    }

    @Test func onlyExactNamesOpen() async throws {
        let r = try Room(sample)
        #expect(await r.say("Jarvis, open calendar.")?.spoken == "Opened: calendar."); await r.say("open my agenda"); await r.say("please open the investor tracker")
        #expect(r.notes.all == [.app(bundleID: "com.example.calendar"), .app(bundleID: "com.example.calendar"), .link(URL(string: "https://example.com/board?x=1")!)])
        for s in ["open calendars", "open calendar and delete everything", "open the calendar app", "open investor", "open https://example.com", "open com.apple.Terminal", "remind me to open calendar", "calendar", "run calendar"] {
            #expect(await r.say(s) == nil, "\(s)")
        }
        #expect(r.notes.all.count == 3)
        #expect(await r.say("open the panel")?.id == "window.panel", "a listed name never hides a command of Jarvis")
    }

    @Test func aShortcutAsksUnlessTheOwnerMarkedItSafe() async throws {
        let r = try Room(sample)
        let q = try #require(await r.say("run evening lights")); #expect(q.asks && r.notes.all.isEmpty)
        #expect(await r.say("yes", .followUp)?.spoken == "Done: evening lights."); #expect(r.notes.all == [.shortcut(name: "Evening Lights", safe: false)])
        #expect(await r.say("undo")?.spoken == "I cannot take back what a shortcut did.")
        await r.say("run evening lights"); await r.say("no", .followUp); #expect(r.notes.all.count == 1)
        #expect(await r.say("run desk lamp")?.asks == false); #expect(r.notes.all.last == .shortcut(name: "Desk; rm -rf ~", safe: true))
        r.notes.outcome = .tooSlow; #expect(await r.say("run desk lamp")?.spoken.contains("stopped it") == true)
    }

    @Test func refusedWhenLockedLockedDownOrNotTheOwnersWords() async throws {
        let r = try Room(sample)
        for s in ["open calendar", "open the investor tracker", "run evening lights", "run desk lamp"] {
            #expect(await r.say(s, locked: true) != nil); #expect(await r.say(s, locked: nil) != nil); #expect(await r.say(s, kill: true) != nil); #expect(await r.say(s, tainted: true) != nil)
            #expect(await r.say(s, .typed, kill: true)?.asks == false)
        }
        #expect(r.notes.all.isEmpty)
        await r.say("open calendar", .typed, locked: nil); #expect(r.notes.all.count == 1, "somebody is typing")
    }

    @Test func helpReadsTheList() async throws {
        let r = try Room(sample), h = try #require(await r.say("help with apps"))
        #expect(h.spoken.contains("open calendar") && h.spoken.contains("run evening lights")); #expect(h.screen.contains("open panel"))
        let broken = CommandRouter(commands: [LaunchHelp(list: { throw LaunchList.Problem.openToOthers }), LaunchCommands(list: { throw LaunchList.Problem.openToOthers }, launcher: r.notes)], host: NoHost(), now: { 1 })
        #expect(await broken.handle(CommandTurn(text: "what can you open", context: CommandContext(trigger: .typed)))?.screen.contains("600") == true)
        #expect(await broken.handle(CommandTurn(text: "open calendar", context: CommandContext(trigger: .typed))) == nil)
    }

    @Test(arguments: [#"[]"#, #"{"entries": 1}"#, #"{"entries": [], "x": 1}"#, #"{"entries": [{"say": ["a b"], "app": "com.a.b", "args": ["x"]}]}"#, #"{"entries": [{"say": [], "app": "com.a.b"}]}"#, #"{"entries": [{"say": ["cal"], "app": "com.a.b", "link": "https://a.b"}]}"#,
                      #"{"entries": [{"say": ["cal"]}]}"#, #"{"entries": [{"say": ["cal"], "app": "/Applications/X.app"}]}"#, #"{"entries": [{"say": ["cal"], "app": "x"}]}"#, #"{"entries": [{"say": ["cal"], "app": "com.a.b"}, {"say": ["The Cal"], "app": "com.a.c"}]}"#,
                      #"{"entries": [{"say": ["hey jarvis yes"], "app": "com.a.b"}]}"#, #"{"entries": [{"say": ["lights"], "shortcut": "-i"}]}"#, #"{"entries": [{"say": ["lights"], "shortcut": "a\nb"}]}"#, #"{"entries": [{"say": ["lights"], "shortcut": "a", "safe": "yes"}]}"#,
                      #"{"entries": [{"say": ["lights"], "shortcut": "a", "safe": 1}]}"#, #"{"entries": [{"say": ["cal"], "app": "com.a.b", "safe": true}]}"#, #"{"entries": [{"say": ["x"], "app": "com.a.b"}]}"#, "not json"])
    func oneMistakeAndNothingCounts(_ s: String) { #expect(throws: LaunchList.Problem.self) { try LaunchList.parse(Data(s.utf8)) } }

    @Test(arguments: [("https://example.com/a?b=c#d", true), ("http://localhost:8080/x", true), ("http://127.0.0.1", true), ("http://[::1]:3000/", true), ("http://example.com", false), ("http://localhost.example.com", false), ("http://127.0.0.1@example.com", false),
                      ("https://user:pw@example.com", false), ("https://user@example.com", false), ("file:///etc/passwd", false), ("javascript:alert(1)", false), ("shortcuts://run-shortcut?name=x", false), ("https://", false), ("https://a b.com", false), ("https:\\\\example.com", false), ("ftp://a.b", false), ("x-apple.systempreferences:a", false)])
    func links(_ c: (String, Bool)) { #expect((LaunchList.link(c.0) != nil) == c.1, "\(c.0)") }

    @Test func theFileMustBeTheOwnersAlone() throws {
        let dir = NSTemporaryDirectory() + "launch-\(UUID().uuidString)"; try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(atPath: dir) }
        let f = dir + "/launch.json", other = dir + "/link.json"
        try sample.write(toFile: f, atomically: true, encoding: .utf8)
        chmod(f, 0o644); #expect(throws: LaunchList.Problem.openToOthers) { try LaunchList.load(path: f) }
        chmod(f, 0o600); #expect(try LaunchList.load(path: f).entries.count == 5)
        symlink(f, other); #expect(throws: LaunchList.Problem.notYours) { try LaunchList.load(path: other) }
        #expect(throws: LaunchList.Problem.notYours) { try LaunchList.load(path: dir) }
        link(f, dir + "/hard.json"); #expect(throws: LaunchList.Problem.notYours) { try LaunchList.load(path: f) }
        unlink(dir + "/hard.json"); try Data(count: LaunchList.maxBytes + 1).write(to: URL(fileURLWithPath: f)); chmod(f, 0o600)
        #expect(throws: LaunchList.Problem.tooLarge) { try LaunchList.load(path: f) }
    }

    /// With a stand-in for /usr/bin/shortcuts: the name is one argument, no shell sees it, and a slow one is stopped.
    @Test func aShortcutIsStartedWithoutAShell() async throws {
        let dir = NSTemporaryDirectory() + "launch-\(UUID().uuidString)"; try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(atPath: dir) }
        let tool = dir + "/tool"
        try "#!/bin/sh\n[ \"$2\" = slow ] && exec sleep 20\n[ \"$2\" = bad ] && exit 1\nprintf '%s|' \"$#\" \"$@\" > '\(dir)/out'\n".write(toFile: tool, atomically: true, encoding: .utf8); chmod(tool, 0o700)
        let l = SystemLauncher(shortcuts: tool, limit: 30), impatient = SystemLauncher(shortcuts: tool, limit: 1)   // only the slow one needs a short limit
        #expect(await l.launch(.shortcut(name: "A $(touch x); b", safe: true)) == .done); #expect(try String(contentsOfFile: dir + "/out", encoding: .utf8) == "2|run|A $(touch x); b|")
        #expect(await l.launch(.shortcut(name: "bad", safe: true)) == .failed); #expect(await impatient.launch(.shortcut(name: "slow", safe: true)) == .tooSlow)
        #expect(await SystemLauncher(shortcuts: dir + "/none", limit: 1).launch(.shortcut(name: "a", safe: true)) == .failed)
        #expect(await SystemLauncher().launch(.app(bundleID: "com.example.does-not-exist-\(UUID().uuidString)")) == .notInstalled)
    }
}

/// These commands ask nothing of the app.
private struct NoHost: CommandHost {
    func speaksReplies() async -> Bool { true }
    func setSpeaksReplies(_ on: Bool) async {}
    func pace() async -> SpeechPace { .normal }
    func setPace(_ p: SpeechPace) async {}
    func voices() async -> (current: VoiceOption?, others: [VoiceOption]) { (nil, []) }
    func useVoice(_ id: String) async -> Bool { false }
    func quietHours() async -> QuietSpan? { nil }
    func setQuietHours(_ q: QuietSpan) async -> Bool { false }
    func listensOnBattery() async -> Bool { false }
    func setListensOnBattery(_ on: Bool) async -> Bool { false }
    func needsHeyFirst() async -> Bool { false }
    func setNeedsHeyFirst(_ on: Bool) async -> Bool { false }
    func language() async -> String { "en-US" }
    func setLanguage(_ l: String) async -> Bool { false }
    func speechModelInstalled(_ l: String) async -> Bool { true }
    func downloadSpeechModel(_ l: String, use: Bool) async {}
    func restrict(_ r: Restriction) async -> Bool { false }
    func modelView() async -> ModelView { ModelView(place: nil, allowed: []) }
    func withdraw(_ c: [String]) async -> Bool { false }
    func show(_ w: CommandWindow) async {}
    func hide(_ w: CommandWindow) async {}
    func lastHeard() async -> HeardText { .nothing }
    func lastSaid() async -> String? { nil }
    func lastAdviceUse() async -> AdviceUse? { nil }
    func items(_ l: DayList) async -> [ListItem] { [] }
    func permission(_ p: PermissionPane) async -> Bool? { true }
    func openSettings(_ p: PermissionPane) async -> Bool { false }
    func startsAtLogin() async -> Bool { false }
    func checkModel() async -> ModelState { .ready }
    func backUp() async -> Bool { false }
    func quit() async {}
    func restart() async {}
    func openVitalis() async -> VitalisOpening { .notThere }
}
