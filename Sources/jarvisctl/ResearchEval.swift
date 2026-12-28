import Foundation
import JarvisLLM
import JarvisBrain
import JarvisScheduler
import JarvisTrust
import JarvisTurn
import JarvisWeb

func runResearchEval(_ args: [String]) async -> Int32 {
    struct Talk: Decodable { var id: String, turns: [String], down: Bool? }
    actor Ear {
        var found: WebFinding?, lines: [String] = []
        func hear(_ f: WebFinding) { found = f }
        func hear(_ s: String) { lines.append(s) }
        func take() -> WebFinding? { defer { found = nil }; return found }
        func said() -> [String] { defer { lines = [] }; return lines }
    }
    let o = Options(args, valued: ["cap", "count-file", "corpus", "only", "save"])
    guard let cap = o.flags["cap"].flatMap(Int.init), cap <= 400, let count = o.flags["count-file"] else { fail("usage: jarvisctl research eval --cap N --count-file FILE [--corpus FILE] [--only ID] [--save FILE]") }
    guard let cfg = LLMConfig.loadChecked(testMode: false).config else { fail("local model is not configured (see README)") }
    guard let text = try? String(contentsOfFile: o.flags["corpus"] ?? "research.jsonl", encoding: .utf8) else { fail("cannot read the corpus") }
    let meter = CappedModel(ServerToolModel(config: cfg), file: count, cap: cap)
    var saved = ""
    for line in text.split(separator: "\n") {
        guard let talk = try? JSONDecoder().decode(Talk.self, from: Data(line.utf8)) else { fail("cannot read a line of the corpus") }
        guard o.flags["only"].map({ $0.split(separator: ",").contains { talk.id == $0 } }) ?? true else { continue }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jr-research-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var options = WebOptions(folder: folder, trusted: TrustedPath.isOurs)
        // Nothing listens there: the search service is off.
        if talk.down == true { options.searxng = URL(string: "http://127.0.0.1:9")! }
        let ear = Ear(), notes = WebNotes(), model = WatchedModel(inner: meter, notes: notes)
        let web = WebRules.desk(options: options, stored: { StoredWords(names: ["Priya Nair", "Acme"], texts: ["Send pricing to Acme"]) }, think: BrainRouter.thinker(model),
                                onProgress: { await ear.hear($0) }, onFinding: { await ear.hear($0) })
        guard let b = try? await BrainBench(ScriptModel(real: model), web: web) else { fail("could not start") }
        b.model.live = true
        print("\n=== \(talk.id)")
        var rows: [[String: Any]] = [], began = Date()
        func seconds() -> String { String(format: "%.1fs", Date().timeIntervalSince(began)) }
        for u in talk.turns {
            if u == "@found" {
                var f: WebFinding?
                while f == nil, Date().timeIntervalSince(began) < 240 { f = await ear.take(); if f == nil { try? await Task.sleep(nanoseconds: 100_000_000) } }
                for p in await ear.said() { print("  [progress] \(p)") }
                guard let f else { print("  [no finding after \(seconds())]"); continue }
                let said = await TurnWiring.brain(on: b.rt)?.found(f) ?? ""
                print("  [\(seconds()) after the request] JARVIS: \(said)\n\(await TurnWiring.onScreen(said, on: b.rt).split(separator: "\n").map { "      | \($0)" }.joined(separator: "\n"))")
                rows.append(["found": said, "seconds": Date().timeIntervalSince(began), "screen": f.answer, "pages": f.notes.map { $0.read.map { ["url": $0.source.url.absoluteString, "title": $0.source.title] } } ?? []])
            } else if u.hasPrefix("@"), let n = Double(u.dropFirst()) { try? await Task.sleep(nanoseconds: UInt64(n * 1e9)) } else {
                let t = Date(), r = await b.rt.handle(u, speak: false), took = Date().timeIntervalSince(t)
                if await web.isResearching(), r.lines.last?.hasPrefix("I'll tell you") == true { began = t }
                print("  YOU: \(u)\n  \(String(format: "[%.1fs]", took)) JARVIS: \(r.lines.joined(separator: " "))")
                rows.append(["you": u, "reply": r.lines, "seconds": took])
            }
        }
        await web.stop()
        print("  [model calls, first text and whole: \(meter.times().map { String(format: "%.1f/%.1f", $0.first, $0.all) }.joined(separator: " "))]")
        let logged = await web.recentSearches(20).map(\.query)
        b.clean()
        let whole: [String: Any] = ["id": talk.id, "turns": rows, "model": notes.drafts, "searches": logged, "read": await web.latestNotes().map { $0.notes.read.count } ?? 0]
        saved += String(decoding: (try? JSONSerialization.data(withJSONObject: whole, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self) + "\n"
        if let f = o.flags["save"] {
            try? saved.write(toFile: f, atomically: true, encoding: .utf8)
            // The pages as they were read, to judge the answer by.
            if let n = await web.latestNotes(), let d = try? JSONEncoder().encode(n.finding) { try? d.write(to: URL(fileURLWithPath: f + "." + talk.id + ".json")) }
        }
    }
    print("\nmodel calls so far \(meter.used)")
    return 0
}
