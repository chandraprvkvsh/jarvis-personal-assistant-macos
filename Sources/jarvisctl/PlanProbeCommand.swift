import Foundation
import JarvisLLM
import JarvisTurn

func runPlanProbe(_ args: [String]) async -> Int32 {
    let o = Options(args, valued: ["file", "from", "step", "cap"])
    // A mistyped or unknown flag must not quietly mean the defaults: this spends requests on a shared server.
    guard o.switches.isEmpty, o.positional.count == 1, let cap = Int(o.flags["cap"] ?? ""), (1...30).contains(cap) else { fail("usage: jarvisctl plan probe --cap N(1-30) [--file F] [--from N] [--step N]") }
    guard let cfg = LLMConfig.loadChecked(testMode: false).config else { fail("local model is not configured (see README)") }
    func n(_ k: String, _ d: Int) -> Int { Int(o.flags[k] ?? "") ?? d }
    do { print(try await PlanProbe.run(file: o.flags["file"] ?? "sentences.jsonl", from: n("from", 0), step: n("step", 6), cap: cap, config: cfg).joined(separator: "\n")) } catch { fail("probe could not be read") }
    return 0
}
