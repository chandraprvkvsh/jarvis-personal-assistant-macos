import Foundation
import JarvisLLM
import JarvisTrace

/// `jarvisctl stream probe`: how fast the configured model server begins and ends a reply. Made-up text only. Prints times, never the host or a reply.
/// Rows: a new prompt of about 60, 600 and 1,400 tokens, the 1,400 one again with only its question changed (the server's prefix cache), and one
/// that must be JSON. At most 30 requests.
func runStreamProbe(_ o: Options) async -> Int32 {
    guard let cfg = LLMConfig.loadChecked(testMode: false).config else { fail("local model is not configured (see README)") }
    let transport = URLSessionTransport(config: cfg), runs = min(6, max(1, Int(o.flags["runs"] ?? "") ?? 5))
    let line = "Item: call the paper supplier about the spring catalogue and ask for two sample boxes. "       // about 16 tokens
    func prompt(_ tokens: Int, fresh: Bool, _ run: Int) -> [ChatTurn] {
        // A new first word makes every prefix new.
        [ChatTurn(role: "system", content: (fresh ? "Run \(UUID().uuidString.prefix(8)). " : "Same start. ") + "You help with a made-up list. " + String(repeating: line, count: max(0, (tokens - 45) / 16))),
         ChatTurn(role: "user", content: "Question \(run): in two short sentences, what comes first?")]
    }
    var failed = 0
    func row(_ name: String, _ make: (Int) -> ChatRequest) async {
        var first: [Double] = [], all: [Double] = []
        for i in 0..<runs {
            let t = Date(); var began: Double?, ended = false
            do {
                for try await d in transport.stream(make(i)) { switch d { case .text: if began == nil { began = Date().timeIntervalSince(t) }; case .finished: ended = true } }
            } catch {}      // never the error text: it can name the host
            if let began, ended { first.append(began); all.append(Date().timeIntervalSince(t)) } else { failed += 1 }
        }
        func p(_ v: [Double]) -> String { v.isEmpty ? "-" : String(format: "p50 %.2fs p95 %.2fs", TraceLog.percentile(0.5, of: v)!, TraceLog.percentile(0.95, of: v)!) }
        print("\(name.padding(toLength: 26, withPad: " ", startingAt: 0)) n=\(first.count)  first text \(p(first))   whole \(p(all))")
    }
    func ask(_ m: [ChatTurn], json: Bool = false) -> ChatRequest { ChatRequest(messages: m, maxTokens: 120, effort: "none", temperature: 0.2, timeout: 20, json: json) }
    for size in [60, 600, 1400] { await row("\(size) tokens, new", { ask(prompt(size, fresh: true, $0)) }) }
    await row("1400 tokens, same start", { ask(prompt(1400, fresh: false, $0)) })
    await row("60 tokens, JSON", { i in ask([ChatTurn(role: "system", content: "Answer with one JSON object with the key first."), ChatTurn(role: "user", content: "Question \(i): paper or ink?")], json: true) })
    if failed > 0 { print("\(failed) requests failed or ended early") }
    return failed == 0 ? 0 : 1
}
