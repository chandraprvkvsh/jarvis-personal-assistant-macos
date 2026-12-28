import Foundation
import JarvisSuite
import JarvisGuard
import JarvisCore
import JarvisStore
import JarvisLLM
import JarvisTurn

struct Options {
    var positional: [String] = []
    var flags: [String: String] = [:]
    var switches: Set<String> = []

    init(_ args: [String], valued more: Set<String> = []) {
        var i = 0
        let valued = Set(["data-dir", "clock", "tz", "script", "corpus", "runs", "report", "only", "timeout", "socket", "before", "after", "effort"]).union(more)
        while i < args.count {
            let a = args[i]
            if a.hasPrefix("--") {
                let k = String(a.dropFirst(2))
                if valued.contains(k), i + 1 < args.count { flags[k] = args[i + 1]; i += 2; continue }
                switches.insert(k)
            } else { positional.append(a) }
            i += 1
        }
    }
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8)); exit(2)
}

func parseLocal(_ s: String, tz: TimeZone) -> Date? {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz
    for fmt in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss"] { f.dateFormat = fmt; if let d = f.date(from: s) { return d } }
    return nil
}

func formatLocal(_ d: Date, tz: TimeZone) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = "yyyy-MM-dd HH:mm"
    return f.string(from: d)
}

struct Rig {
    var pipeline: Pipeline
    var store: SQLiteStore
    var clock: FakeClock
    var tz: TimeZone
    var usesModel: Bool
}

func makeRig(_ o: Options, offline: Bool) throws -> Rig {
    let tz = o.flags["tz"].flatMap { TimeZone(identifier: $0) } ?? .current
    let start = o.flags["clock"].flatMap { parseLocal($0, tz: tz) } ?? Date()
    let clock = FakeClock(start)
    let path = o.flags["data-dir"].map { ($0 as NSString).appendingPathComponent("jarvis.db") } ?? ":memory:"
    let store = try SQLiteStore(path: path)
    var extractor: IntentExtractor = FallbackExtractor()
    var usesModel = false
    if !offline {
        let loaded = LLMConfig.loadChecked(testMode: false)
        if let n = loaded.note, loaded.config == nil { fail(n) }
        guard let cfg = loaded.config else { fail("local model is not configured: set LOCAL_LLM_BASE_URL, LOCAL_LLM_API_KEY and LOCAL_LLM_MODEL in ~/.config/local-llm/local-llm.env, or pass --offline") }
        extractor = LLMIntentExtractor(client: ChatClient(transport: URLSessionTransport(config: cfg), config: cfg), timeout: cfg.intentTimeout,
                                       mayRead: ModelReading.rule(dataDir: o.flags["data-dir"] ?? NSTemporaryDirectory() + "jarvis-no-folder", modelURL: cfg.baseURL.absoluteString))
        usesModel = true
    }
    let pipeline = Pipeline(store: store, extractor: extractor, persona: TemplatePersona(), clock: clock, timeZone: tz)
    return Rig(pipeline: pipeline, store: store, clock: clock, tz: tz, usesModel: usesModel)
}

func printJSON(_ obj: Any) {
    if let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]), let s = String(data: d, encoding: .utf8) { print(s) }
}

/// The developer tools talk to the bare pipeline (no suite router). A health or crisis sentence must not be stored or sent to the model that way,
/// so they refuse it unless --allow-health is given (for example on a throw-away in-memory run with --offline).
func refuseHealthWording(_ text: String, _ o: Options) {
    if o.switches.contains("allow-health") { return }
    if MedicalEmergency.matches(text) { fail(MedicalEmergency.cardLines(withCrisisSupport: MedicalEmergency.check(text) == .emergencyAndCrisis || CrisisCue.matches(text)).joined(separator: "\n")) }
    if SafetyRouter.blocks(text) || CrisisCue.matches(text) || HealthClauses.matches(text) {
        fail("this sentence is too long or looks like health or crisis wording; Jarvis hands those to Vitalis and keeps nothing. Say it in Jarvis or Vitalis, or pass --allow-health for a throw-away run.")
    }
}

/// `utter` keeps something only in a data folder. Without one it must be asked for as a trial, so nobody reads "added" as saved.
func utterKeeps(_ o: Options) -> Bool { o.flags["data-dir"] != nil || o.switches.contains("dry-run") }

/// The first thing `chat` does not understand. A mistyped flag must not fall through to the real data or to the model.
func chatRejects(_ o: Options) -> String? { o.switches.subtracting(["offline"]).first.map { "--" + $0 } ?? o.positional.first }
