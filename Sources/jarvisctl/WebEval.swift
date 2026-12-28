import Foundation
import JarvisTrust
import JarvisBrain
import JarvisLLM
import JarvisTurn
import JarvisWeb

/// Keeps what a search returned and what the model first wrote, so a refused answer can be traced to the page, the model or the check.
final class WebNotes: @unchecked Sendable {
    private let lock = NSLock(); private var _pages: [String] = [], _drafts: [String] = []
    func page(_ s: String) { lock.withLock { _pages.append(s) } }
    func draft(_ s: String) { lock.withLock { _drafts.append(s) } }
    var pages: [String] { lock.withLock { _pages } }
    var drafts: [String] { lock.withLock { _drafts } }
}
private struct WatchedWeb: WebSearching {
    let inner: any WebSearching, notes: WebNotes
    private func seen(_ r: WebReply) -> WebReply { if case .pages(let p) = r { notes.page(p.modelBlock) }; return r }
    func call(_ r: WebRequest, say: @escaping @Sendable (String) async -> Void) async -> WebReply { seen(await inner.call(r, say: say)) }
    func confirmed(_ h: HeldSearch, say: @escaping @Sendable (String) async -> Void) async -> WebReply { seen(await inner.confirmed(h, say: say)) }
    func stop() async -> Bool { await inner.stop() }
    func latestFinding() async -> WebFinding? { await inner.latestFinding() }
    func isResearching() async -> Bool { await inner.isResearching() }
    func recentSearches(_ n: Int) async -> [LoggedSearch] { await inner.recentSearches(n) }
    func ownerTurn(_ a: Bool) async { await inner.ownerTurn(a) }
}
struct WatchedModel: ToolModel {
    let inner: any ToolModel, notes: WebNotes
    func stream(_ r: ToolChatRequest) -> AsyncThrowingStream<ToolDelta, Error> {
        let source = inner.stream(r)
        return AsyncThrowingStream { out in
            let work = Task {
                var all = ""
                do { for try await d in source { if case .text(let t) = d { all += t }; out.yield(d) }; notes.draft(all); out.finish() } catch { notes.draft(all + " [\(type(of: error))]"); out.finish(throwing: error) }
            }
            out.onTermination = { _ in work.cancel() }
        }
    }
}

func runWebEval(_ args: [String]) async -> Int32 {
    struct Q: Decodable { var id: String, u: String, right: String? }
    let o = Options(args, valued: ["cap", "count-file", "corpus", "only", "tool", "save"])
    guard let cap = o.flags["cap"].flatMap(Int.init), cap <= 250, let count = o.flags["count-file"] else { fail("usage: jarvisctl web eval --cap N --count-file FILE [--corpus FILE] [--only ID] [--tool QH] [--save FILE]") }
    guard let cfg = LLMConfig.loadChecked(testMode: false).config else { fail("local model is not configured (see README)") }
    guard let text = try? String(contentsOfFile: o.flags["corpus"] ?? "questions.jsonl", encoding: .utf8) else { fail("cannot read the corpus") }
    let meter = CappedModel(ServerToolModel(config: cfg), file: count, cap: cap)
    var saved = "", times: [Double] = [], right = 0, known = 0, unsure = 0
    for line in text.split(separator: "\n") {
        guard let q = try? JSONDecoder().decode(Q.self, from: Data(line.utf8)) else { fail("cannot read a line of the corpus") }
        guard o.flags["only"].map({ $0.split(separator: ",").contains { q.id.hasPrefix($0) } }) ?? true else { continue }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("jr-web-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var options = WebOptions(folder: folder, trusted: TrustedPath.isOurs)
        if let t = o.flags["tool"] { options.tool = URL(fileURLWithPath: t) }
        let notes = WebNotes()
        let web = WatchedWeb(inner: WebRules.desk(options: options, stored: { StoredWords(names: ["Priya Nair", "Acme"], texts: ["Send pricing to Acme"]) }, onFinding: { _ in }), notes: notes)
        guard let b = try? await BrainBench(ScriptModel(real: WatchedModel(inner: meter, notes: notes)), web: web) else { fail("could not start") }
        b.model.live = true
        let t = Date(), r = await b.rt.handle(q.u, speak: false), took = Date().timeIntervalSince(t)
        b.clean()
        let said = r.lines.filter { !$0.hasPrefix("Searching the web for") }.joined(separator: " ")
        let none = said.range(of: "could not confirm|did not find|didn't find|found nothing|too long|I'm not sure|search failed|did not answer|are not answering|Not shown", options: .regularExpression) != nil
        let ok = none ? nil : q.right.map { said.range(of: $0, options: .regularExpression) != nil }
        let asked = meter.times(), model = asked.map(\.all).reduce(0, +)
        times.append(took); if q.right != nil { known += 1 }; if ok == true { right += 1 }; if none { unsure += 1 }
        print("\(q.id)\t\(ok == true ? "right" : none ? "unsure" : ok == false ? "CHECK" : "judge")\t\(String(format: "%.1fs, model %.1fs in %d", took, model, asked.count))\t\(r.lines.joined(separator: " "))")
        let row: [String: Any] = ["id": q.id, "u": q.u, "seconds": took, "reply": r.lines, "drafts": notes.drafts, "pages": notes.pages]
        saved += String(decoding: (try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self) + "\n"
        if let f = o.flags["save"] { try? saved.write(toFile: f, atomically: true, encoding: .utf8) }
    }
    let s = times.sorted()
    if !s.isEmpty { print(String(format: "questions %d, right by pattern %d of %d, not sure %d, median %.1fs, slowest %.1fs, model calls so far %d", s.count, right, known, unsure, s[s.count / 2], s[s.count - 1], meter.used)) }
    return 0
}
