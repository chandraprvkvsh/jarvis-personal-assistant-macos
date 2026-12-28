import Foundation

enum Deeds {
    /// Verbs of one row may stand for each other.
    private static let rows: [[String]] = [
        ["send", "email", "mail", "submit", "file", "post", "upload", "deliver", "ship", "reply", "forward", "share"],
        ["pay", "renew", "settle"], ["call", "phone", "ring", "dial"], ["buy", "order", "book", "reserve", "get"], ["buy", "get", "collect", "pick", "fetch", "take"],
        ["book", "renew"], ["write", "draft", "prepare", "make", "update"], ["review", "read", "check"], ["sign"], ["clean", "wash"], ["fix", "repair"], ["return", "deliver", "send", "post"], ["cancel"], ["print"],
    ]
    private static let past = ["sent": "send", "paid": "pay", "bought": "buy", "wrote": "write", "written": "write", "took": "take", "taken": "take", "got": "get", "made": "make", "shipped": "ship", "submitted": "submit", "replied": "reply", "rang": "ring"]
    private static let known = Set(rows.flatMap { $0 })
    private static let report = FallbackParser.rx(#"^(?:(?:hey|ok|okay|yes|jarvis|so|and)[, ]+)*(?:i|we)?(?:['’]ve| have)?\s*(?:(?:just|already|finally|now|also|actually|recently|all)\s+)*(\p{L}+)\b"#)

    private static func base(_ w: String) -> String? {
        let w = w.lowercased()
        return ([past[w], w] + ["ed", "d"].map { w.hasSuffix($0) ? String(w.dropLast($0.count)) : nil }).compactMap { $0 }.first(where: known.contains)
    }
    static func differ(report said: String, title: String) -> Bool {
        guard let m = report.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)), let r = Range(m.range(at: 1), in: said), said[r].lowercased().hasSuffix("d") || past[said[r].lowercased()] != nil,
              let did = base(String(said[r])), let first = title.split(whereSeparator: { !$0.isLetter }).first, !["get", "make", "take"].contains(first.lowercased()), let due = base(String(first)) else { return false }
        let words = said.split(whereSeparator: { !$0.isLetter }).map { $0.lowercased() }
        guard Set(words).isDisjoint(with: ["did", "done", "finished", "completed", "handled", "sorted"]) else { return false }
        let all = [did] + words.filter { $0.hasSuffix("ed") || past[$0] != nil }.compactMap(base)
        return !rows.contains { $0.contains(due) && !Set(all).isDisjoint(with: $0) }
    }
}
