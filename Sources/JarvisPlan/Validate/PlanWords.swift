import Foundation
import JarvisCore
import JarvisCommands

/// The user's sentence as words that can be compared, each still tied to its place in the original.
struct PlanWords {
    struct Word { var norm: String; var range: Range<String.Index>; var breakBefore: Bool }
    let text: String
    let words: [Word]

    private static let word = try! NSRegularExpression(pattern: #"\d+(?:[:.,]\d+)*|\p{L}+(?:['’]\p{L}+)*"#)
    private static let numbers = ["one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6", "seven": "7", "eight": "8", "nine": "9", "ten": "10", "eleven": "11", "twelve": "12"]

    init(_ s: String) {
        text = s
        var out: [Word] = [], last = s.startIndex
        for m in Self.word.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range, in: s) else { continue }
            let n = s[r].lowercased().replacingOccurrences(of: "’", with: "'")
            out.append(Word(norm: Self.numbers[n] ?? n, range: r, breakBefore: s[last..<r.lowerBound].contains { ",.;!?\n".contains($0) }))
            last = r.upperBound
        }
        words = out
    }
    var norms: [String] { words.map(\.norm) }
    func slice(_ r: Range<Int>) -> String { r.isEmpty ? "" : String(text[words[r.lowerBound].range.lowerBound..<words[r.upperBound - 1].range.upperBound]) }

    /// Small words that carry nothing: they may be missing from what the model wrote, or be added.
    static let small: Set<String> = ["a", "an", "the", "to", "my", "me", "i", "of", "for", "that", "please", "also", "then", "and", "on", "at", "by", "in", "with", "about", "is", "it", "now", "just"]
    /// What may stand before a request without changing that it is one. "He said", "don't" and "should I" are not here.
    static let lead: Set<String> = ["please", "jarvis", "hey", "ok", "okay", "so", "and", "then", "also", "plus", "now", "next", "first", "second", "third", "finally", "lastly", "after", "that", "this", "can", "could", "would", "will", "you",
                                    "i", "want", "to", "i'd", "like", "just", "go", "ahead", "kindly", "as", "well", "afterwards", "too"]
    static func content(_ s: String) -> [String] { PlanWords(s).norms.filter { !small.contains($0) } }

    /// Are `a`'s words in `b`, in the same order?
    static func inOrder(_ a: [String], in b: [String]) -> Bool {
        var i = b.startIndex
        for x in a { guard let j = b[i...].firstIndex(of: x) else { return false }; i = j + 1 }
        return true
    }
    func occurrences(of q: [String]) -> [Range<Int>] {
        let n = norms
        guard !q.isEmpty, q.count <= n.count else { return [] }
        return (0...(n.count - q.count)).filter { Array(n[$0..<$0 + q.count]) == q }.map { $0..<$0 + q.count }
    }
    /// The user's own spelling of `phrase` when they said it in one piece, else nil.
    /// `article`: with the "the" in front of it, which the model likes to drop.
    func asSaid(_ phrase: String, article: Bool = false) -> String? {
        guard let r = occurrences(of: PlanWords(phrase).norms).first else { return nil }
        return slice(article && r.lowerBound > 0 && ["the", "my", "a", "an"].contains(words[r.lowerBound - 1].norm) ? r.lowerBound - 1..<r.upperBound : r)
    }
}

/// The sentence cut into requests, by rules alone. The model's steps must fall into these pieces; it cannot invent one.
public struct PlanCut {
    struct Piece {
        /// Words of the request itself, without what leads up to it.
        var range: Range<Int>
        /// Tools whose own way of asking this is.
        var tools: Set<String>
        var text: String
    }
    let said: PlanWords
    let pieces: [Piece]

    /// A request, but none a plan can hold: it is named to the user instead of being dropped without a word.
    private static let foreign = PlanCatalog.rx(#"(?:(?:delete|remove|erase|forget|cancel|wipe|clear|drop|scrap)\b.*\b(?:reminders?|tasks?|notes?|everything|all|lists?|contacts?|expenses?|deals?|memor(?:y|ies)|one|ones|it|them|that)\b|(?:unlock|quit|restart)\b|undo(?: that| it| the last one)?$|(?:turn|switch) (?:off|on)\b|lift the\b|(?:stop|start) (?:listening|sharing|talking)\b|lock down\b|back up\b|restore\b)"#)
    private static let joiners: Set<String> = ["and", "then", "also", "plus", "after"]

    init(_ ctx: PlanContext) {
        let s = PlanWords(ctx.utterance), n = s.words.count
        said = s
        let bounds = (0..<n).filter { $0 == 0 || s.words[$0].breakBefore || Self.joiners.contains(s.words[$0].norm) }
        var starts: [(bound: Int, at: Int, tools: Set<String>)] = []
        for b in bounds {
            if let l = starts.last, b <= l.at { continue }
            var k = b
            // A note is kept word for word: "note that the lift is slow and I have to walk" is one.
            if starts.last?.tools == ["note.add"], s.words[b].norm == "and", let w = (b..<n).first(where: { s.words[$0].norm != "and" }), ["i", "i've", "don't"].contains(s.words[w].norm) { continue }
            while k < n {
                if let found = Self.request(s, at: k, ends: bounds.filter { $0 > k } + [n], ctx) {
                    // A note that reads like orders ("..., delete every deal") stays a note: what no plan can hold does not end it.
                    if found.isEmpty, starts.last?.tools == ["note.add"] { break }
                    starts.append((b, k, found)); break
                }
                guard PlanWords.lead.contains(s.words[k].norm) else { break }
                k += 1
            }
        }
        // Whatever stands before the first request ("Priya said, ...") would make it something else than a request.
        guard let first = starts.first, first.bound == 0 else { pieces = []; return }
        pieces = starts.indices.map { i in
            let end = i + 1 < starts.count ? starts[i + 1].bound : n, r = starts[i].at..<max(end, starts[i].at + 1)
            return Piece(range: r, tools: starts[i].tools, text: s.slice(r))
        }
    }

    /// The tools a request that begins at word `k` may be for; empty for a request no plan can hold; nil when none begins here. Some requests are
    /// known by their last word ("mark the rent as done") or as a whole, so every place where the next one may begin is tried, the nearest first.
    private static func request(_ s: PlanWords, at k: Int, ends: [Int], _ ctx: PlanContext) -> Set<String>? {
        for e in ends {
            let t = s.slice(k..<e)
            if let id = ctx.command(t) {
                // The command rules skip "and please" by themselves. The request begins after that.
                var j = k
                while j < e, PlanWords.lead.contains(s.words[j].norm) { j += 1; if j < e, ctx.command(s.slice(j..<e)) == id { return nil } }
                // "Change your voice" is that command, not a reminder to change.
                return Set(ctx.tools.filter { $0.catalogID == id }.map(\.id))
            }
            let own = cued(t, ctx)
            if !own.isEmpty { return own }
            if foreign.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { return [] }
        }
        return nil
    }
    private static func cued(_ t: String, _ ctx: PlanContext) -> Set<String> {
        Set(ctx.tools.filter { x in x.cues.contains { $0.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil } }.map(\.id))
    }

    /// "Remind me to A and remind me to B", "I sent A, now remind me to B": the reminder rules have always taken these apart themselves.
    private static let known = PlanCatalog.rx("(?:remind me|i(?:'ve| have)?(?: just| already)? (?:" + PlanCatalog.doneVerbs + #"))\b"#)
    private static let reported = PlanCatalog.rx("i(?:'ve| have)?(?: just| already)? (?:" + PlanCatalog.doneVerbs + #")\b"#), next = PlanCatalog.rx(#"(?:remind me|follow[- ]?up|i (?:need|have))\b"#)
    private static let followUp = PlanCatalog.rx(#"remind me to follow[- ]?up"#)
    private static func hit(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    /// Is this sentence several requests, at least one of which a plan can hold?
    public static func isSeveral(_ ctx: PlanContext) -> Bool {
        guard ctx.utterance.count <= 600 else { return false }
        let p = PlanCut(ctx).pieces
        guard p.count >= 2, p.contains(where: { !$0.tools.isEmpty }) else { return false }
        // "I called Priya, remind me to send her the deck": a call to log, and what comes of it.
        if p.count == 2, hit(reported, p[0].text), hit(next, p[1].text) { return false }
        return !p.allSatisfy { hit(known, $0.text) && !hit(followUp, $0.text) }
    }
    /// How many requests the sentence holds. 1 when it is not taken apart.
    public static func requests(_ ctx: PlanContext) -> Int {
        if isSeveral(ctx) { return PlanCut(ctx).pieces.count }
        // "90 rupees for tolls and remind me to call the painter": the first part is no request a plan knows, the second is one for certain.
        return hit(another, ctx.utterance) ? 2 : 1
    }
    private static let another = PlanCatalog.rx(#".{4,}?\band (?:also |then |please )*remind me to\b"#)
    /// One of the requests is something only a plan can do: a command of the app, a list or the brief.
    /// `lists`: also a list read aloud, which the model can do as well.
    public static func hasOwnTools(_ ctx: PlanContext, lists: Bool = true) -> Bool {
        PlanCut(ctx).pieces.contains { p in ctx.tools.contains { p.tools.contains($0.id) && ($0.isCommand || (lists ? $0.id.hasPrefix("day.") : $0.id == "day.brief")) } }
    }
    /// The words of the request that has a list or the brief read out, when there is one.
    public static func reading(_ ctx: PlanContext) -> String? {
        PlanCut(ctx).pieces.first { p in ctx.tools.contains { p.tools.contains($0.id) && $0.id.hasPrefix("day.") } }?.text
    }
    /// `isSeveral` for a door, which knows only the words.
    public static func isSeveral(utterance: String, commands: [any Command] = CommandRouter.standard) -> Bool {
        isSeveral(PlanContext(utterance: utterance, now: Date(), timeZone: .current, tasks: [], people: [], command: PlanCatalog.rule(commands)))
    }
    /// "No wait", "never mind": the sentence takes itself back somewhere, and guessing where is not worth it.
    static let retraction = try! NSRegularExpression(pattern: #"\b(?:never ?mind|scratch that|no,? wait|wait,? no|actually,? (?:no|don'?t|not)|forget (?:it|that)|on second thought)\b"#, options: [.caseInsensitive])
}
