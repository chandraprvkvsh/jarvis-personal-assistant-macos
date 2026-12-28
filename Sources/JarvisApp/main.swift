import AppKit
import JarvisCore
import JarvisSuite

let args = AppArgs(Array(CommandLine.arguments.dropFirst()))
// Before any other thread: no key in the environment, for `ps` or a child to find. The settings file is read by `LLMConfig`. A test run keeps its made-up settings.
if !args.testMode { SecretEnvironment.wipe() }
// A test run must never reach the real Vitalis: unless the script names a suite folder, it gets an empty one of its own.
if args.testMode { SuiteWiring.isolateTestRun(dataDir: args.dataDir) }
let app = NSApplication.shared
app.setActivationPolicy(.accessory)     // menu bar agent: no Dock icon
let controller = MainActor.assumeIsolated { AppController(args: args) }
app.delegate = controller
app.run()
