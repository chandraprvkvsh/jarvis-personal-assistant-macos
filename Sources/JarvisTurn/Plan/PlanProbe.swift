import Foundation
import JarvisLLM
import JarvisPlan

public enum PlanProbe {
    private struct Line: Decodable { let id: String, u: String, want: [String] }
    private final class Meter: PlanModel, @unchecked Sendable {
        let inner: PlanModel; private let lock = NSLock(); private var n = 0, raws: [String] = []; let cap: Int
        init(_ m: PlanModel, cap: Int) { inner = m; self.cap = cap }
        struct Capped: Error {}
        private func next() -> Bool { lock.withLock { n += 1; return n <= cap } }
        var count: Int { lock.withLock { min(n, cap) } }
        func take() -> [String] { lock.withLock { let r = raws; raws = []; return r } }
        private func keep(_ s: String) { lock.withLock { raws.append(s) } }
        func reply(system: String, user: String) async throws -> String {
            guard next() else { throw Capped() }
            let r = try await inner.reply(system: system, user: user); keep(r); return r
        }
    }
    /// Every `step`th sentence from `from` on, at most `cap` requests. Returns what to print.
    public static func run(file: String, from: Int, step: Int, cap: Int, config: LLMConfig) async throws -> [String] {
        guard let m = LANPlanModel.connect(config: config) else { return ["no usable model"] }
        let lines = try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n").map { try JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
        let meter = Meter(m, cap: cap), tz = TimeZone(identifier: "Asia/Kolkata")!
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz; f.dateFormat = "yyyy-MM-dd HH:mm"
        let tasks = [("Send pricing to Acme", "2026-12-23 09:00"), ("Pay rent", "2026-12-25 09:00"), ("Call the plumber", "2026-12-22 18:00"), ("Email Ann the deck", "2026-12-24 10:00"), ("Book the hall", ""),
                     ("Water the garden", "2026-12-21 08:00"), ("Renew the passport", "2026-12-18 09:00")].enumerated().map { PlanTask(ref: "t\($0.offset + 1)", id: UUID(), title: $0.element.0, due: f.date(from: $0.element.1)) }
        let people = [("Priya", "Acme"), ("Rahul Mehta", "Beta"), ("Rahul Shah", "Gamma"), ("Ann", nil), ("Joanna", nil)].enumerated().map { PlanPerson(id: String($0.offset), name: $0.element.0, org: $0.element.1) }
        var out: [String] = [], exact = 0, wrong = 0, total = 0, times: [Double] = []
        for i in stride(from: from, to: lines.count, by: max(1, step)) where meter.count < cap {
            let l = lines[i], t = Date()
            let r = await Planner(model: meter).plan(PlanContext(utterance: l.u, now: f.date(from: "2026-12-22 14:00")!, timeZone: tz, tasks: tasks, people: people, command: PlanCatalog.rule()))
            let s = Date().timeIntervalSince(t); times.append(s); total += 1
            let raws = meter.take()
            var verdict = "", got = ""
            switch r {
            case .plan(let p):
                let have = p.steps.map { $0.action.short { $0.map(f.string) ?? "" } }
                if have == l.want { exact += 1; verdict = "EXACT" } else if have.allSatisfy(l.want.contains) { verdict = "PART (the rest is named)" } else { wrong += 1; verdict = "WRONG" }
                got = have.joined(separator: "; ")
            case .ask(let q): verdict = "ASKS"; got = q
            case .failed(let c): verdict = "REFUSED"; got = c
            }
            out.append("\(l.id) \(String(format: "%.2fs", s)) x\(raws.count) \(verdict)  \(l.u)")
            if verdict != "EXACT" { out.append("      got: \(got)"); out += raws.map { "      raw: \($0)" } }
        }
        times.sort()
        out.append("\(exact) of \(total) exact, \(wrong) wrong, \(meter.count) requests, p50 \(String(format: "%.2f", times[times.count / 2])) s, slowest \(String(format: "%.2f", times.last ?? 0)) s")
        return out
    }
}
