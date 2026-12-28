import Foundation
import JarvisCore
import JarvisLLM
import JarvisCrm
import JarvisJournal
import JarvisScheduler
import JarvisSuite
import JarvisAdvisor
import JarvisTurn
import JarvisTrace
import KitIPC
import enum KitCore.SuiteApp

/// Counts and times every request, and stops at a cap: a check must not load the shared model server.
final class MeteredTransport: StreamingTransport, @unchecked Sendable {
    struct Capped: Error {}
    static let cap = 20
    private let inner: StreamingTransport; private let lock = NSLock(); private var log: [String] = []; private var sent = 0
    /// Set for `--effort`: replaces the effort of every request.
    var effort: String?
    /// Everything here is made up, so the raw exchange may be printed (`--raw`).
    private let raw: Bool
    init(_ t: StreamingTransport, raw: Bool) { inner = t; self.raw = raw }
    private func next() -> Bool { lock.lock(); defer { lock.unlock() }; sent += 1; return sent <= Self.cap }
    private func note(_ s: String) { lock.lock(); log.append(s); lock.unlock() }
    func take() -> [String] { lock.lock(); defer { lock.unlock() }; let l = log; log = []; return l }
    func stream(_ r: ChatRequest) -> AsyncThrowingStream<ChatDelta, Error> {
        var r = r; if let effort { r.effort = effort }
        guard next() else { return AsyncThrowingStream { $0.finish(throwing: Capped()) } }
        let source = inner.stream(r), request = r
        return AsyncThrowingStream { out in
            let work = Task {
                let t = Date(); var first: Double?, text = "", why = "lost"
                do {
                    for try await d in source {
                        switch d { case .text(let s): if first == nil { first = Date().timeIntervalSince(t) }; text += s; case .finished(let f): why = f ?? "-" }
                        out.yield(d)
                    }
                    out.finish()
                } catch { out.finish(throwing: error) }
                note(String(format: "streamed: first text %.2fs, all %.2fs", first ?? -1, Date().timeIntervalSince(t)) + " max=\(request.maxTokens) effort=\(request.effort ?? "-") finish=\(why) visible=\(text.count)" + (raw ? "\n       raw < \(text)" : ""))
            }
            out.onTermination = { _ in work.cancel() }
        }
    }
    func send(_ r: ChatRequest) async throws -> ChatResponse {
        var r = r; if let effort { r.effort = effort }
        guard next() else { throw Capped() }
        let t = Date()
        func took() -> String { String(format: "%.1fs", Date().timeIntervalSince(t)) }
        do {
            let a = try await inner.send(r)
            note("\(took()) max=\(r.maxTokens) effort=\(r.effort ?? "-") finish=\(a.finishReason ?? "-") visible=\(a.content.count) thinking=\(a.reasoning.count)" + (raw ? "\n       > \(r.messages.last?.content ?? "")\n       raw < \(a.content)" : ""))
            return a
        } catch { note("\(took()) failed"); throw error }       // never the error text: it can name the host
    }
}
private final class FirstSentence: @unchecked Sendable {
    private let lock = NSLock(); private var at: Double?
    func mark(_ t: Date) { lock.withLock { if at == nil { at = Date().timeIntervalSince(t) } } }
    var after: Double? { lock.withLock { at } }
}
private struct NoSiblings: SiblingAccess {
    func isRunning(_ app: SuiteApp) -> Bool { false }
    func launch(_ app: SuiteApp) async -> Bool { false }
    func ingest(_ words: UserUtterance, into app: SuiteApp, requestId: String) -> String? { nil }
    func summary(of app: SuiteApp) -> SiblingReading? { nil }
}

/// `jarvisctl advice probe`: the whole advice path against the configured model, over made-up data in a folder that is deleted afterwards.
func runAdviceProbe(_ o: Options) async -> Int32 {
    guard let cfg = LLMConfig.loadChecked(testMode: false).config else { fail("local model is not configured (see README)") }
    let dir = NSTemporaryDirectory() + "jr-probe-\(UUID().uuidString)"
    defer { try? FileManager.default.removeItem(atPath: dir) }
    let tz = TimeZone(identifier: "Asia/Kolkata")!
    let now = parseLocal("2026-12-22 10:00", tz: tz)!
    func at(_ s: String) -> Date? { parseLocal(s, tz: tz) }
    let meter = MeteredTransport(URLSessionTransport(config: cfg), raw: o.switches.contains("raw"))
    meter.effort = o.flags["effort"]
    var worded = 0, total = 0, firsts: [Double] = []
    do {
        let rt = try Runtime(RuntimeOptions(dataDir: dir, testMode: true, offline: true, startClock: now, timeZone: tz))
        let made = at("2026-12-16 09:00")!
        try await rt.store.commit([
            StoreChange(task: TaskItem(title: "Send pricing", due: at("2026-12-20 09:00"), createdAt: made)),
            StoreChange(task: TaskItem(title: "Pay electricity bill", due: at("2026-12-22 17:00"), createdAt: made)),
            StoreChange(task: TaskItem(title: "Draft the board update", due: at("2026-12-24 12:00"), createdAt: made)),
        ])
        let crm = try CrmStore(path: dir + "/crm.sqlite")
        try crm.addDeal(title: "Acme pilot", org: "Acme", now: made)
        let journal = try JournalStore(path: dir + "/journal.sqlite")
        try journal.addNote("Acme asked for the price of a yearly plan", now: made)
        guard let advisor = AdviceDesk.advisor(for: rt, config: cfg, access: NoSiblings(), transport: meter) else { fail("advice is off") }
        for (q, voice) in [("What should I do today?", false), ("What should I do today?", true), ("Should I offer Acme a yearly plan?", false)] where o.flags["only"].map({ q.contains($0) }) ?? true {
            for _ in 0..<max(1, Int(o.flags["runs"] ?? "") ?? 2) {
                let t = Date(), heard = FirstSentence()
                let a = await advisor.answer(AdviceQuestion(text: q, voice: voice, release: o.switches.contains("whole") ? nil : { _ in heard.mark(t); return true }))
                if let f = heard.after { firsts.append(f) }
                total += 1; if a.kind == .model { worded += 1 }
                print("\(a.kind == .model ? "MODEL" : "RULES")  \(String(format: "%.1fs", Date().timeIntervalSince(t)))  \(voice ? "voice" : "typed")  \(q)  first sentence: \(heard.after.map { String(format: "%.2fs", $0) } ?? "whole answer")  flags: \(a.flags.isEmpty ? "none" : a.flags.joined(separator: ", "))")
                meter.take().forEach { print("       request \($0)") }
                print("       < \(a.spoken.joined(separator: " "))")
            }
        }
    } catch { fail("probe could not be set up: \(error)") }
    if let a = TraceLog.percentile(0.5, of: firsts), let b = TraceLog.percentile(0.95, of: firsts) { print(String(format: "first sentence: n=%d p50=%.2fs p95=%.2fs", firsts.count, a, b)) }
    print("\(worded) of \(total) answers were worded by the model")
    return worded == total ? 0 : 1
}
