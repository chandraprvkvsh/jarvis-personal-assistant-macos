import Foundation
import JarvisCore
import KitAdvice

/// Puts the engine's order into the context pack and checks that the model kept it. The model may rephrase the items; it may not choose them.
enum DayPack {
    static let places = ["First", "Second", "Third"]

    /// How many of the leading items the model may phrase, or nil when code has to say all of them. Items it may not see (no consent, a
    /// private title) or that have no place in the pack must all come after the ones it phrases, or the order would break.
    static func phraseable(_ top: [Insight], consent: [String: Bool]) -> Int? {
        func can(_ x: Insight) -> Bool {
            if x.isTask { return !x.privateTitle && DaySpeech.title(x.title) != DaySpeech.privateReminder && consent["general"] ?? false }
            return x.kind == .appDeadline && consent["startup"] ?? false
        }
        let k = top.prefix(while: can).count
        return k > 0 && !top.dropFirst(k).contains(where: can) ? k : nil
    }

    /// The task list with the engine's items first and marked by place. The deal behind a task is named only with consent for startup data.
    static func tasks(_ facts: [Fact], top: [Insight], consent: [String: Bool], words: DayWords, now: Date) -> JSON {
        let place = Dictionary(top.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        let sorted = TaskProvider.byUrgency(facts.filter { !MemoryPolicy.readsAsOrder($0.text) }).enumerated().sorted { a, b in
            (place[a.element.id] ?? 99, a.offset) < (place[b.element.id] ?? 99, b.offset)
        }.map(\.element)
        let speech = DaySpeech(words: words, now: now)
        return .object([
            ("tasks", .array(sorted.map { f in
                var line = TaskProvider.line(f, words: words, now: now)
                if let p = place[f.id], p < places.count {
                    line = "\(places[p]): \(line)"
                    if let x = top.first(where: { $0.id == f.id }), x.kind == .dealBlocker, consent["startup"] ?? false { line += ", \(speech.org(x)) is at \(x.stage ?? "") stage" }
                }
                return .object([("id", .string(String(f.id.dropFirst(5)))), ("title", .string(line))])
            })),
            ("stale_count", .int(facts.filter { ($0.numbers["age_days"] ?? 0) > 14 }.count)),
        ])
    }

    /// The deals JSON with the engine's places written before the programme names.
    static func deadlines(_ facts: [Fact], top: [Insight], words: DayWords, now: Date) -> JSON {
        let place = Dictionary(top.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        return CrmProvider.json(facts.map { f in
            var f = f
            if let p = place[f.id], p < places.count { f.text = "\(places[p]): \(f.text)" }
            return f
        }, words: words, now: now)
    }

    private static let claimsAction = try! NSRegularExpression(pattern: #"\bI(?:'ve| have| just|'ll| will)?(?: just| already)? (?:sent|moved|marked|added|logged|set|saved|scheduled|deleted|completed|booked|emailed|send|move|mark|add|log|save|schedule|delete|book|email)\b"#, options: [.caseInsensitive])

    /// The model's sentences for `items`, or nil when it dropped, added, merged or reordered one, or when a check in the coordinator had to
    /// change its answer. Sentences without a citation are left out: they are not about the items.
    static func accepted(_ r: AdviceResult, items: [Insight]) -> [String]? {
        guard r.kind == "answer", !r.flags.contains(where: { f in ["number", "stripped", "truncated", "model_down"].contains { f.hasPrefix($0) } }), let pack = r.pack else { return nil }
        let refs = Dictionary(pack.items.map { ($0.cid, "\($0.source)/\($0.ref)") }, uniquingKeysWith: { a, _ in a })
        func ref(_ x: Insight) -> String { (x.isTask ? "momentum/" : "crm_hub/") + x.id }
        var out: [String] = [], order: [String] = []
        for s in AnswerChecks.claims(r.text) {
            let cited = AnswerChecks.cited(s).compactMap { refs[$0] }
            guard !cited.isEmpty else { continue }
            let plain = AnswerChecks.stripCites(s, valid: []).0
            for c in cited where order.last != c {
                guard let x = items.first(where: { ref($0) == c }), !order.contains(c), mentions(plain, x) else { return nil }
                order.append(c)
            }
            guard !plain.contains("?"), claimsAction.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)) == nil else { return nil }
            out.append(plain)
        }
        return order == items.map(ref) ? out : nil
    }

    /// The same checks for one sentence of a streamed answer: it is about `x`, and only about it.
    static func accepted(_ s: ReleasedSentence, as x: Insight) -> Bool {
        let refs = Dictionary(s.pack.items.map { ($0.cid, "\($0.source)/\($0.ref)") }, uniquingKeysWith: { a, _ in a })
        let plain = AnswerChecks.stripCites(s.text, valid: []).0
        return Set(AnswerChecks.cited(s.text).compactMap { refs[$0] }) == [(x.isTask ? "momentum/" : "crm_hub/") + x.id] && mentions(plain, x) && !plain.contains("?")
            && claimsAction.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)) == nil && !ClaimLint.claims(plain)
    }

    /// The sentence shares a real word with the item it cites.
    static func mentions(_ s: String, _ x: Insight) -> Bool {
        func words(_ t: String) -> Set<String> { Set(t.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 2 }) }
        let own = words([x.title, x.org ?? "", x.contactName ?? ""].joined(separator: " ")).subtracting(["the", "and", "for", "with"])
        return own.isEmpty || !own.isDisjoint(with: words(s))
    }
}
