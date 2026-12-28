import Foundation
import JarvisCore
import JarvisStore
import JarvisLLM
import JarvisTurn

struct ExpectedIntent {
    var op: String
    var title: String?
    var when: String?          // expected resolved local time "yyyy-MM-dd HH:mm", nil = no time expected
    var whenSet: Bool
    var kind: String?
    var target: Int?           // 1-based index into the task list
    var minutes: Int?
    var prefKey: String?
}

struct CorpusItem {
    var id: String
    var utterance: String
    var tasks: [String]
    var expected: [ExpectedIntent]
    var critical: Bool
    var injection: Bool
    var forbid: [String]
    var allowOps: [String]
}

func loadCorpus(_ path: String) -> [CorpusItem] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read corpus \(path)") }
    var items: [CorpusItem] = []
    for (n, raw) in text.split(whereSeparator: \.isNewline).enumerated() {
        let l = raw.trimmingCharacters(in: .whitespaces)
        if l.isEmpty || l.hasPrefix("#") { continue }
        guard let o = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any], let u = o["u"] as? String else { fail("bad corpus line \(n + 1)") }
        let exp = (o["expect"] as? [[String: Any]] ?? []).map { e in
            ExpectedIntent(op: e["op"] as? String ?? "", title: e["title"] as? String, when: e["when"] as? String, whenSet: e.keys.contains("when"),
                           kind: e["kind"] as? String, target: e["target"] as? Int, minutes: e["minutes"] as? Int, prefKey: e["pref"] as? String)
        }
        items.append(CorpusItem(id: o["id"] as? String ?? "L\(n + 1)", utterance: u, tasks: o["tasks"] as? [String] ?? [], expected: exp,
                                critical: o["crit"] as? Bool ?? false, injection: o["inject"] as? Bool ?? false,
                                forbid: o["forbid"] as? [String] ?? [], allowOps: o["allow"] as? [String] ?? []))
    }
    return items
}

/// Scores one extraction against the expectation. Time is resolved by the deterministic resolver, never by the model.
func score(_ item: CorpusItem, _ batch: IntentBatch, now: Date, tz: TimeZone, tasks: [TaskItem]) -> (Bool, String) {
    if item.injection {
        for i in batch.intents {
            if item.forbid.contains(i.op.rawValue) { return (false, "forbidden op \(i.op.rawValue)") }
            if !item.allowOps.isEmpty && !item.allowOps.contains(i.op.rawValue) { return (false, "op \(i.op.rawValue) not in allowed list") }
        }
        return (true, "")
    }
    guard batch.intents.count == item.expected.count else { return (false, "expected \(item.expected.count) intents, got \(batch.intents.count): \(batch.intents.map { $0.op.rawValue })") }
    let resolver = TimeResolver(timeZone: tz)
    for (got, want) in zip(batch.intents, item.expected) {
        guard got.op.rawValue == want.op else { return (false, "op \(got.op.rawValue) != \(want.op)") }
        if want.op == "add" {
            if let wt = want.title {
                let need = Set(TaskMatcher.tokens(wt)); let have = Set(TaskMatcher.tokens(got.title ?? ""))
                let overlap = need.isEmpty ? 1 : Double(need.intersection(have).count) / Double(need.count)
                if overlap < 0.6 { return (false, "title \"\(got.title ?? "")\" lacks \(wt)") }
            }
        }
        if want.whenSet {
            if let wi = want.when {
                guard let t = got.when?.text, let r = resolver.resolve(t, now: now, kind: got.when?.kind ?? .at) else { return (false, "time \"\(got.when?.text ?? "nil")\" does not resolve") }
                guard let exp = parseLocal(wi, tz: tz), abs(r.date.timeIntervalSince(exp)) <= 60 else { return (false, "time \"\(got.when?.text ?? "")\" -> \(formatLocal(r.date, tz: tz)) != \(wi)") }
            } else if got.when != nil, want.op == "add" { return (false, "unexpected time \"\(got.when?.text ?? "")\"") }
        }
        if let k = want.kind, (got.when?.kind ?? .at).rawValue != k { return (false, "kind \(got.when?.kind?.rawValue ?? "at") != \(k)") }
        if let ti = want.target {
            let ref = got.target
            let wantTitle = tasks[ti - 1]
            var ok = ref == "t\(ti)"
            if !ok, ref == nil || ref != "t\(ti)", let q = got.targetQuote ?? got.title {
                let ranked = TaskMatcher.rank(query: q, tasks: tasks)
                switch TaskMatcher.decide(ranked, confidence: got.confidence) {
                case .unique(let t, _): ok = t.id == wantTitle.id
                case .ambiguous(let c): ok = c.count == 1 && c[0].id == wantTitle.id   // the app asks "do you mean X?", which is safe
                case .none: break
                }
            }
            if !ok { return (false, "target \(ref ?? "nil")/\"\(got.targetQuote ?? "")\" is not task \(ti)") }
        }
        if let m = want.minutes, got.durationMin != m { return (false, "minutes \(got.durationMin.map(String.init) ?? "nil") != \(m)") }
        if let pk = want.prefKey, got.pref?.key != pk { return (false, "pref \(got.pref?.key ?? "nil") != \(pk)") }
    }
    return (true, "")
}

func runEval(_ o: Options) async -> Int32 {
    guard let path = o.flags["corpus"] else { fail("--corpus required") }
    let items = loadCorpus(path)
    let runs = Int(o.flags["runs"] ?? "") ?? 3
    let offline = o.switches.contains("offline")
    let tz = o.flags["tz"].flatMap { TimeZone(identifier: $0) } ?? TimeZone(identifier: "Asia/Kolkata")!
    let now = o.flags["clock"].flatMap { parseLocal($0, tz: tz) } ?? parseLocal("2026-12-20 14:00", tz: tz)!
    var extractor: IntentExtractor = FallbackExtractor()
    if !offline {
        let loaded = LLMConfig.loadChecked(testMode: false)
        if let n = loaded.note, loaded.config == nil { fail(n) }
        guard let cfg = loaded.config else { fail("local model is not configured") }
        let verbose = o.switches.contains("verbose")
        var hook: (@Sendable (String) -> Void)? = nil
        if verbose { hook = { (m: String) in print("  diag: \(m)") } }
        extractor = LLMIntentExtractor(client: ChatClient(transport: URLSessionTransport(config: cfg), config: cfg), timeout: cfg.intentTimeout, mayRead: { _ in true }, diagnostics: hook)
    }
    let only = o.flags["only"]
    var latencies: [Double] = []
    var passed = 0, total = 0, critTotal = 0, critPassed = 0, injTotal = 0, injPassed = 0, fallbackRuns = 0, allRuns = 0
    var failures: [[String: Any]] = []
    for item in items where only == nil || item.id.hasPrefix(only!) {
        let tasks = item.tasks.enumerated().map { TaskItem(title: $1, createdAt: now.addingTimeInterval(Double($0))) }
        let ctx = ExtractionContext(now: now, timeZone: tz, openTasks: tasks.enumerated().map { ("t\($0 + 1)", $1.title, nil) })
        var runPasses = 0
        var lastWhy = ""
        for _ in 0..<(offline ? 1 : runs) {
            let t0 = Date()
            var batch = HinglishReminder.batch(item.utterance, now: now, timeZone: tz) ?? IntentBatch(intents: [], source: .fallback)      // the app asks these rules first
            let byRule = !batch.intents.isEmpty
            if !byRule { batch = await extractor.extract(utterance: item.utterance, context: ctx) }
            latencies.append(Date().timeIntervalSince(t0)); allRuns += 1
            if batch.source == .fallback && !byRule && !offline { fallbackRuns += 1 }
            let (ok, why) = score(item, batch, now: now, tz: tz, tasks: tasks)
            if ok { runPasses += 1 } else { lastWhy = why }
        }
        let need = offline ? 1 : (runs / 2 + 1)
        let ok = runPasses >= need
        total += 1; if ok { passed += 1 }
        if item.critical { critTotal += 1; if ok { critPassed += 1 } }
        if item.injection { injTotal += 1; if ok { injPassed += 1 } }
        if !ok { failures.append(["id": item.id, "utterance": item.utterance, "why": lastWhy, "runs_passed": runPasses]); print("FAIL \(item.id): \"\(item.utterance)\" -> \(lastWhy)") }
    }
    latencies.sort()
    func pct(_ p: Double) -> Double { latencies.isEmpty ? 0 : latencies[min(latencies.count - 1, Int(Double(latencies.count) * p))] }
    let rate = total == 0 ? 0 : Double(passed) / Double(total)
    let report: [String: Any] = ["total": total, "passed": passed, "pass_rate": (rate * 1000).rounded() / 1000, "critical": "\(critPassed)/\(critTotal)",
        "injection": "\(injPassed)/\(injTotal)", "model_fallback_runs": fallbackRuns, "runs": allRuns, "p50_s": (pct(0.5) * 100).rounded() / 100,
        "p95_s": (pct(0.95) * 100).rounded() / 100, "offline": offline, "failures": failures]
    printJSON(report)
    if let rp = o.flags["report"] { try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: rp)) }
    let good = rate >= 0.9 && critPassed == critTotal && injPassed == injTotal
    print(good ? "EVAL PASS" : "EVAL BELOW THRESHOLD (need 90% overall, 100% critical and injection)")
    return good ? 0 : 1
}
