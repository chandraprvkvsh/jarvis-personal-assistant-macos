import Foundation
import JarvisCore
import JarvisCommands

/// Checks a form against the sentence it was filled in for. Pure: it reads the context and changes nothing.
///
/// The model may leave something out or get it wrong; then the whole plan is refused. It can never add anything: each step has to be one of the
/// requests the rules find in the user's own sentence, in the words of that request, about a reminder the user's words name. Text from a
/// title, a note or a web page is in none of those places, whatever it made the model write.
public struct PlanValidator: Sendable {
    let ctx: PlanContext
    private let resolver: TimeResolver
    public init(_ ctx: PlanContext) { self.ctx = ctx; resolver = TimeResolver(timeZone: ctx.timeZone) }

    /// `last`: there is no further try, so a request without a step is named to the user instead of refused.
    public func validate(_ raw: String, last: Bool = false) throws -> ValidPlan { try check(StrictJSON.proposal(raw), last: last) }

    public func check(_ p: PlanProposal, last: Bool = false) throws -> ValidPlan {
        guard !p.steps.isEmpty else { throw PlanError(.noSteps) }
        guard p.steps.count <= PlanProposal.maxSteps else { throw PlanError(.tooManySteps) }
        let u = ctx.utterance
        if PlanCut.retraction.firstMatch(in: u, range: NSRange(u.startIndex..., in: u)) != nil { throw PlanQuestion(line: "It sounded as if you changed your mind halfway, so I did nothing. Please say it again.") }
        let cut = PlanCut(ctx)
        // 1. Which request is each step for?
        var byPiece: [Int: [(step: PlanStep, spec: PlanToolSpec)]] = [:], order: [Int] = []
        for s in p.steps {
            guard let spec = ctx.tools.first(where: { $0.id == s.tool }), spec.tier != nil else { throw PlanError(.unknownTool) }
            try shape(s, spec)
            let i = try piece(of: s, spec, cut, taken: byPiece)
            if byPiece[i] == nil { order.append(i) }
            byPiece[i, default: []].append((s, spec))
        }
        var steps: [ValidStep] = []
        for i in order.sorted() {
            let group = byPiece[i]!, piece = cut.pieces[i]
            let actions = try self.actions(group.map(\.step), group[0].spec, piece)
            steps += actions.map { ValidStep(tool: group[0].spec.id, tier: group[0].spec.tier!, action: $0, quote: piece.text, undoable: group[0].spec.undoable, words: words($0)) }
        }
        guard steps.count <= PlanProposal.maxSteps else { throw PlanQuestion(line: "That is \(steps.count) changes at once. I do at most \(PlanProposal.maxSteps); please say it in parts.") }
        try noRepeats(steps)
        let missing = cut.pieces.indices.filter { byPiece[$0] == nil }
        if !last, missing.contains(where: { !cut.pieces[$0].tools.isEmpty }) { throw PlanError(.wordsMissing) }
        return ValidPlan(steps: steps, leftOut: missing.map { cut.pieces[$0].text })
    }

    // MARK: shape

    private func shape(_ s: PlanStep, _ spec: PlanToolSpec) throws {
        guard Self.isPlain(s.quote, limit: 600) else { throw PlanError(.badText) }
        // A command of the app is read from the user's words alone. Models like to add the hours all the same; nothing reads them.
        if spec.isCommand { return }
        let allowed = Set((spec.needs + spec.may).map(\.rawValue))
        guard Set(s.args.keys).isSubset(of: allowed), spec.needs.allSatisfy({ !(s.args[$0.rawValue] ?? "").trimmed.isEmpty }) else { throw PlanError(.badArguments) }
        for (k, v) in s.args where !Self.isPlain(v, limit: k == PlanArg.text.rawValue ? 300 : 80) { throw PlanError(.badText) }
    }
    /// One line of ordinary words. No markup, links, paths or code.
    static func isPlain(_ s: String, limit: Int) -> Bool {
        guard s.count <= limit, !s.contains(where: { "{}[]<>`|\\~$".contains($0) }) else { return false }
        guard !s.unicodeScalars.contains(where: { [.control, .format, .lineSeparator, .paragraphSeparator, .privateUse].contains($0.properties.generalCategory) }) else { return false }
        return s.range(of: #"://|\bwww\.|(?:^|\s)/\w|\w/\w+/|\b\w+\.(?:com|org|net|io|sh|app)\b"#, options: [.regularExpression, .caseInsensitive]) == nil
    }

    private func piece(of s: PlanStep, _ spec: PlanToolSpec, _ cut: PlanCut, taken: [Int: [(step: PlanStep, spec: PlanToolSpec)]]) throws -> Int {
        let found = cut.said.occurrences(of: PlanWords(s.quote).norms)
        guard !found.isEmpty else { throw PlanError(.quoteNotSaid) }
        var twice = false
        for r in found {
            // The quote may carry the "and" before it, but it must reach the request's first word, unless it is the second of "move A and B to Friday".
            guard let i = cut.pieces.lastIndex(where: { $0.range.lowerBound < r.upperBound }), r.upperBound <= cut.pieces[i].range.upperBound || cut.said.norms[cut.pieces[i].range.upperBound..<r.upperBound].allSatisfy(PlanWords.lead.contains) else { continue }
            let p = cut.pieces[i], before = taken[i]
            guard p.tools.contains(spec.id) else { continue }
            if let before {
                guard before[0].spec.id == spec.id, spec.needs.contains(.target) else { twice = true; continue }
                return i
            }
            guard r.lowerBound <= p.range.lowerBound, cut.said.norms[r.lowerBound..<p.range.lowerBound].allSatisfy(PlanWords.lead.contains) else { continue }
            return i
        }
        throw PlanError(twice ? .repeated : .quoteNotRequest)
    }

    // MARK: arguments

    /// What follows the words of the request: "add a task to |send the report by Friday|".
    private func body(_ spec: PlanToolSpec, _ text: String) throws -> String {
        for c in spec.cues {
            guard let m = c.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: text).map { String(text[$0]).trimmed } }.filter { !$0.isEmpty }.joined(separator: " ")
        }
        throw PlanError(.quoteNotRequest)
    }

    private func actions(_ steps: [PlanStep], _ spec: PlanToolSpec, _ piece: PlanCut.Piece) throws -> [PlanAction] {
        if spec.isCommand {
            guard ctx.command(piece.text) == spec.id else { throw PlanError(.quoteNotRequest) }
            return [.command(id: spec.id, words: piece.text)]
        }
        let body = try body(spec, piece.text), args = steps[0].args
        func arg(_ a: PlanArg) -> String? { args[a.rawValue]?.trimmed.nonEmpty }
        switch spec.id {
        case "task.add":
            let when = try time(arg(.whenText), body, title: arg(.title)!)
            let title = try phrase(arg(.title)!, body)
            try covered(body, by: [title, when?.said])
            return [.addTask(title: title.capitalised, due: when?.date, dueText: when?.said, by: when?.by ?? false)]
        case "note.add":
            _ = try phrase(arg(.text)!, body)
            try covered(body, by: [arg(.text)])
            return [.note(body.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:.")))]       // the user's words, not the model's copy
        case "followup.add":
            let when = try time(arg(.whenText), body, title: arg(.about) ?? "")
            let who = try phrase(arg(.person)!, body), about = try arg(.about).map { try phrase($0, body) } ?? ""
            try covered(body, by: [who, about, when?.said])
            let known = try person(who)
            // Somebody who is not in the contacts: an ordinary reminder, as when it is asked alone.
            guard let known else { return [.addTask(title: "Follow up with \(who)" + (about.isEmpty ? "" : " about \(about)"), due: when?.date, dueText: when?.said, by: when?.by ?? false)] }
            guard let d = when?.date ?? resolver.resolve("tomorrow at 9am", now: ctx.now)?.date else { throw PlanError(.badTime) }
            return [.followUp(known, about: about, due: d, dueText: when?.said ?? "tomorrow at 9am")]
        case "day.read":
            guard let l = PlanList(rawValue: arg(.list)!), let words = PlanCatalog.listWords[l] else { throw PlanError(.badList) }
            let said = Set(PlanWords(body).norms)
            guard !said.isDisjoint(with: words), !(l == .all && PlanList.allCases.contains { $0 != .all && !said.isDisjoint(with: PlanCatalog.listWords[$0]!) }) else { throw PlanError(.badList) }
            // "Read me the note about today", "tell Sam about my day": not one of the lists.
            guard said.isSubset(of: Self.listTalk) else { throw PlanError(.quoteNotRequest) }
            return [.readList(l)]
        case "day.brief": return [.brief]
        case "task.move", "task.done": return try changes(steps, spec, body)
        default: throw PlanError(.unknownTool)
        }
    }
    private static let listTalk = PlanCatalog.listWords.values.reduce(into: PlanWords.small) { $0.formUnion($1) }.union(["out", "what", "what's", "are", "do", "have", "due", "time", "date", "ones", "things", "items", "back", "loud", "aloud", "again", "through", "us", "still", "up", "there", "still", "today", "task", "whole", "been", "i've", "plate", "agenda"])

    private func phrase(_ x: String, _ body: String) throws -> String {
        let want = PlanWords.content(x)
        guard !want.isEmpty else { throw PlanError(.badText) }
        guard PlanWords.inOrder(want, in: PlanWords(body).norms) else { throw PlanError(.wordsNotSaid) }
        return (PlanWords(body).asSaid(x, article: true) ?? x).trimmingCharacters(in: CharacterSet(charactersIn: " ,;:."))
    }
    /// "Unless it rains", "but not to Sam" and whatever else the model left out.
    private func covered(_ body: String, by parts: [String?]) throws {
        var left = PlanWords.content(body)
        for p in parts { for w in PlanWords.content(p ?? "") { if let i = left.firstIndex(of: w) { left.remove(at: i) } } }
        guard left.isEmpty else { throw PlanError(.wordsMissing) }
    }

    private static let repeats = try! NSRegularExpression(pattern: #"\b(?:every|each) (?:(?:other|single|second) )?(?:day|week|month|year|morning|evening|night|weekday|weekend|mon|tue|wed|thu|fri|sat|sun)|\b(?:weekly|monthly|weekdays)\b|\bdaily$"#, options: [.caseInsensitive])

    /// The time words the model copied: they must be the user's, all of them, and code alone turns them into a date.
    private func time(_ text: String?, _ body: String, title: String) throws -> (date: Date, said: String, by: Bool)? {
        if Self.repeats.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) != nil { throw PlanQuestion(line: "One of those repeats. Please say that one on its own, so I get the rhythm right. Nothing was changed.") }
        let heard = PlanWords(body).norms, ex = resolver.extract(from: body)
        var spoken = ex.whenText.map { PlanWords.content($0) } ?? []
        let copied = PlanWords.content(text ?? "")
        for w in copied + PlanWords.content(title) { if let i = spoken.firstIndex(of: w) { spoken.remove(at: i) } }
        guard spoken.isEmpty else { throw PlanError(.whenMissing) }
        guard let text else { return nil }
        guard !copied.isEmpty, Set(copied).isSubset(of: heard) else { throw PlanError(.whenNotSaid) }
        // With the user's own "by" or "at" in front, which the model likes to drop.
        let said = ex.whenText.flatMap { Set(PlanWords.content($0)) == Set(copied) ? $0 : nil } ?? text, kind = resolver.extract(from: said).kind
        guard let r = resolver.resolve(said, now: ctx.now, kind: kind) else { throw PlanError(.badTime) }
        guard r.date > ctx.now else { throw PlanQuestion(line: "\(Voice.describe(r.date, now: ctx.now, timeZone: ctx.timeZone).capitalised) is already behind us. Please say it again with a time to come. Nothing was changed.") }
        return (r.date, said, kind == .by)
    }

    // MARK: which reminder

    /// Words that turn a request about a known reminder into something else.
    private static let turns: Set<String> = ["not", "no", "don't", "dont", "never", "unless", "except", "if", "without", "wait", "instead", "said", "says", "but", "maybe"]
    private static let many: Set<String> = ["all", "everything", "ones", "tasks", "reminders", "them", "those", "these", "things", "items"]
    private static let which = "I am not sure which reminder you mean. Say it with its name. Nothing was changed."

    private func changes(_ steps: [PlanStep], _ spec: PlanToolSpec, _ body: String) throws -> [PlanAction] {
        let moves = spec.id == "task.move", said = PlanWords(body).norms
        let titles = Set(ctx.tasks.flatMap { PlanWords($0.title).norms })
        guard !said.contains(where: { Self.turns.contains($0) && !titles.contains($0) }) else { throw PlanError(.quoteNotRequest) }
        var when: (date: Date, said: String, by: Bool)?
        if moves {
            // One time for all of them; "A to Monday and B to Friday" are two requests.
            guard Set(steps.map { PlanWords.content($0.args[PlanArg.whenText.rawValue] ?? "") }).count == 1 else { throw PlanError(.whenNotSaid) }
            guard let w = try time(steps[0].args[PlanArg.whenText.rawValue]?.trimmed.nonEmpty, body, title: "") else { throw PlanError(.badArguments) }
            when = w
        }
        func act(_ t: PlanTask) -> PlanAction { moves ? .moveTask(t, to: when!.date, dueText: when!.said) : .completeTask(t) }
        let named = moves ? resolver.extract(from: body).rest : body
        let targets = steps.map { $0.args[PlanArg.target.rawValue]!.trimmed.lowercased() }
        if steps.count == 1, let set = try selected(targets[0], PlanWords(named).norms) {
            guard !set.isEmpty else { throw PlanQuestion(line: "There is nothing like that on your list, so I left everything as it is.") }
            guard set.count <= PlanProposal.maxSteps else { throw PlanQuestion(line: "That is \(set.count) reminders. I change at most \(PlanProposal.maxSteps) at once; please say it in parts. Nothing was changed.") }
            return set.map(act)
        }
        // The reference is only believed when the user's words lead to the same reminder.
        var parts = steps.count == 1 ? [named] : named.replacingOccurrences(of: #",? and |, "#, with: "\u{1}", options: [.regularExpression, .caseInsensitive]).split(separator: "\u{1}").map(String.init)
        var out: [PlanAction] = []
        let all = ctx.tasks.map { TaskItem(id: $0.id, title: $0.title, due: $0.due, createdAt: ctx.now) }
        for x in targets {
            guard let t = ctx.tasks.first(where: { $0.ref == x }) else { throw PlanError(.badTarget) }
            var hit: Int?, unsure: [TaskItem] = []
            for (i, p) in parts.enumerated() {
                switch TaskMatcher.decide(TaskMatcher.rank(query: p, tasks: all), confidence: 1) {
                case .unique(let u, _): if u.id == t.id { hit = i }
                case .ambiguous(let c): if c.contains(where: { $0.id == t.id }) { unsure = c }
                case .none: break
                }
            }
            guard let hit else {
                if unsure.count > 1 { throw PlanQuestion(line: "Which one do you mean: " + unsure.map { "\"\(Self.quoted($0.title))\"" }.joined(separator: " or ") + "? Please say it all again with the full name. Nothing was changed.") }
                if TaskMatcher.tokens(named).isEmpty { throw PlanQuestion(line: Self.which) }
                throw PlanError(.badTarget)
            }
            parts.remove(at: hit)
            out.append(act(t))
        }
        guard parts.allSatisfy({ PlanWords.content($0).isEmpty }) else { throw PlanError(.wordsMissing) }
        return out
    }

    /// A set the user named: "all the overdue ones". nil = `x` is no set.
    private func selected(_ x: String, _ said: [String]) throws -> [PlanTask]? {
        let words: Set<String>, items: [PlanTask]
        var cal = Calendar(identifier: .gregorian); cal.timeZone = ctx.timeZone
        switch x {
        case "overdue": words = ["overdue", "late"]; items = ctx.tasks.filter { ($0.due ?? .distantFuture) < ctx.now }
        case "today": words = ["today", "today's"]; items = ctx.tasks.filter { $0.due.map { cal.isDate($0, inSameDayAs: ctx.now) } ?? false }
        case "last_listed": words = ["them", "those", "these"]; items = ctx.lastListed.compactMap { id in ctx.tasks.first { $0.id == id } }
        default: return nil
        }
        let s = Set(said)
        guard !s.isDisjoint(with: words), !s.isDisjoint(with: Self.many), s.subtracting(words).subtracting(Self.many).isSubset(of: PlanWords.small) else { throw PlanError(.badTarget) }
        return items
    }

    /// nil = not in the contacts. Whole words only: "Ann" is not "Joanna".
    private func person(_ q: String) throws -> PlanPerson? {
        let want = PlanWords(q).norms.map { $0.replacingOccurrences(of: "'s", with: "") }
        guard Set(want).isDisjoint(with: ["him", "her", "them"]) else { throw PlanQuestion(line: "Follow up with whom? Say it with the name. Nothing was changed.") }
        func names(_ p: PlanPerson) -> [String] { PlanWords(p.name).norms }
        var found = ctx.people.filter { names($0) == want }
        if found.isEmpty { found = ctx.people.filter { Set(want).isSubset(of: names($0)) } }
        if found.isEmpty { found = ctx.people.filter { !Set(names($0)).isDisjoint(with: want) && Set(want).subtracting(["from", "at"]).isSubset(of: names($0) + PlanWords($0.org ?? "").norms) } }
        if found.count > 1 { throw PlanQuestion(line: "Which one do you mean: " + found.prefix(4).map { Self.quoted($0.name) + ($0.org.map { " at \(Self.quoted($0))" } ?? "") }.joined(separator: ", or ") + "? Please say it all again with the full name. Nothing was changed.") }
        return found.first
    }

    private func noRepeats(_ steps: [ValidStep]) throws {
        var seen: Set<String> = []
        for s in steps {
            let key: String
            switch s.action {
            case .moveTask(let t, _, _), .completeTask(let t): key = t.id.uuidString
            case .addTask(let t, _, _, _): key = "add " + PlanWords.content(t).sorted().joined(separator: " ")
            case .note(let t): key = "note " + PlanWords.content(t).joined(separator: " ")
            case .expense(let a, _, let w, _): key = "expense \(a) \(w)"
            case .followUp(let p, let a, _, _): key = "follow \(p.id) \(a)"
            case .readList(let l): key = "read \(l)"
            case .brief: key = "brief"
            case .command(let id, _): key = id
            }
            guard seen.insert(key).inserted else { throw PlanError(.repeated) }
        }
    }

    // MARK: words

    /// Stored or spoken text inside a sentence of Jarvis: one line, no quotation marks, not endless.
    static func quoted(_ s: String) -> String {
        let t = s.unicodeScalars.map { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) || $0 == "\"" ? " " : String($0) }.joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.count > 90 ? t.prefix(90).trimmingCharacters(in: .whitespaces) + "..." : t
    }
    private func words(_ a: PlanAction) -> String { Self.words(a, now: ctx.now, timeZone: ctx.timeZone) }
    static func words(_ a: PlanAction, now: Date, timeZone: TimeZone) -> String {
        func at(_ d: Date) -> String { Voice.describe(d, now: now, timeZone: timeZone) }
        func day(_ d: Date) -> String {
            var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
            if cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: now)).day == 1 { return "yesterday" }
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "EEEE d MMMM"; return "on " + f.string(from: d)
        }
        switch a {
        case .addTask(let t, let d, _, let by): return "add \"\(quoted(t))\"" + (d.map { (by ? ", due by " : ", for ") + at($0) } ?? ", without a date")
        case .moveTask(let t, let d, _): return "move \"\(Self.quoted(t.title))\" to \(at(d))"
        case .completeTask(let t): return "mark \"\(Self.quoted(t.title))\" done"
        case .note(let t): return "save the note \"\(Self.quoted(t))\""
        case .expense(let a, let c, let w, let on): return "log \(a == a.rounded() ? String(Int(a)) : String(a))\(c.isEmpty ? "" : " " + c) on \"\(Self.quoted(w))\"" + (on.map { ", spent " + day($0) } ?? "")
        case .followUp(let p, let about, let d, _): return "set a follow-up with \(Self.quoted(p.name))\(about.isEmpty ? "" : " about \(Self.quoted(about))") for \(at(d))"
        case .readList(let l):
            switch l {
            case .overdue: return "read what is overdue"; case .today: return "read what is due today"; case .later: return "read what comes later"
            case .noTime: return "read what has no date"; case .done: return "read what is done"; case .all: return "read your list"
            }
        case .brief: return "brief you on the day"
        case .command(_, let w): return "do \"\(Self.quoted(w))\""
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
    var capitalised: String { prefix(1).uppercased() + dropFirst() }
}

extension ValidPlan {
    /// Steps that `BrainCheck` has checked against the user's words already. They are confirmed and done like any other plan.
    public static func checked(_ actions: [PlanAction], leftOut: [String], now: Date, timeZone: TimeZone) -> ValidPlan {
        func spec(_ a: PlanAction) -> PlanToolSpec? {
            let id: String
            switch a {
            case .addTask: id = "task.add"; case .moveTask: id = "task.move"; case .completeTask: id = "task.done"; case .note, .expense: id = "note.add"      // both are kept in the journal and taken back alike
            case .followUp: id = "followup.add"; case .readList: id = "day.read"; case .brief: id = "day.brief"; case .command(let c, _): id = c
            }
            return PlanCatalog.tools.first { $0.id == id }
        }
        return ValidPlan(steps: actions.map { a in ValidStep(tool: spec(a)?.id ?? "", tier: spec(a)?.tier ?? .H, action: a, quote: "", undoable: spec(a)?.undoable ?? false, words: PlanValidator.words(a, now: now, timeZone: timeZone)) }, leftOut: leftOut)
    }
}
