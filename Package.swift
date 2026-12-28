// swift-tools-version:6.0
import PackageDescription

// Language mode 5: the Command Line Tools toolchain is enough to build, and strict
// Swift 6 concurrency checking is not worth the friction for a single-user app.
// The control socket and the test mode of the app are compiled in for debug builds and for `scripts/build_app.sh --with-test-doors` only.
// An installed Jarvis does not have them.
let testDoors: SwiftSetting = Context.environment["JARVIS_TEST_DOORS"] == "1" ? .define("JARVIS_TEST_DOORS") : .define("JARVIS_TEST_DOORS", .when(configuration: .debug))

let package = Package(
    name: "JarvisReminder",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "JarvisApp", targets: ["JarvisApp"]),
        .executable(name: "jarvisctl", targets: ["jarvisctl"]),
        .executable(name: "jarvisd", targets: ["jarvisd"]),
    ],
    dependencies: [
        // Shared building blocks for the suite (sibling contract, SQLite wrapper).
        .package(path: "Packages/jarvis-kit"),
        // The crisis gate and its generated rules.
        .package(path: "Packages/KitAdvice"),
        // Calendar (.ics) and Markdown notes readers, and the turn controller (library ConsoleCore).
        .package(path: "Packages/KitSources"),
        // The pure wake-word logic (matching, echo guard, session state machine).
        .package(path: "Packages/KitVoice"),
        .package(path: "Packages/ConsoleCore"),
        // The daily digest and nudge budget, the evening review and personal dates (pure rules, no storage).
        .package(path: "Packages/KitProactive"),
        .package(path: "Packages/KitRituals"),
        // The health safety and red-flag rules only (library VitalisSafety): code and rule files, no health data.
        .package(path: "Packages/vitalis-mac"),
    ],
    targets: [
        .target(name: "JarvisCore"),
        // May another account change the program that is about to be started? Reads owners and modes, starts nothing. No dependencies.
        .target(name: "JarvisTrust"),
        // Times of the stages of a turn, never text.
        .target(name: "JarvisTrace"),
        // Deleted rows of the modules' own files, restorable for 30 days.
        .target(name: "JarvisTrash", dependencies: [.product(name: "KitStore", package: "jarvis-kit")]),
        // The deals module: its own SQLite file, its own commands. Loaded only through JarvisSuite.
        .target(name: "JarvisCrm", dependencies: ["JarvisCore", "JarvisTrash", .product(name: "KitStore", package: "jarvis-kit"), .product(name: "KitCore", package: "jarvis-kit")]),
        // Quick capture: notes, expenses, decisions with calibration. Own SQLite file.
        .target(name: "JarvisJournal", dependencies: ["JarvisCore", "JarvisTrash", .product(name: "KitStore", package: "jarvis-kit")]),
        // Runs before everything else at every door: medical emergency and crisis cards, turn size cap.
        .target(name: "JarvisGuard", dependencies: ["JarvisCore", .product(name: "KitAdvice", package: "KitAdvice"), .product(name: "VitalisSafety", package: "vitalis-mac")]),
        .target(name: "JarvisSuite", dependencies: ["JarvisCore", "JarvisGuard", "JarvisScheduler", "JarvisCrm", "JarvisJournal", .product(name: "KitIPC", package: "jarvis-kit"), .product(name: "KitCore", package: "jarvis-kit")]),
        // Advice drawn from every component. Providers and Advisor read; Infra stores and talks to the model.
        .target(name: "JarvisAdvisor",
                dependencies: ["JarvisCore", "JarvisTrace", "JarvisLLM", "JarvisCrm", "JarvisJournal", "JarvisSuite", "JarvisGuard",
                               .product(name: "KitAdvice", package: "KitAdvice"), .product(name: "KitSources", package: "KitSources"),
                               .product(name: "KitVoice", package: "KitVoice"), .product(name: "VitalisSafety", package: "vitalis-mac"),
                               .product(name: "KitStore", package: "jarvis-kit"), .product(name: "KitIPC", package: "jarvis-kit"), .product(name: "KitCore", package: "jarvis-kit")]),
        // Daily digest, evening review, personal dates. Own SQLite file (rituals.sqlite), own commands, one timed check.
        .target(name: "JarvisRituals",
                dependencies: ["JarvisCore", "JarvisStore", "JarvisJournal", "JarvisScheduler", "JarvisSuite", "JarvisGuard", "JarvisAdvisor",
                               .product(name: "KitAdvice", package: "KitAdvice"), .product(name: "KitProactive", package: "KitProactive"), .product(name: "KitRituals", package: "KitRituals"),
                               .product(name: "KitStore", package: "jarvis-kit")]),
        // One turn, whichever door it came through: the backend behind ConsoleCore's AppModel.
        .target(name: "JarvisTurn",
                dependencies: ["JarvisWeb", "JarvisTrust", "JarvisServices", "JarvisLifelog", "JarvisCore", "JarvisTrace", "JarvisTrash", "JarvisLLM", "JarvisCrm", "JarvisJournal", "JarvisScheduler", "JarvisSuite", "JarvisGuard", "JarvisAdvisor", "JarvisRituals", "JarvisCommands", "JarvisPlan", "JarvisBrain",
                               .product(name: "KitVoice", package: "KitVoice"), .product(name: "KitCore", package: "jarvis-kit"), .product(name: "KitStore", package: "jarvis-kit"), .product(name: "KitAdvice", package: "KitAdvice"), .product(name: "ConsoleCore", package: "ConsoleCore")]),
        // Understanding by the model: the closed tool list, the one request that can offer tools, strict arguments, the prompt. Does nothing itself.
        .target(name: "JarvisBrain", dependencies: ["JarvisCore", "JarvisLLM"]),
        // Every action by speech: the catalog, the rules for settings and system commands, the router. No model; the app does the work behind `CommandHost`.
        .target(name: "JarvisCommands", dependencies: [.product(name: "KitVoice", package: "KitVoice")]),
        // Several requests in one sentence: a form the model fills in, checked, confirmed and run by code. No storage of its own.
        .target(name: "JarvisPlan", dependencies: ["JarvisCore", "JarvisCommands"]),
        // The user's list of apps, links and Shortcuts.
        .target(name: "JarvisLaunch", dependencies: ["JarvisCommands"]),
        // Web search through the `qh` harness. On purpose no dependencies: it cannot reach a store, so web text cannot cause an action here.
        .target(name: "JarvisWeb"),
        // Project Wellbeing and Momentum on 127.0.0.1: health check, ask, record, and which sentence belongs to which. On purpose no dependencies.
        .target(name: "JarvisServices"),
        // The optional lifelog program as a child process, one per request. No store and no port here; lifelog keeps the record.
        .target(name: "JarvisLifelog", dependencies: ["JarvisTrust"]),
        .target(name: "JarvisStore", dependencies: ["JarvisCore"], linkerSettings: [.linkedLibrary("sqlite3")]),
        .target(name: "JarvisLLM", dependencies: ["JarvisCore"]),
        .target(name: "JarvisScheduler", dependencies: ["JarvisCore", "JarvisStore", "JarvisLLM"]),
        .target(name: "JarvisSpeech", dependencies: ["JarvisCore"]),
        .target(name: "JarvisControl", dependencies: ["JarvisCore"]),
        // Hands-free voice: microphone or test audio into the on-device recogniser, the one speech output, the session that joins them.
        .target(name: "JarvisVoice", dependencies: ["JarvisCore", "JarvisTrace", "JarvisTrust", .product(name: "KitVoice", package: "KitVoice")]),
        .executableTarget(name: "JarvisApp",
                          dependencies: ["JarvisCore", "JarvisTrace", "JarvisStore", "JarvisLLM", "JarvisScheduler", "JarvisSpeech", "JarvisVoice", "JarvisControl", "JarvisSuite", "JarvisServices", "JarvisTurn", "JarvisAdvisor", "JarvisRituals", "JarvisCommands", "JarvisPlan", "JarvisLaunch",
                                        .product(name: "KitAdvice", package: "KitAdvice"), .product(name: "KitVoice", package: "KitVoice"), .product(name: "ConsoleCore", package: "ConsoleCore"),
                                        .product(name: "KitIPC", package: "jarvis-kit"), .product(name: "KitCore", package: "jarvis-kit")],
                          swiftSettings: [testDoors]),
        .executableTarget(name: "jarvisctl",
                          dependencies: ["JarvisCore", "JarvisTrace", "JarvisStore", "JarvisLLM", "JarvisScheduler", "JarvisControl", "JarvisSuite", "JarvisGuard", "JarvisTurn", "JarvisTrust", "JarvisLifelog", "JarvisBrain", "JarvisAdvisor", "JarvisCrm", "JarvisJournal", "JarvisRituals",
                                         .product(name: "KitAdvice", package: "KitAdvice"), .product(name: "KitIPC", package: "jarvis-kit"), .product(name: "KitCore", package: "jarvis-kit")]),
        .executableTarget(name: "jarvisd",
                          dependencies: ["JarvisCore", "JarvisStore", "JarvisLLM", "JarvisScheduler", "JarvisVoice", "JarvisSuite", "JarvisGuard", "JarvisTurn"]),
        // One temporary folder per test run, removed at exit.
        .target(name: "TestTemp", path: "Tests/TestTemp"),
        .testTarget(name: "JarvisCommandsTests", dependencies: ["JarvisCommands", "JarvisCore", .product(name: "ConsoleCore", package: "ConsoleCore"), .product(name: "KitVoice", package: "KitVoice")]),
        .testTarget(name: "JarvisTraceTests", dependencies: ["JarvisTrace"]),
        .testTarget(name: "JarvisLaunchTests", dependencies: ["JarvisLaunch"]),
        .testTarget(name: "JarvisWebTests", dependencies: ["JarvisWeb", "JarvisTrust"]),
        .testTarget(name: "JarvisServicesTests", dependencies: ["JarvisServices"]),
        .testTarget(name: "JarvisVoiceTests", dependencies: ["TestTemp", "JarvisVoice", "JarvisScheduler", .product(name: "KitVoice", package: "KitVoice")]),
    ],
    swiftLanguageModes: [.v5]
)
