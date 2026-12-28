import Foundation
import JarvisCore
import JarvisStore
import JarvisTurn

/// Runs a JSONL end-to-end script against the real pipeline with an injected clock.
/// Steps: say, advance (seconds or "10m"/"3h"), set_clock, tick, expect.
func runScript(_ o: Options) async -> Int32 {
    guard let path = o.flags["script"] else { fail("--script required") }
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read script") }
    let rig: Rig
    do { rig = try makeRig(o, offline: o.switches.contains("offline")) } catch { fail("setup failed: \(error)") }
    var lastReply: Reply?
    var lastNags: [Nag] = []
    var failures = 0
    var stepNo = 0

    func check(_ ok: Bool, _ what: @autoclosure () -> String) {
        if !ok { failures += 1; print("FAIL step \(stepNo): \(what())") }
    }

    for raw in text.split(whereSeparator: \.isNewline) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }
        stepNo += 1
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { failures += 1; print("FAIL step \(stepNo): bad JSON"); continue }
        if let say = obj["say"] as? String {
            if o.flags["data-dir"] != nil || !o.switches.contains("offline") { refuseHealthWording(say, o) }
            lastReply = await TurnGate.reply(rig.pipeline.handle(utterance: say))
            print("say   > \(say)\n      < \(lastReply?.lines.joined(separator: " | ") ?? "")")
        } else if let adv = obj["advance"] {
            var secs = 0.0
            if let n = adv as? Double { secs = n }
            else if let s = adv as? String {
                let unit = s.last ?? "s"; let n = Double(s.dropLast()) ?? 0
                secs = unit == "h" ? n * 3600 : unit == "m" ? n * 60 : unit == "d" ? n * 86400 : n
            }
            rig.clock.advance(seconds: secs)
            print("clock > +\(Int(secs))s = \(formatLocal(rig.clock.now(), tz: rig.tz))")
        } else if let sc = obj["set_clock"] as? String {
            guard let d = parseLocal(sc, tz: rig.tz) else { check(false, "bad set_clock \(sc)"); continue }
            rig.clock.set(d); print("clock > \(sc)")
        } else if obj["tick"] != nil {
            lastNags = await rig.pipeline.tick()
            print("tick  > \(lastNags.map { "L\($0.level): \($0.line)" }.joined(separator: " | "))")
        } else if let ex = obj["expect"] as? [String: Any] {
            if let c = ex["reply_contains"] as? String { check(lastReply?.lines.joined(separator: " ").localizedCaseInsensitiveContains(c) == true, "reply should contain \"\(c)\", got \"\(lastReply?.lines.joined(separator: " ") ?? "")\"") }
            if let k = ex["reply_kind"] as? String { check(lastReply?.outcomes.first?.kind.rawValue == k, "reply kind \(k), got \(lastReply?.outcomes.first?.kind.rawValue ?? "none")") }
            if let n = ex["open_count"] as? Int { let c = (try? await rig.store.openTasks().count) ?? -1; check(c == n, "open tasks \(n), got \(c)") }
            if let n = ex["nags"] as? Int { check(lastNags.count == n, "nags \(n), got \(lastNags.count)") }
            if let l = ex["nag_level"] as? Int { check(lastNags.first?.level == l, "nag level \(l), got \(lastNags.first.map { String($0.level) } ?? "none")") }
            if let c = ex["nag_contains"] as? String { check(lastNags.first?.line.localizedCaseInsensitiveContains(c) == true, "nag should contain \"\(c)\"") }
            if let t = ex["task"] as? [String: Any] {
                let all = (try? await rig.store.allTasks()) ?? []
                let title = t["title"] as? String
                let found = all.first { title == nil || $0.title.localizedCaseInsensitiveContains(title!) }
                check(found != nil, "task \(title ?? "?") not found")
                if let f = found {
                    if let st = t["status"] as? String { check(f.status.rawValue == st, "status \(st), got \(f.status.rawValue)") }
                    if let due = t["due"] as? String { check(f.due.map { formatLocal($0, tz: rig.tz) } == due, "due \(due), got \(f.due.map { formatLocal($0, tz: rig.tz) } ?? "nil")") }
                    if let ev = t["evidence"] as? String { check(f.evidence?.localizedCaseInsensitiveContains(ev) == true, "evidence should contain \(ev)") }
                }
            }
            if let t = ex["open_task"] as? [String: Any] {
                let open = (try? await rig.store.openTasks()) ?? []
                let title = t["title"] as? String
                let found = open.first { title == nil || $0.title.localizedCaseInsensitiveContains(title!) }
                check(found != nil, "open task \(title ?? "?") not found")
                if let f = found, let due = t["due"] as? String { check(f.due.map { formatLocal($0, tz: rig.tz) } == due, "open task due \(due), got \(f.due.map { formatLocal($0, tz: rig.tz) } ?? "nil")") }
                if let f = found, let n = t["slips"] as? Int { check(f.slipCount == n, "slips \(n), got \(f.slipCount)") }
            }
            if let k = ex["event"] as? String { let ev = (try? await rig.store.events(limit: 50)) ?? []; check(ev.contains { $0.kind == k }, "event \(k) missing") }
        } else { failures += 1; print("FAIL step \(stepNo): unknown step") }
    }
    print(failures == 0 ? "PASS \(stepNo) steps" : "FAILED \(failures) of \(stepNo) steps")
    return failures == 0 ? 0 : 1
}
