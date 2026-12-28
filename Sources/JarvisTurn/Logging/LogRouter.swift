import Foundation
import KitStore
import JarvisCore
import JarvisCrm
import JarvisTrash
import JarvisJournal
import JarvisScheduler
import JarvisWeb
import JarvisSuite
import JarvisAdvisor
import JarvisRituals
import JarvisPlan
import KitAdvice
import ConsoleCore

/// Everything the user logs or changes by speaking, outside the reminder list: notes, expenses, decisions, people, deals, applications,
/// follow-ups. Also "undo", and corrections of what was just said ("make it Friday", "no, I meant Rahul"), for reminders too.
///
/// Rules on whole sentences; no model. Three ways a sentence can end:
/// - an order or a plain statement the rules know: done at once, read back, and "undo" takes it back for ten minutes;
/// - a guess ("aaj investor se mila"): read back, and nothing is stored before a yes;
/// - anything else: nil, and the sentence goes the normal way.
/// Text from the stores is only ever compared and shown. It is never read as a request.
public final class LogRouter: UtteranceRouter, @unchecked Sendable {
    static let window: TimeInterval = 600
    static let readBack = "Let me read that back."
    static let inVitalis = "That one is in Vitalis. Change it or reject it there."
    static let notThat = "I cannot change that one this way. Say the whole thing again. Nothing was changed."
    static let nothingToUndo = "There is nothing recent to undo."

    let runtime: Runtime
    let advisor: Advising?
    private let gate = TurnLock()
    private let resolver: TimeResolver
    private let classifier: IntentClassifier

    // All of this belongs to the turn that holds `gate`.
    private struct Undo { var crm: [Int] = [], journal: [Int] = [], tasks: [UUID] = [], pipelineToo = false, what = "", at: Date, seq: Int64 = 0
        /// The entry this one was put in the place of.
        var replaced: LogChange?
        var isEmpty: Bool { crm.isEmpty && journal.isEmpty && tasks.isEmpty && !pipelineToo } }
    private struct Focus { var change: LogChange; var undo: Undo; var at: Date; var proposal: String? }
    private struct Question { enum Kind { case confirm(LogChange), choose([(name: String, change: LogChange)]), takeBack }; var kind: Kind; var line: String; var until: Date; var channel = TurnChannel.current }
    private struct Waiting { var change: LogChange; var until: Date }
    private var undo: Undo?, focus: Focus?, question: Question?, waiting: [String: Waiting] = [:]
    /// The waiting change that is being replaced: taking it off the card must not lose what it was about.
    private var correcting: String?
    /// This turn gave its words to Vitalis, so they must not be kept.
    private var handedOver = false
    private var lastPerson: (ref: PersonRef, at: Date)?
    private var lastLines: [String] = []
    private let changeLock = NSLock(); private var changeCount = 0
    private var crmBooks: (store: CrmStore, ledger: RowLedger)?, journalBooks: (store: JournalStore, ledger: RowLedger)?

    init(runtime: Runtime, advisor: Advising?) {
        self.runtime = runtime; self.advisor = advisor
        resolver = TimeResolver(timeZone: runtime.options.timeZone)
        let tz = runtime.options.timeZone, clock = runtime.clock
        classifier = IntentClassifier(router: nil, clock: { WallClock(date: clock.now(), timeZone: tz) })
    }

    static func find(in routers: [UtteranceRouter]) -> LogRouter? {
        for r in routers { if let l = r as? LogRouter { return l }; if let s = r as? SuiteRouter, let l = find(in: s.extra) { return l } }
        return nil
    }

    enum Trouble: Error { case say(String), which([(name: String, change: LogChange)]) }

    public func route(_ raw: String) async -> RoutedReply? {
        await gate.take()
        var r = await turn(raw)
        // Whoever asks "Shall I ...?" listens for the answer.
        if question != nil, r?.lines.last?.hasSuffix("?") == true { r?.asksBack = true }
        // Whatever Jarvis asked before is settled by a turn that was answered here: a later "yes" must not reach an older question.
        if let r { lastLines = r.lines; await runtime.pipeline.dropQuestion() }
        await gate.give()
        return r
    }

    /// Whole sentences that are the log's own, in the words the docs give: they need no model, and it has no tool for them.
    func fixed(_ raw: String) async -> RoutedReply? {
        if let f = HinglishReminder.sure(raw, now: now, timeZone: runtime.options.timeZone) {
            // On the list already: whoever reads it next says so.
            let there = ((try? await runtime.store.openTasks()) ?? []).contains { $0.due == f.due && $0.title.caseInsensitiveCompare(f.title) == .orderedSame }
            return there ? nil : await route(raw)
        }
        // "Actually make it 11", right after one reminder was set or moved: nothing else can be meant.
        if Self.newHour.matches(raw), let l = runtime.replyHistory().last, now.timeIntervalSince(l.at) < BrainRouter.window, l.reply.outcomes.count == 1, let o = l.reply.outcomes.first,
           [.added, .rescheduled].contains(o.kind), o.task?.due != nil { return await route(raw) }
        // "Add contact Asha at Orbit and remind me to call her": two requests are read by the model.
        guard !Self.joined.matches(raw) else { return nil }
        if CrmRouter.isFixed(raw) || JournalRouter.isFixed(raw) { return await route(raw) }
        guard Self.dropsExpense.matches(SpokenForms.plain(raw).text), let r = await route(raw), r.asksBack else { return nil }
        return r
    }
    /// The rules read this as something to log or change, so they can answer when the model is slow.
    func knows(_ raw: String) -> Bool { let (t, asked) = SpokenForms.plain(raw); return !asked && forms.parse(t) != nil }
    private static let newHour = Rx(#"^(?:(?:ok|okay|jarvis)[ ,.]+)*(?:(?:actually|no|sorry|wait)[ ,.]+)+(?:please )?make (?:it|that) (?:at |for )?(?:1[0-2]|[1-9])(?::[0-5]\d)?(?: ?[ap]\.?m\.?| o'?clock)?[ .!]*$"#)
    private static let joined = Rx(#"[,;]|[.?!] \S|\b(?:and|then|also|but|aur)\b"#)
    private static let dropsExpense = Rx("^(?:delete|remove|erase) (?:the |my )\\S+(?: \\S+){0,3} expense$")

    // MARK: the turn

    private var now: Date { runtime.clock.now() }

    private func turn(_ raw: String) async -> RoutedReply? {
        let (t, asked) = SpokenForms.plain(raw)
        guard !t.isEmpty, t.count <= 500 else { question = nil; return nil }
        let last = runtime.replyHistory().last?.reply, mine = last != nil && last?.answerLines == lastLines
        // A question may stand behind something else that was done in the same turn. Nothing came after it, so the answer is for it.
        let open = mine || !lastLines.isEmpty && last.map { $0.answerLines.count > lastLines.count && Array($0.answerLines.suffix(lastLines.count)) == lastLines } == true
        let q = question; question = nil; handedOver = false
        do {
            if let q, open, q.until > now, q.channel != TurnChannel.current {
                // A question stays open for the channel it was asked in; the other one cannot answer it.
                if let op = FallbackParser(resolver: resolver).parse(t, now: now).first?.op, [.confirm, .deny].contains(op) {
                    question = q
                    return RoutedReply(lines: ["That was asked \(q.channel == .typed ? "on screen" : "aloud"), so it is answered there."])
                }
            } else if let q, open, q.until > now, let line = try await answer(q, t) { return RoutedReply(lines: line) }
            if let f = HinglishReminder.parse(raw, now: now, timeZone: runtime.options.timeZone) { return await remind(f, raw) }
            if let s = given { given = nil; return try await one((s, nil), t, raw).map { RoutedReply(lines: $0, privateInput: handedOver) } }
            if asked { return try await ask(t, raw) }
            if let g = Self.restoreRx.groups(t.lowercased()) {
                if let q = g[1], !["it", "that", "it back", "that back"].contains(q) { return try await restore(q, raw) }
                if let lines = try await undoLast(mine: mine) { return RoutedReply(lines: lines) }
                return nil
            }
            var t = t
            var c = Correction.parse(t)
            // The answer to "How sure are you, in percent?"
            if c == nil, mine, case .decision? = focus?.change.op, Self.percent(t) != nil { c = .to(t, explicit: false, move: false) }
            if let c {
                if last?.privateInput == true, last?.outcomes.contains(where: { $0.task != nil }) != true {
                    // Health went to Vitalis, or a date or an evening answer was kept by the rituals. A correction of it is as private,
                    // and must not land here, at an older change, or at a model.
                    if case .to(let x, false, _) = c, forms.parse(x) != nil || Self.isRequest(x, resolver, now) {} else { return RoutedReply(lines: [last?.lines.contains { $0.contains("Vitalis") } == true ? Self.inVitalis : Self.notThat], privateInput: true) }
                }
                if let lines = try await correct(c, mine: mine, raw: raw) { return RoutedReply(lines: lines) }
                if case .undo = c { return nil }
                if let rest = Correction.remainder(t), forms.parse(rest) != nil || Self.isRequest(rest, resolver, now) { t = rest }
            }
            if let lines = try await requests(t, raw: raw) { return RoutedReply(lines: lines, privateInput: handedOver) }
            return Self.plainOnly ? nil : try await guess(t, raw: raw)
        } catch Trouble.say(let line) { return RoutedReply(lines: [line]) }
        catch Trouble.which(let options) {
            let line = "Which one: " + options.map(\.name).joined(separator: ", or ") + "?"
            question = Question(kind: .choose(options), line: line, until: now.addingTimeInterval(60))
            return RoutedReply(lines: [line])
        }
        catch JournalError.badAmount { return RoutedReply(lines: ["That amount does not look right. Nothing was saved."]) }
        catch JournalError.badConfidence { return RoutedReply(lines: ["Confidence should be between 1 and 99 percent. Nothing was saved."]) }
        catch JournalError.noDecision(let q) { return RoutedReply(lines: ["I have no open decision about \"\(q)\"."]) }
        catch JournalError.manyDecisions(let m) { return RoutedReply(lines: ["Which decision: " + m.joined(separator: "; ") + "? Say it with more of the words."]) }
        catch RowLedger.Failure.changedSince { return RoutedReply(lines: ["That was changed again since, so I left it alone."]) }
        catch { NSLog("Logging failed: \(type(of: error))"); return RoutedReply(lines: ["Something went wrong saving that. Nothing was changed."]) }
    }

    private func remind(_ f: HinglishReminder.Found, _ raw: String) async -> RoutedReply {
        if f.isHealth, let suite { return await suite.propose(raw) }
        guard !f.title.isEmpty else { return RoutedReply(lines: ["Remind you of what? Say the whole reminder again."]) }
        focus = nil
        return RoutedReply(lines: await runtime.pipeline.run(.create(title: f.title.prefix(1).uppercased() + f.title.dropFirst(), due: f.due), words: raw).lines)
    }

    private var forms: SpokenForms { SpokenForms(now: now, resolver: resolver) }
    /// "remind me ...", "delete the dentist": something the reminder side understands on its own.
    private static func isRequest(_ t: String, _ resolver: TimeResolver, _ now: Date) -> Bool {
        FallbackParser(resolver: resolver).parse(t, now: now).contains { ![.chat, .confirm, .deny].contains($0.op) }
    }

    private func ask(_ t: String, _ raw: String) async throws -> RoutedReply? {
        guard let p = forms.parse(t, question: true), p.what == .ask else { return nil }
        return try await facts(raw)
    }
    /// Questions about the stores, answered by the modules that own them.
    private func facts(_ raw: String) async throws -> RoutedReply? {
        let clock = runtime.clock, store = runtime.store, tz = runtime.options.timeZone
        let f = CrmRouter(store: try crm().store, timeZone: tz, now: { clock.now() }, createReminder: { _, _ in nil }, openTaskIDs: { ids in
            Set(try await store.openTasks().map(\.id.uuidString)).intersection(ids)
        }, dueDates: { [runtime] ids in await SuiteWiring.dueDates(runtime: runtime, ids: ids) })
        let text = SpokenForms.plain(raw).text
        if CrmRouter.command(in: text) == .question { return await f.route(text) }
        return await JournalRouter(store: try journal().store, timeZone: tz, now: { clock.now() }, isPrivate: { LocalBackend.holdsPrivate($0) }).route(text)
    }

    /// One sentence may hold several requests: "I called Priya, remind me to send her the pricing tomorrow".
    private func requests(_ t: String, raw: String) async throws -> [String]? {
        if let p = forms.parse(t), case .note = p.what { return try await one(t, raw) }       // a note is kept word for word
        if JournalRouter.unreadExpense(t) { return [JournalRouter.unreadAmount] }
        if let g = Self.thenRemind.groups(t), let first = g[1], let rest = g[2], forms.parse(first) != nil, let a = try await one(first, raw) {
            guard question == nil, let entry = undo else { return a + ["Say the reminder again, please."] }
            var b = try await one(rest, rest)
            if b == nil {
                let r = await runtime.pipeline.handle(utterance: rest)
                b = r.lines
                undo = entry
                if r.outcomes.contains(where: { $0.kind == .added }) { undo?.pipelineToo = true; undo?.seq = await seq() }
            } else if var both = undo { both.crm = entry.crm + both.crm; both.journal = entry.journal + both.journal; both.tasks += entry.tasks; both.what = "Both are gone."; undo = both }
            return a + (b ?? [])
        }
        if let g = Self.thenMore.groups(t), let a = g[1], var b = g[2] {
            if Self.startsWithAmount.matches(b) { b = "spent " + b }
            if var x = forms.parse(a), var y = forms.parse(b), Self.plainStatement(x.what), Self.plainStatement(y.what) {
                // "Yesterday I paid 400 for A and 150 for B": the day is said once and counts for both.
                if case .expense(let m, _, _) = x.what, case .expense(let n, _, _) = y.what, (x.day == nil) != (y.day == nil) {
                    switch forms.spentOn(t, amounts: [m, n], others: false) { case .none: break; case .on(let d): x.day = d; y.day = d; case .unclear: return [SpokenForms.whichDay] }
                }
                // "40 rupees on tea and 60 on biscuits": rupees are said once too.
                if case .expense(let m, let c, let v) = x.what, case .expense(let n, let d, let w) = y.what, Set([c, d]) == ["", "INR"] {
                    x.what = .expense(amount: m, currency: "INR", what: v); y.what = .expense(amount: n, currency: "INR", what: w)
                }
                guard let l1 = try await one(x, a, raw) else { return try await one(t, raw) }
                guard question == nil, let first = undo else { return l1 }
                guard let l2 = try await one(y, b, raw) else { return l1 }
                if question == nil, var both = undo { both.crm = first.crm + both.crm; both.journal = first.journal + both.journal; both.what = "Both are gone."; undo = both }
                return l1 + l2
            }
        }
        if case .expense(_, _, let w)? = forms.parse(t)?.what, SpokenForms.holdsAnother(w) { return [SpokenForms.whichDay] }
        return try await one(t, raw)
    }
    private static let thenRemind = Rx(#"^(.+?)(?:,? and|[,.;])? (?:also )?((?:please )?(?:remind me|follow up) .+)$"#)
    private static let thenMore = Rx("^(.+?),? and (?:then |also )?(?:i )?((?:about )?" + SpokenForms.amountPattern + #" (?:on|for) .+|(?:spent|paid|called|met|emailed|spoke|talked|texted|messaged|decided) .+)$"#)
    private static let startsWithAmount = Rx("^(?:about )?(?:₹|\\$|€|£|rs\\.?|inr|usd|eur|gbp)?\\s*\\d")
    private static func plainStatement(_ s: Spoken) -> Bool {
        switch s { case .expense, .interaction, .decision: return true; default: return false }
    }

    // MARK: one request

    private var suite: SuiteRouter? { runtime.routers.lazy.compactMap { $0 as? SuiteRouter }.first.flatMap { $0.healthRouting ? $0 : nil } }
    private func handOver(_ raw: String, _ suite: SuiteRouter) async -> [String] {
        let r = await suite.propose(raw); handedOver = true; return r.lines
    }

    private func one(_ t: String, _ raw: String) async throws -> [String]? {
        guard let p = forms.parse(t) else { return nil }
        return try await one(p, t, raw)
    }
    private func one(_ p: (what: Spoken, day: Date?), _ t: String, _ raw: String) async throws -> [String]? {
        // A day that was said is stored and read back, or asked for. Never today without a word.
        var day = p.day
        switch p.what {
        case .expense(let a, _, _): switch forms.spentOn(t, amount: a) { case .none: break; case .on(let d): day = day ?? d; case .unclear: return [SpokenForms.whichOneDay] }
        case .interaction, .theyCalled: if forms.vagueDay(t) || forms.vagueDay(forms.splitDay(t, wide: true).text) { return [SpokenForms.whichOneDay] }
        case .decision, .applied: if forms.vagueDay(t, wide: false) { return [SpokenForms.whichOneDay] }
        default: break
        }
        let at = day ?? now
        func change(_ op: LogChange.Op) -> LogChange { LogChange(op: op, at: at, words: raw) }
        switch p.what {
        case .ask: return try await facts(raw)?.lines
        case .note(let n):
            // "Put down book the hall for Tuesday at eleven": with a time to come it may be something to do. The model says which.
            if Self.plainOnly, Self.putDown.matches(t), let w = resolver.extract(from: n).whenText, let d = resolver.resolve(w, now: now), d.explicitTime, d.date > now { return nil }
            // "log gym 45 minutes", "note that I walked home": health is kept in Vitalis only.
            if let health = isHealth(guessed: LogIntent.propose("log " + n, today: today, classifier: classifier), n), health, t.lowercased().hasPrefix("log ") || Self.sports.matches(n), let suite { return await handOver(raw, suite) }
            let text = await spelledOut(n)
            // Not asked for as a note: a remark the model took for one, or hours of work, which have no place here.
            if askFirst || Self.hours.matches(t) { return propose(change(.note(text))) }
            return try await perform(change(.note(text)))
        case .expense(let a, let c, let w):
            // "200 on lunch and 2 crore on the office": one part saved, with the other as its name, would be a wrong record.
            if SpokenForms.holdsUnread(w) { throw Trouble.say(JournalRouter.unreadAmount) }
            var lines = try await perform(change(.expense(amount: a, currency: c, what: w)))
            if let extra = await alsoDone(w, verbs: ["pay", "buy", "book", "order", "renew"]) { lines.append(extra) }
            return lines
        case .decision(let d, let c): return try await perform(change(.decision(d, confidence: c)))
        case .resolve: return try await perform(change(.resolveDecision(t)))
        case .interaction(let kind, let who, let about, let sure): return try await interaction(kind, who, about, sure: sure, change)
        case .theyCalled(let kind, let who, let about):
            guard let c = try people(who, change: { change(.interaction(kind: kind, with: $0, about: about)) }).first else { return nil }
            return try await perform(change(.interaction(kind: kind, with: c, about: about)))
        case .addContact(let n, let o, let r): return try await perform(change(.contact(name: n, org: o, role: r)))
        case .addDeal(let title, let org, _): return try await perform(change(.deal(title: title, org: org)))
        case .stage(let q, let stage, let sure):
            let found = try deals(q)
            guard !found.isEmpty else {
                if sure, !t.lowercased().hasSuffix(" one"), !t.hasSuffix(" 1"), try await matchingTasks(q).isEmpty { throw Trouble.say("I do not know a deal called \(q). Say: add deal \(q).") }
                return nil
            }
            // "Move Acme to one" is how "to won" is often heard; with a reminder about Acme it may be a time.
            if t.lowercased().hasSuffix(" one") || t.hasSuffix(" 1"), try await !matchingTasks(q).isEmpty { return nil }
            return try await settle(try pick(found.map { ($0.title, change(.stage(id: $0.id, title: $0.title, stage))) }))
        case .followUp(let who, let about, let when):
            guard let c = try people(who, change: { try self.followUp($0, about, when, raw) }).first else { return nil }
            return try await settle(try followUp(c, about, when, raw))
        case .moveFollowUp(let who, let when): return try await moveFollowUp(who, when, raw)
        case .applied(let p):
            guard let name = try program(p, sure: false) else { return nil }
            return try await perform(change(.application(name, status: .submitted, deadline: nil)))
        case .appStatus(let q, let s):
            guard let name = try program(q, sure: false), try applications(q).count == 1 else { throw Trouble.say("I do not track an application called \(q).") }
            return try await perform(change(.application(name, status: s, deadline: nil)))
        case .track(let p, let due):
            let d = try due.map { try date($0, kind: .by) }
            return try await perform(change(.application(p, status: nil, deadline: d)))
        case .deadline(let p, let when):
            guard let d = resolver.resolve(when, now: now, kind: .by)?.date else { return nil }
            if try applications(p).isEmpty {
                guard p.contains(where: \.isUppercase) || Rx(#"\b(?:grant|program(?:me)?|fellowship|application)\b"#).matches(p), p.split(separator: " ").count <= 5 else { return nil }
                return propose(change(.application(p, status: nil, deadline: d)))
            }
            return try await perform(change(.application(try program(p, sure: true)!, status: nil, deadline: d)))
        case .person(let who, let field, let value, let sure):
            if let c = try people(who, orgs: false, change: { change(.person($0, field, value)) }).first {
                if !sure, field == .org, value.first?.isUppercase != true { return nil }
                // "Priya moved to Pune" may be a city, so this is read back.
                if !sure, field == .org, Self.movedTo.matches(t) { return confirm(change(.person(c, field, value))) }
                return try await settle(change(.person(c, field, value)))
            }
            guard sure else { return nil }
            if field == .name, let task = try await matchingTasks(who).only { return await amend(task, title: value) }
            if who.first?.isUppercase == true { throw Trouble.say("I do not know \(who) yet.") }
            return nil
        case .remove(let kind, let about):
            let found = try stored(kind, about, anyForm: true)
            guard !found.isEmpty else {
                if let about, try await !matchingTasks(about).isEmpty { return nil }
                throw Trouble.say(about.map { "I have no \(kind.rawValue) about \"\($0)\"." } ?? "There is no \(kind.rawValue) to delete.")
            }
            return confirm(try pick(found.map { ($0.label, change(.delete(kind, id: $0.id, label: $0.label))) }))
        case .amend(let kind, let about, let to):
            let found = try stored(kind, about)
            guard !found.isEmpty else { throw Trouble.say(about.map { "I have no \(kind.rawValue) about \"\($0)\"." } ?? "There is no \(kind.rawValue) to change.") }
            let c = try pick(try found.map { x in var c = change(try edit(kind, x.id, to)); c.was = x.label; return (x.label, c) })
            // What is written over is gone from sight. Words that only happen to stand in it somewhere do not name it.
            let what = kind == .expense ? c.was?.components(separatedBy: " on ").dropFirst().joined(separator: " on ") : c.was
            if askFirst || about.map({ a in what.map { !Self.names(a, $0) } ?? false }) ?? false { return confirm(c) }
            return try await perform(c)
        }
    }

    /// "The yearly plan" names "Acme asked for the price of a yearly plan": side by side in it, or most of what it says.
    private static func names(_ about: String, _ label: String) -> Bool {
        let a = TaskMatcher.tokens(about), l = TaskMatcher.tokens(label)
        guard !a.isEmpty, a.count <= l.count else { return false }
        return Set(a).count * 2 >= Set(l).count || a.count > 1 && (0...(l.count - a.count)).contains { Array(l[$0..<($0 + a.count)]) == a }
    }
    private static let hours = Rx(#"^(?:log|record|track)(?: down)? (?:about |around |another )?(?:\d+(?:\.\d+)?|an?|half an?|(?:one|two|three|four|five|six|seven|eight|nine|ten|fifteen|twenty|thirty|forty|fifty|sixty|ninety)(?:[ -]five)?)(?: and a (?:half|quarter))? (?:solid |full |good |more )?(?:hours?|hrs?|minutes?|mins?)\b"#)
    private static let putDown = Rx(#"^(?:put|write|jot|note) down (?!that\b|this\b)"#)
    static let movedTo = Rx(#" (?:moved to|joined|has joined|switched to|has moved to|is moving to|is joining) "#)

    private func edit(_ kind: StoredKind, _ id: String, _ to: String) throws -> LogChange.Op {
        switch kind {
        case .note: return .editNote(id: id, to)
        case .expense:
            if let (a, c) = SpokenForms.amount(in: to) { return .editExpense(id: id, amount: a, currency: c.isEmpty ? nil : c, what: nil) }
            if SpokenForms.holdsUnread(to) { throw Trouble.say(JournalRouter.unreadAmount) }
            return .editExpense(id: id, amount: nil, currency: nil, what: to)
        case .decision:
            if let c = Self.percent(to) { return .editDecision(id: id, text: nil, confidence: c) }
            return .editDecision(id: id, text: to, confidence: nil)
        default: throw Trouble.say("I cannot change that one. Nothing was changed.")
        }
    }
    static func percent(_ t: String) -> Int? { Rx(#"^(?:about |around |i(?:'m| am) )*(\d{1,3})\s*%(?: (?:sure|confident|certain))?$"#).groups(SpokenForms.digits(t).replacingOccurrences(of: " percent", with: "%"))?[1].flatMap { Int($0) } }

    private static let nameLike = Rx(#"^\p{L}[\p{L}'.-]*(?: \p{L}[\p{L}'.-]*){0,2}$"#)
    private static let notNames: Set<String> = ["mom", "mum", "dad", "mama", "papa", "the", "my", "a", "an", "off", "it", "him", "her", "them", "everyone", "everybody", "someone", "customer", "support", "back", "up",
        "investor", "investors", "client", "clients", "team", "boss", "doctor", "lawyer", "accountant", "landlord", "vendor", "candidate", "friends", "colleagues", "bank", "wife", "husband", "girlfriend", "boyfriend", "partner"]

    private func interaction(_ kind: String, _ who: String, _ about: String, sure: Bool, _ change: (LogChange.Op) -> LogChange) async throws -> [String]? {
        func make(_ p: PersonRef, _ a: String) -> LogChange { change(.interaction(kind: kind, with: p, about: a)) }
        var who = who, about = about
        var found = try people(who, change: { make($0, about) })
        if found.isEmpty, let g = Rx(#"^(.+?) (twice|again|back)$"#).groups(who), let head = g[1], let rest = g[2] {
            found = try people(head, change: { make($0, about) })
            if !found.isEmpty { about = [rest, about].filter { !$0.isEmpty }.joined(separator: ", ") }
        }
        if found.isEmpty, ["email", "chat"].contains(kind), let g = Rx(#"^(.+?) ((?:the|an?|my|our|some) .+)$"#).groups(who), let head = g[1], let rest = g[2], try await matchingTasks(who).isEmpty {
            // "emailed Priya the contract". Not for calls: "I called Priya the best" is no call.
            found = try people(head, change: { make($0, about) })
            if !found.isEmpty { about = [rest, about].filter { !$0.isEmpty }.joined(separator: ", ") }
        }
        if found.isEmpty, let r = who.range(of: " and ", options: .caseInsensitive) {
            // "called Priya and Rahul", or "called Priya and sent her the deck"
            let head = String(who[..<r.lowerBound]), rest = String(who[r.upperBound...])
            let first = try people(head, change: { make($0, about) })
            if let a = first.first {
                if let b = try people(rest, change: { make($0, about) }).first { found = [a, b] } else { found = [a]; about = [rest, about].filter { !$0.isEmpty }.joined(separator: ", ") }
            }
        }
        if found.isEmpty, let m = Rx(#"^(.+?) (?:from|at|of|for|on|to|in|over) (.+)$"#).groups(who), let head = m[1], let rest = m[2] {
            // "met Priya for coffee"
            found = try people(head, change: { make($0, about) })
            if !found.isEmpty { about = [String(who.dropFirst(head.count + 1)), about].filter { !$0.isEmpty }.joined(separator: ", ") } else if sure || Self.nameLike.matches(head) { who = head; _ = rest }
        }
        if !found.isEmpty {
            var lines: [String] = [], merged: Undo?
            for p in found {
                lines += try await perform(make(p, about))
                if var u = undo { if let m = merged { u.crm = m.crm + u.crm; u.what = "Both are gone." }; undo = u; merged = u }
            }
            if found.count == 1, let extra = await alsoDone(found[0].name.split(separator: " ")[0].description, verbs: ["call", "phone", "ring", "email", "meet", "message", "text", "ping", "speak", "talk"]) { lines.append(extra) }
            return lines
        }
        if try await !matchingTasks(who).isEmpty { return nil }        // "I called the plumber" ticks off a reminder
        let named = Self.nameLike.matches(who) && !who.lowercased().split(separator: " ").contains { Self.notNames.contains(String($0)) }
        guard named, sure || who.split(separator: " ").allSatisfy({ $0.first?.isUppercase == true }) else {
            return sure ? propose(change(.note(([kind + " with " + who, about].filter { !$0.isEmpty }).joined(separator: " about ")))) : nil
        }
        return propose(change(.newPerson(kind: kind, name: who, about: about)))
    }

    /// One open reminder that this probably settles: ask, never assume.
    private func alsoDone(_ words: String, verbs: Set<String>) async -> String? {
        let want = Set(TaskMatcher.tokens(words))
        let open = ((try? await runtime.store.openTasks()) ?? []).filter { t in
            guard let v = t.title.lowercased().split(separator: " ").first, verbs.contains(String(v)) else { return false }
            return !want.isEmpty && !want.isDisjoint(with: TaskMatcher.tokens(t.title))
        }
        guard question == nil, let t = open.only else { return nil }
        return confirm(LogChange(op: .completeTask(t.id, title: t.title), at: now, words: words))[0]
    }
    private func matchingTasks(_ q: String) async throws -> [TaskItem] {
        switch TaskMatcher.decide(TaskMatcher.rank(query: q, tasks: try await runtime.store.openTasks()), confidence: 1) {
        case .none: return []
        case .unique(let t, _): return [t]
        case .ambiguous(let c): return c.count == 1 ? c + c : c
        }
    }

    private func followUp(_ p: PersonRef, _ about: String, _ when: String?, _ raw: String) throws -> LogChange {
        let text = when ?? "tomorrow at 9am"
        let d = try date(text)
        return LogChange(op: .followUp(p, about: about, due: d, dueText: text), at: now, words: raw)
    }
    private func moveFollowUp(_ who: String, _ when: String, _ raw: String) async throws -> [String]? {
        let open = Dictionary(try await runtime.store.openTasks().map { ($0.id.uuidString, $0) }, uniquingKeysWith: { a, _ in a })
        var options: [(String, LogChange)] = []
        for p in try people(who, ask: false, change: { _ in throw Trouble.say("") }) {
            guard let c = try crm().store.contacts().first(where: { $0.id == p.id }) else { continue }
            for f in try crm().store.followUps(of: c) {
                guard let t = open[f.taskID], let d = NewTime.resolve(when, old: t.due, now: now, resolver: resolver) else { continue }
                options.append((t.title, LogChange(op: .moveFollowUp(task: t.id, p, due: d, dueText: when), at: now, words: raw)))
            }
        }
        return options.isEmpty ? nil : try await perform(try pick(options))
    }
    private func date(_ s: String, kind: DeadlineKind? = nil) throws -> Date {
        guard let d = resolver.resolve(s, now: now, kind: kind ?? resolver.extract(from: s).kind)?.date else { throw Trouble.say("I could not read the date \"\(s)\". Nothing was saved.") }
        return d
    }

    // MARK: looking things up. Whole words only: "Ann" is not "Joanna".

    private static func tokens(_ s: String, dropping: Set<String> = ["the", "my", "our", "mr", "ms", "mrs", "dr", "ji", "sir", "from", "at"]) -> [String] {
        s.lowercased().replacingOccurrences(of: "'s\\b", with: "", options: .regularExpression).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !dropping.contains($0) }
    }
    private static let pronouns: Set<String> = ["him", "her", "them"]

    /// Contacts a spoken name can mean. Several with equal right: asks which.
    private func people(_ q: String, orgs: Bool = true, ask: Bool = true, change: (PersonRef) throws -> LogChange) throws -> [PersonRef] {
        guard fileExists("crm.sqlite") else { return [] }
        let want = Self.tokens(q)
        guard !want.isEmpty else { return [] }
        let all = try crm().store.contacts()
        if want.count == 1, Self.pronouns.contains(want[0]) {
            guard let l = lastPerson, now.timeIntervalSince(l.at) <= Self.window, all.contains(where: { $0.id == l.ref.id }) else { return [] }
            return [l.ref]
        }
        func ref(_ c: Contact) -> PersonRef { PersonRef(id: c.id, name: c.name) }
        var found = all.filter { Self.tokens($0.name) == want }
        if found.isEmpty { found = all.filter { Set(want).isSubset(of: Self.tokens($0.name)) } }
        if found.isEmpty { found = all.filter { c in let n = Set(Self.tokens(c.name)); return !n.isDisjoint(with: want) && Set(want).isSubset(of: n.union(Self.tokens(c.orgName ?? ""))) } }
        if found.isEmpty, orgs { found = all.filter { $0.orgName.map { Self.tokens($0) == want } ?? false } }
        if found.count > 1, ask { throw Trouble.which(try found.prefix(4).map { c in (c.name + (c.role.isEmpty ? "" : ", \(c.role)") + (c.orgName.map { " at \($0)" } ?? ""), try change(ref(c))) }) }
        return found.map(ref)
    }
    private func deals(_ q: String) throws -> [Deal] {
        guard fileExists("crm.sqlite") else { return [] }
        let want = Self.tokens(q, dropping: ["the", "my", "our", "deal", "opportunity", "account", "lead", "to", "with"])
        guard !want.isEmpty else { return [] }
        let hits = try crm().store.deals().filter { d in
            Set(want).isSubset(of: Self.tokens(d.title, dropping: []) ) || Self.tokens(d.orgName ?? "", dropping: []) == want
        }
        let exact = hits.filter { Self.tokens($0.title, dropping: []) == want }, open = hits.filter(\.stage.isOpen)
        return exact.count == 1 ? exact : open.isEmpty ? hits : open
    }
    private func applications(_ q: String) throws -> [Application] {
        guard fileExists("crm.sqlite") else { return [] }
        let want = Self.tokens(q, dropping: ["the", "my", "our", "application", "to", "for"])
        guard !want.isEmpty else { return [] }
        let all = try crm().store.applications()
        let exact = all.filter { Self.tokens($0.program, dropping: ["the"]) == want }
        return exact.isEmpty ? all.filter { Set(want).isSubset(of: Self.tokens($0.program, dropping: [])) } : exact
    }
    private func program(_ q: String, sure: Bool) throws -> String? {
        let found = try applications(q)
        if found.count > 1 { throw Trouble.say("Which one: " + found.prefix(4).map(\.program).joined(separator: ", or ") + "? Say it again with the full name.") }
        if let a = found.first { return a.program }
        // "I applied for a refund" is not a program.
        if q.range(of: #"^(?:an? |some |leave\b|visa\b|(?:be|become|join|work|get|have) )"#, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        return q
    }
    private func stored(_ kind: StoredKind, _ about: String?, anyForm: Bool = false) throws -> [(id: String, label: String)] {
        guard fileExists([.note, .expense, .decision].contains(kind) ? "journal.sqlite" : "crm.sqlite") else { return [] }
        let all: [(id: String, label: String)]
        switch kind {
        case .note: all = try journal().store.notes(limit: 200).map { ($0.id, $0.text) }
        case .expense: all = try journal().store.expenses().map { ($0.id, "\(JournalRouter.moneyText($0.amount, $0.currency)) on \($0.what)") }
        case .decision: all = try journal().store.decisions().map { ($0.id, $0.text) }
        case .interaction: all = try crm().store.interactions().map { ($0.id, "\($0.kind) with \($0.contactName)" + ($0.text.isEmpty ? "" : " about \($0.text)")) }
        case .contact: all = try about.map { a in try people(a, orgs: false, ask: false, change: { _ in throw Trouble.say("") }).map { ($0.id, $0.name) } } ?? []
        case .deal: all = try about.map { try deals($0).map { ($0.id, $0.title) } } ?? crm().store.deals().map { ($0.id, $0.title) }
        case .application: all = try about.map { try applications($0).map { ($0.id, $0.program) } } ?? []
        }
        // The one entered last, which is not the one of the latest day: "400 for yesterday" and then "sorry, 450".
        if about == nil, kind == .expense, let id = try journal().store.database.query("SELECT id FROM expenses ORDER BY rowid DESC LIMIT 1", [], { $0.string(0) ?? "" }).first, let x = all.first(where: { $0.id == id }) { return [x] }
        guard let about else { return Array(all.prefix(1)) }
        if [.contact, .deal, .application].contains(kind) { return all }
        let want = Set(TaskMatcher.tokens(about))
        guard !want.isEmpty else { return [] }
        if !anyForm { return all.filter { want.isSubset(of: TaskMatcher.tokens($0.label)) } }
        let words = Self.forms(about)
        return all.filter { let have = Self.forms($0.label); return words.allSatisfy { w in have.contains { !$0.isDisjoint(with: w) } } }
    }
    /// The words that carry a line, each with what it may be the plural of: "agencies" is also "agency", and "prices" "price", but "rats" is no "rate".
    /// Only for a deletion, which is read back and needs its yes; a change is written at once.
    private static func forms(_ s: String) -> [Set<String>] {
        s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init).compactMap { w in
            let t = TaskMatcher.tokens(w)
            guard !t.isEmpty else { return nil }
            var all = Set(t + [w])
            if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss") { all.insert(String(w.dropLast())) }
            if w.count > 4, w.hasSuffix("ies") { all.insert(w.dropLast(3) + "y") }
            return all
        }
    }
    private func pick(_ options: [(name: String, change: LogChange)]) throws -> LogChange {
        if options.count > 1 { throw Trouble.which(Array(options.prefix(4))) }
        return options[0].change
    }

    private static let pronoun = Rx(#"(?<=[a-z] )(?:it|this one|that one)(?=$| (?:by|on|before|after|for|with|today|tomorrow|tonight|next|this|now)\b)"#), ownVerb = Rx(#"^(?:call|phone|email|send|finish|review|file|pay|book|buy|write|prepare|fix|submit|sign|order|renew|check|read|draft|update|clean|plan) (?=\S)"#)
    /// "Kabir is reviewing it" says nothing next week. A note that points at the reminder just talked about names it.
    private func spelledOut(_ n: String) async -> String {
        guard Self.pronoun.matches(n), let t = await runtime.justPointed() else { return n }
        let thing = Self.ownVerb.matches(t.title) ? Self.ownVerb.removing(from: t.title) : "\"\(t.title)\""
        return Self.pronoun.removing(from: n, with: NSRegularExpression.escapedTemplate(for: thing))
    }

    // MARK: guesses

    /// How Jarvis' own replies begin. Heard back through the microphone, they are nothing to log.
    private static let ownWords = Rx(#"^(?:logged|noted|added|undone|changed|deleted|done|decision recorded|follow-?up with|passed to|snoozed|let me|which one|shall i|here is your|good (?:morning|afternoon|evening)|your top)\b"#)
    private static let sports = Rx(#"\b(?:ran|run|running|walk\w*|jog\w*|cycl\w*|swam|swim\w*|hik\w*|yoga|workout|gym|exercis\w*)\b"#)
    private static let notSport = Rx(#"\b(?:ran|run|walked|walk) (?:the|a|an|out|into|through|over|some|my|our|his|her|their|us|me|him|them|by|numbers|tests?|payroll|ads?)\b(?! (?:mile|marathon|half marathon|lap|park))"#)
    private static let company = Rx(#"\b(?:investor|client|customer|vc|founder|team|colleague|partner(?:s)? from|candidate|vendor|angel)s?\b"#)

    private var today: LocalDate {
        let c = resolver.calendar.dateComponents([.year, .month, .day], from: now)
        return LocalDate(c.year ?? 2000, c.month ?? 1, c.day ?? 1)
    }
    /// The shared rules' guess, without "ran the numbers" and "lunch with the investor". nil = no guess.
    private func isHealth(guessed: LogProposalResult, _ t: String) -> Bool? {
        guard case .proposal(let p) = guessed else { return nil }
        return (p.tool.hasPrefix("vitalis.") || p.args["kind"]?.string == "gym") && !Self.notSport.matches(t) && !(Self.company.matches(t) && !Self.sports.matches(t))
    }

    /// Sentences that sound like something to log but name nothing the rules know. Never stored without a yes.
    private func guess(_ t: String, raw: String) async throws -> RoutedReply? {
        let known: Set<IntentOp> = [.complete, .chat]
        let ops = FallbackParser(resolver: resolver).parse(raw, now: now).map(\.op)
        guard ops.allSatisfy(known.contains), !Pipeline.asksToRemove(raw), Correction.parse(t) == nil, !Self.ownWords.matches(t) else { return nil }
        // A digest or an answer read aloud is long; what somebody logs is short.
        guard t.split(separator: " ").count <= 25 else { return nil }
        let guessed = LogIntent.propose(t, today: today, classifier: classifier)
        guard case .proposal(let p) = guessed else { return nil }
        guard try await matchingTasks(t).isEmpty, p.tool != "momentum.add_task" else { return nil }
        // "I keep moving our dinner" is about the two of them: nothing to log, in Vitalis or here.
        if MemoryPolicy.holdsSecret(raw) || Sensitivity.category(of: raw, default: "general") == "relationship" { return nil }
        if isHealth(guessed: guessed, t) == true { return await HealthSpeech.staysOut(raw) ? nil : await suite?.propose(raw) }
        // "I ran the numbers on pricing": it only sounds like sport, and a remark is no note.
        if p.tool.hasPrefix("vitalis.") || p.args["kind"]?.string == "gym", Self.notSport.matches(t) { return nil }
        let body = SpokenForms.down.removing(from: p.args["text"]?.string ?? p.args["summary"]?.string ?? t)
        return RoutedReply(lines: propose(LogChange(op: .note(body), at: now, words: raw)))
    }

    /// Reads a change back and waits. By voice in the app it goes through the approval card and its spoken yes; at other doors it is a plain question.
    private func propose(_ c: LogChange) -> [String] {
        guard let turn = LogTurn.current else { return confirm(c) }
        let id = UUID().uuidString, preview = c.preview(dayText)
        waiting = waiting.filter { $0.value.until > now }
        waiting[id] = Waiting(change: c, until: now.addingTimeInterval(Self.window))
        turn.proposal = .init(id: id, change: c, preview: preview)
        focus = Focus(change: c, undo: Undo(at: now), at: now, proposal: id)
        return [Self.readBack]
    }
    private func confirm(_ c: LogChange) -> [String] {
        // By voice a deletion counts only after the read-back, like a guess.
        if LogTurn.current != nil { switch c.op { case .delete, .deleteTask: return propose(c); default: break } }
        let line = c.preview(dayText) + "?"
        question = Question(kind: .confirm(c), line: line, until: now.addingTimeInterval(60))
        if case .completeTask = c.op {} else { focus = Focus(change: c, undo: Undo(at: now), at: now, proposal: "") }
        return [line]
    }

    /// nil = not an answer; the sentence is a new request.
    private func answer(_ q: Question, _ t: String) async throws -> [String]? {
        let op = FallbackParser(resolver: resolver).parse(t, now: now).first?.op
        switch q.kind {
        case .takeBack:
            if op == .confirm { return try await undoLast(mine: false) ?? [Self.nothingToUndo] }
            return op == .deny ? ["All right. It stays."] : nil
        case .confirm(let c):
            if op == .confirm { return try await perform(c) }
            guard op == .deny else { return nil }
            if case .completeTask = c.op { return ["All right, it stays open."] }
            focus = nil
            return ["All right. Nothing was changed."]
        case .choose(let options):
            if op == .deny { return ["All right. Nothing was changed."] }
            if op == .confirm { question = Question(kind: q.kind, line: q.line, until: now.addingTimeInterval(60)); return [q.line] }
            guard let i = Self.choice(t, options.map(\.name)) else { return nil }
            if case .delete = options[i].change.op { return confirm(options[i].change) }      // choosing is not confirming
            return try await perform(options[i].change)
        }
    }
    static func choice(_ t: String, _ names: [String]) -> Int? {
        let ordinals = ["first": 0, "1": 0, "one": 0, "1st": 0, "second": 1, "2": 1, "two": 1, "2nd": 1, "third": 2, "3": 2, "three": 2, "3rd": 2, "fourth": 3, "4": 3, "last": names.count - 1]
        if let g = Rx(#"^(?:the )?(\w+)(?: one)?$"#).groups(t.lowercased()), let w = g[1], let i = ordinals[w], names.indices.contains(i) { return i }
        guard !Rx(#"\b(?:not|no|neither|except|other)\b"#).matches(t) else { return nil }
        let want = Set(tokens(t, dropping: ["the", "one", "at", "from", "i", "meant", "mean", "it", "is", "with"]))
        let hits = names.indices.filter { !want.isEmpty && want.isSubset(of: tokens(names[$0], dropping: [])) }
        return hits.only
    }

    private static let restoreRx = Rx(#"^(?:restored?|undelete|on delete|recover|bring back) (.+?)(?: (?:from|out of) (?:the |my )?(?:trash|bin))?$"#)
    /// "restore the note about parking", up to 30 days later. nil: not something kept here (a reminder, perhaps).
    private func restore(_ q: String, _ raw: String) async throws -> RoutedReply? {
        let want = Set(Self.tokens(q, dropping: ["the", "my", "our", "a", "last", "latest", "about", "with", "to", "of", "on", "for", "please", "deleted"]))
        guard !want.isEmpty else { return nil }
        func trashed(_ file: String, _ db: () throws -> Database) throws -> [(name: String, change: LogChange)] {
            guard fileExists(file) else { return [] }
            let db = try db(); try RowTrash.purge(db, now: now)
            // "the call with Priya" is a logged call; "call Priya" may be a reminder.
            let names = file == "crm.sqlite" && q.contains(" with ") ? Dictionary(try crm().store.contacts().map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }) : [:]
            return try RowTrash.items(db).filter { want.isSubset(of: Set(Self.tokens($0.words + " " + $0.source.dropLast() + ($0.source == "interactions" ? " log " + ($0.contact.flatMap { names[$0] } ?? "") : ""), dropping: []))) }
                .map { ($0.words, LogChange(op: .restore(file: file, id: $0.id, label: $0.words), at: now, words: raw)) }
        }
        let hits = try trashed("journal.sqlite") { try journal().store.database } + trashed("crm.sqlite") { try crm().store.db }
        guard let first = hits.first else { return nil }
        // "the last note" and the same words deleted twice: the newest.
        let kindOnly = want.isSubset(of: ["note", "expense", "decision", "interaction", "contact", "deal", "application"])
        let change = kindOnly || Set(hits.map(\.name)).count == 1 ? first.change : try pick(hits)
        return RoutedReply(lines: try await perform(change))
    }

    /// Something in the app was approved with the card or a spoken yes.
    func approve(_ id: String, digest: String) async throws -> String {
        await gate.take()
        let w = waiting.removeValue(forKey: id)
        var result: Result<String, Error> = .failure(LocalBackend.Failure.nothingToApprove)
        if let w, w.until > now {
            if w.change.digest != digest { result = .failure(LocalBackend.Failure.changedSinceAsked) }
            else {
                do { result = .success(try await perform(w.change).joined(separator: " ")) } catch { result = .failure(error) }
                await runtime.pipeline.dropQuestion()
                lastLines = runtime.replyHistory().last?.reply.answerLines ?? []      // the next turn follows this one
            }
        }
        await gate.give()
        return try result.get()
    }
    func reject(_ id: String) async -> Bool {
        await gate.take()
        let had = waiting.removeValue(forKey: id).map { $0.until > now } ?? false
        if focus?.proposal == id, correcting != id { focus = nil }
        correcting = nil
        await gate.give()
        return had
    }
    /// The approval that `text` corrects ("no, I meant Rahul"), so the desk can withdraw it before the corrected one is read back.
    func proposal(correctedBy text: String) async -> String? {
        await gate.take()
        var id: String?
        if let p = focus?.proposal, waiting[p] != nil, let c = Correction.parse(SpokenForms.plain(text).text), c != .finished { id = p }
        correcting = id
        await gate.give()
        return id
    }

    // MARK: one step of a plan (`PlanHands`)

    /// Every change this router made, so a plan knows whether its undo is still the newest.
    var changes: Int { changeLock.withLock { changeCount } }
    private func changed() { changeLock.withLock { changeCount += 1 } }

    // MARK: for the brain (`BrainRouter`)

    /// Set while only whole sentences the rules are sure of count: a guess is the model's business then.
    @TaskLocal static var plainOnly = false
    private var given: Spoken?, askFirst = false
    /// A request the model read and code checked, done like one the rules read. `askFirst`: a change is read back before it happens.
    func understood(_ s: Spoken, words: String, askFirst ask: Bool) async -> RoutedReply? {
        await gate.take()
        question = nil; given = s; askFirst = ask
        var r = await turn(words)
        given = nil; askFirst = false
        if question != nil { r?.asksBack = true }
        if let r { lastLines = r.lines; await runtime.pipeline.dropQuestion() }
        await gate.give()
        return r
    }
    /// The answer to "which one" that was already given, to a question of the model. nil: it names none of them, and the question stays.
    func chosen(by raw: String) async -> RoutedReply? {
        await gate.take()
        var out: RoutedReply?
        if let q = question, case .choose(let options) = q.kind, Self.choice(SpokenForms.plain(raw).text, options.map(\.name)) != nil, let l = try? await answer(q, SpokenForms.plain(raw).text), !l.isEmpty {
            if question?.line == q.line { question = nil }
            out = RoutedReply(lines: l); lastLines = l
        }
        await gate.give()
        return out
    }
    private func settle(_ c: LogChange) async throws -> [String] { askFirst ? confirm(c) : try await perform(c) }

    /// What was spent, over the days and on the thing the user's sentence names; without days in it, over the last `days`.
    func spent(_ raw: String, days: Int) async -> String {
        await gate.take(); defer { Task { await gate.give() } }
        let zone = runtime.options.timeZone, ask = SpendingAsk.parse(raw, now: now, timeZone: zone) ?? .read(raw, now: now, timeZone: zone, days: days)
        guard fileExists("journal.sqlite") else { return "No spending is logged yet." }
        return (try? ask.answer(journal().store, now: now, timeZone: zone)) ?? "I could not read the expenses just now."
    }
    /// Notes, decisions and logged talks that hold all of these words, the oldest first. Nothing private: that is read out only where it was before.
    func written(holding want: Set<String>) async -> [String] {
        await gate.take()
        var all: [(at: Date, text: String)] = []
        if fileExists("journal.sqlite"), let s = try? journal().store {
            all += ((try? s.notes(limit: 500)) ?? []).map { ($0.at, $0.text) }
            all += ((try? s.decisions()) ?? []).map { ($0.at, "Decided: " + $0.text) }
        }
        if fileExists("crm.sqlite"), let s = try? crm().store {
            all += ((try? s.interactions()) ?? []).filter { !$0.text.isEmpty }.map { ($0.at, "\($0.kind) with \($0.contactName): \($0.text)") }
        }
        await gate.give()
        return all.filter { want.isSubset(of: TaskMatcher.tokens($0.text)) && !LocalBackend.holdsPrivate($0.text) }.sorted { $0.at < $1.at }.map(\.text)
    }
    /// Something was logged here, or read back for a yes, after this time and is not taken back.
    func wrote(since d: Date) async -> Bool {
        await gate.take()
        let newer = focus.map { $0.at > d } ?? false
        await gate.give()
        return newer
    }
    /// Notes with any of these words, the best first.
    func notes(with words: String) async -> [String] {
        await gate.take(); defer { Task { await gate.give() } }
        guard fileExists("journal.sqlite"), let all = try? journal().store.notes(limit: 500) else { return [] }
        // "My last note" names none: then the newest come first.
        let want = OwnerWords.stems(words).subtracting(["note", "last", "latest", "recent", "newest", "most"]), hits = all.map { ($0, want.intersection(OwnerWords.stems($0.text)).count) }
        return hits.filter { want.isEmpty || $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0).map { "\(dayText($0.at)): \($0.text)" }
    }
    /// Money, decisions, contacts, what was talked about and follow-ups that share a word with these, the closest first. For a question about what
    /// is stored: the user does not say in which list it is, and the model does not know.
    func everything(about words: String) async -> [String] {
        var all = await about(words)
        await gate.take(); defer { Task { await gate.give() } }
        let want = OwnerWords.stems(words)
        guard !want.isEmpty else { return all }
        var rows: [String] = []
        if fileExists("journal.sqlite"), let s = try? journal().store {
            rows += ((try? s.expenses(limit: 500)) ?? []).map { "Spent \(JournalRouter.moneyText($0.amount, $0.currency)) on \($0.what), \(dayText($0.at))" }
            rows += ((try? s.decisions()) ?? []).map { "Decision of \(dayText($0.at)): \($0.text)" }
        }
        if fileExists("crm.sqlite"), let s = try? crm().store {
            rows += ((try? s.interactions()) ?? []).map { "\($0.kind.prefix(1).uppercased() + $0.kind.dropFirst()) with \($0.contactName), \(dayText($0.at))" + ($0.text.isEmpty ? "" : ": \($0.text)") }
        }
        all += rows.map { ($0, want.intersection(OwnerWords.stems($0)).count) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(6).map(\.0)
        return all
    }
    /// Everything a web query is held against. nil when a store cannot be read: then nothing is searched.
    func storedWords() async -> StoredWords? {
        await gate.take(); defer { Task { await gate.give() } }
        do {
            var names: [String] = [], texts = try await runtime.store.allTasks().map(\.title) + (try await runtime.store.memories().map(\.text))
            if fileExists("crm.sqlite") { let s = try crm().store; names += try s.contacts().flatMap { [$0.name, $0.orgName ?? ""] } + (try s.deals().flatMap { [$0.title, $0.orgName ?? ""] }) }
            if fileExists("journal.sqlite") { let s = try journal().store; texts += try s.notes(limit: 5000).map(\.text) + (try s.expenses().map(\.what)) }
            if fileExists(RitualStore.fileName) { names += try RitualStore(dataDir: runtime.options.dataDir).people() }
            return StoredWords(names: names.filter { !$0.isEmpty }, texts: texts)
        } catch { return nil }
    }
    /// What is stored about a contact, a company or a deal.
    func about(_ name: String) async -> [String] {
        await gate.take(); defer { Task { await gate.give() } }
        guard fileExists("crm.sqlite"), let s = try? crm().store else { return [] }
        let want = Set(Self.tokens(name)); guard !want.isEmpty else { return [] }
        func fits(_ t: String?) -> Bool { t.map { !want.isDisjoint(with: Self.tokens($0)) } ?? false }
        // "Who does design" finds the designer.
        func does(_ role: String) -> Bool { Self.tokens(role).contains { r in r.count > 4 && want.contains { $0.count > 4 && $0.prefix(5) == r.prefix(5) } } }
        let people = ((try? s.contacts()) ?? []).filter { fits($0.name) || fits($0.orgName) || does($0.role) }.map { c in
            "Contact \(c.name)" + (c.role.isEmpty ? "" : ", \(c.role)") + (c.orgName.map { ", at \($0)" } ?? "") + (c.lastContacted.map { ", last contact \(dayText($0))" } ?? ", no contact logged") }
        return people + ((try? s.deals()) ?? []).filter { fits($0.title) || fits($0.orgName) }.map { "Deal \($0.title)" + ($0.orgName.map { " with \($0)" } ?? "") + ", stage \($0.stage.rawValue), since \(dayText($0.stageChangedAt))" }
    }

    func contacts() async -> [PlanPerson] {
        await gate.take()
        let all = fileExists("crm.sqlite") ? (try? crm().store.contacts()) ?? [] : []
        await gate.give()
        return all.map { PlanPerson(id: $0.id, name: $0.name, org: $0.orgName) }
    }
    /// The change is stored as if it had been asked for alone, but its undo belongs to the plan.
    func planned(_ op: LogChange.Op, at: Date? = nil, words: String) async -> StepResult {
        await gate.take()
        undo = nil; focus = nil; question = nil
        var result = StepResult(done: false, line: "I could not save \(Self.kind(of: op)), so nothing was changed there. Please try again.")
        do {
            let line = try await perform(LogChange(op: op, at: at ?? now, words: words)).joined(separator: " ")
            if let u = undo { result = StepResult(done: true, line: line) { [self] in await takeBackPlanned(u) } } else { result.line = line }
        } catch Trouble.say(let why) { result.line = why } catch { NSLog("A planned change failed: \(type(of: error))") }
        undo = nil; focus = nil
        await gate.give()
        return result
    }
    private static func kind(of op: LogChange.Op) -> String {
        switch op { case .note: return "the note"; case .expense: return "the expense"; case .followUp: return "the follow-up"; default: return "that" }
    }
    private func takeBackPlanned(_ u: Undo) async -> Bool {
        await gate.take()
        var ok = true
        do { try await takeBack(u) } catch { ok = false }
        await gate.give()
        return ok
    }

    // MARK: doing it

    private func fileExists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: (runtime.options.dataDir as NSString).appendingPathComponent(name)) }
    /// Opened at the first sentence that needs them.
    private func crm() throws -> (store: CrmStore, ledger: RowLedger) {
        if let b = crmBooks { return b }
        let s = try CrmStore(path: (runtime.options.dataDir as NSString).appendingPathComponent("crm.sqlite"))
        let b = (store: s, ledger: try RowLedger(s.db)); crmBooks = b; return b
    }
    private func journal() throws -> (store: JournalStore, ledger: RowLedger) {
        if let b = journalBooks { return b }
        let s = try JournalStore(path: (runtime.options.dataDir as NSString).appendingPathComponent("journal.sqlite"))
        let b = (store: s, ledger: try RowLedger(s.database)); journalBooks = b; return b
    }
    /// The number of the newest change in the reminder store, to tell which of two changes came last.
    private func seq() async -> Int64 { await newest()?.seq ?? 0 }
    private func newest() async -> EventRecord? { try? await runtime.store.changes(limit: 1).first }
    /// Once a day: what was deleted 30 days ago goes, also when nobody deletes or restores anything again.
    func emptyTrash() async {
        await gate.take()
        for (file, open) in [("crm.sqlite", { try self.crm().store.db }), ("journal.sqlite", { try self.journal().store.database })] as [(String, () throws -> Database)] where fileExists(file) {
            // Nothing old, nothing written: a file that changed looks like a newer change of the user, and "undo" would no longer reach the last one.
            guard let db = try? open(), (try? RowTrash.hasOld(db, now: now)) == true, (try? RowTrash.purge(db, now: now)) != nil else { continue }
            try? db.exec("PRAGMA wal_checkpoint(TRUNCATE);")
        }
        await gate.give()
    }

    private func dayText(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = runtime.options.timeZone; f.dateFormat = "EEEE d MMMM"; return f.string(from: d)
    }
    private func pastDay(_ d: Date) -> String {
        let days = resolver.calendar.dateComponents([.day], from: resolver.calendar.startOfDay(for: d), to: resolver.calendar.startOfDay(for: now)).day ?? 0
        return days <= 0 ? "" : days == 1 ? " yesterday" : " on \(dayText(d))"
    }

    /// Stores it, remembers how to take it back, and says what was stored.
    private func perform(_ c: LogChange) async throws -> [String] {
        let n = now, day = pastDay(c.at)
        var u = Undo(at: n), line = "", extra: [String] = []
        func f<T>(_ body: (CrmStore) throws -> T) throws -> T {
            let b = try crm(), (out, step) = try b.ledger.record { try body(b.store) }
            if let step { u.crm.append(step) }
            return out
        }
        func j<T>(_ body: (JournalStore) throws -> T) throws -> T {
            let b = try journal(), (out, step) = try b.ledger.record { try body(b.store) }
            if let step { u.journal.append(step) }
            return out
        }
        func contact(_ p: PersonRef) throws -> Contact {
            guard let c = try crm().store.contacts().first(where: { $0.id == p.id }) else { throw Trouble.say("\(p.name) is no longer in your contacts. Nothing was changed.") }
            return c
        }
        func log(_ s: CrmStore, _ kind: String, _ who: Contact, _ about: String) throws {
            try s.log(kind: kind, with: who, text: about, at: c.at)
            if let last = who.lastContacted, last > c.at { try s.setLastContacted(who, last) }
        }
        switch c.op {
        case .note(let t):
            // "The wifi password is on the fridge" says where it is, not what it is.
            if MemoryPolicy.statesSecret(t), MemoryPolicy.holdsSecret(t) { throw Trouble.say(MemoryPolicy.secretRefusal) }
            let x = try j { try $0.addNote(t, now: c.at) }; line = "Noted: \(x.text)."; u.what = "That note is gone."
        case .expense(let a, let cur, let w):
            _ = try j { try $0.addExpense(amount: a, currency: cur, what: w, now: c.at) }
            line = "Logged \(JournalRouter.moneyText(a, cur)) on \(w)\(day)."; u.what = "\(JournalRouter.moneyText(a, cur)) on \(w) is not logged any more."
        case .decision(let t, let conf):
            let d = try j { try $0.addDecision(t, confidence: conf, now: c.at) }
            line = "Decision recorded: \(d.text)" + (conf.map { ", \($0) percent sure." } ?? ". How sure are you, in percent?"); u.what = "That decision is gone."
        case .contact(let name, let org, let role):
            let same = try crm().store.contacts().filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            if let org, let old = same.first(where: { $0.orgID == nil }) {
                try f { try $0.update(contact: old, org: org, role: role.isEmpty ? nil : role, now: n) }; line = "\(old.name) is at \(org) now."
            } else {
                let x = try f { try $0.addContact(name: name, org: org, role: role, now: n) }
                line = u.crm.isEmpty ? "\(x.name) is already in your contacts." : "Added \(x.name)\(x.orgName.map { " at \($0)" } ?? "")\(role.isEmpty ? "" : ", \(role),") to your contacts."
                lastPerson = (PersonRef(id: x.id, name: x.name), n)
            }
            u.what = "\(name) is as before."
        case .interaction(let kind, let p, let about):
            let who = try contact(p)
            try f { try log($0, kind, who, about) }
            lastPerson = (p, n); line = "Logged: \(kind) with \(who.name)\(about.isEmpty ? "" : " about \(about)")\(day)."; u.what = "The \(kind) with \(who.name) is not logged any more."
        case .newPerson(let kind, let name, let about):
            let who = try f { s in let x = try s.addContact(name: name, now: n); try log(s, kind, x, about); return x }
            lastPerson = (PersonRef(id: who.id, name: who.name), n)
            line = "Added \(who.name), and logged the \(kind)\(about.isEmpty ? "" : " about \(about)")\(day)."; u.what = "\(who.name) and the \(kind) are gone."
        case .deal(let title, let org):
            if let d = try crm().store.deals(openOnly: true).first(where: { d in d.title.caseInsensitiveCompare(title) == .orderedSame && (org == nil || d.orgName?.caseInsensitiveCompare(org!) == .orderedSame) }) { line = "\(d.title) is already in the pipeline, at \(d.stage.rawValue)." }
            else { let d = try f { try $0.addDeal(title: title, org: org, now: n) }; line = "Deal \(d.title) opened at the lead stage."; u.what = "The deal \(d.title) is gone." }
        case .stage(let id, let title, let stage):
            guard let d = try crm().store.deals().first(where: { $0.id == id }) else { throw Trouble.say("The deal \(title) is gone. Nothing was changed.") }
            if d.stage == stage { line = "\(title) is already at \(stage.rawValue)." }
            else { try f { try $0.move(deal: d, to: stage, now: n) }; line = stage == .won ? "\(title) is won. Well done." : "\(title) moved from \(d.stage.rawValue) to \(stage.rawValue)."; u.what = "\(title) is back at \(d.stage.rawValue)." }
        case .application(let p, let status, let due):
            let a = try f { try $0.application(program: p, status: status, deadline: due, now: n) }
            line = "\(a.program): \(a.status.rawValue)\(a.deadline.map { ", due \(dayText($0))" } ?? "")."; u.what = "\(a.program) is as before."
        case .person(let p, let field, let value):
            let who = try contact(p)
            try f { try $0.update(contact: who, name: field == .name ? value : nil, org: field == .org ? value : nil, role: field == .role ? value : nil, now: n) }
            lastPerson = (PersonRef(id: p.id, name: field == .name ? value : p.name), n)
            line = field == .name ? "\(who.name) is now \(value)." : field == .org ? "\(who.name) is at \(value) now." : "\(who.name)'s role is \(value) now."; u.what = "\(who.name) is as before."
        case .followUp(let p, let about, let due, let dueText):
            let who = try contact(p)
            guard due > n else { throw Trouble.say("That time is already behind us. Nothing was saved.") }
            let title = "Follow up with \(who.name)\(who.orgName.map { " (\($0))" } ?? "")" + (about.isEmpty ? "" : " about \(about)")
            let r = await runtime.pipeline.run(.create(title: title, due: due), words: c.words)
            guard let task = r.outcomes.first(where: { $0.kind == .added })?.task else { throw Trouble.say("I could not set that reminder. Nothing was saved.") }
            u.tasks.append(task.id)
            do { try f { try $0.addFollowUp(taskID: task.id.uuidString, contact: who, title: title, dueText: dueText, now: n) } } catch { _ = await runtime.pipeline.withdraw(task.id); throw error }
            lastPerson = (p, n); line = "Follow-up with \(who.name)\(about.isEmpty ? "" : " about \(about)") is set for \(Voice.describe(due, now: n, timeZone: runtime.options.timeZone))."; u.what = "The follow-up with \(who.name) is gone."
        case .moveFollowUp(let task, let p, let due, let dueText):
            let r = await runtime.pipeline.run(.reschedule(task, to: due), words: c.words)
            guard r.outcomes.contains(where: { $0.kind == .rescheduled }) else { throw Trouble.say(r.lines.joined(separator: " ")) }
            await clear(r)
            try f { try $0.setFollowUpDue(taskID: task.uuidString, text: dueText) }
            u.pipelineToo = true; lastPerson = (p, n); line = "The follow-up with \(p.name) is now \(Voice.describe(due, now: n, timeZone: runtime.options.timeZone))."; u.what = "The follow-up with \(p.name) is back where it was."
        case .resolveDecision(let t):
            let tz = runtime.options.timeZone
            line = try j { try JournalRouter(store: $0, timeZone: tz, now: { n }).resolveDecision(t) } ?? ""; u.what = "That decision is open again."
        case .delete(let kind, let id, let label):
            switch kind {
            case .note: try j { try $0.delete(noteID: id, now: n) }
            case .expense: try j { try $0.delete(expenseID: id, now: n) }
            case .decision: try j { try $0.delete(decisionID: id, now: n) }
            case .interaction: try f { try $0.delete(interactionID: id, now: n) }
            case .contact: try f { try $0.delete(contactID: id, now: n) }
            case .deal: try f { try $0.delete(dealID: id, now: n) }
            case .application: try f { try $0.delete(applicationID: id, now: n) }
            }
            let name = kind == .expense ? label.components(separatedBy: " on ").dropFirst().joined(separator: " on ") : label
            line = "Deleted the \(kind.rawValue) \"\(label)\". It stays in the trash for 30 days: say \(Trash.sentence(kind == .interaction ? "the" : "the \(kind.rawValue)", name)) to get it back."; u.what = "The \(kind.rawValue) \"\(label)\" is back."
        case .restore(let file, let id, let label):
            if file == "crm.sqlite", let c = try RowTrash.items(crm().store.db).first(where: { $0.id == id })?.contact, try !crm().store.contacts().contains(where: { $0.id == c }) { throw Trouble.say("Its contact is in the trash as well. Restore the contact first.") }
            let back = file == "journal.sqlite" ? try j { try RowTrash.restore($0.database, id) } : try f { try RowTrash.restore($0.db, id) }
            guard back else { throw Trouble.say("You have saved another one with that name since, so I left it as it is.") }
            line = "\"\(label)\" is back."; u.what = "\"\(label)\" is in the trash again."
        case .editNote(let id, let t):
            // It waited for a yes, and may be gone or changed by now.
            guard let old = try journal().store.notes(limit: 200).first(where: { $0.id == id }), c.was == nil || c.was == old.text else { throw Trouble.say("That note was changed or deleted since. Nothing was changed.") }
            try j { try $0.database.run("UPDATE notes SET text=? WHERE id=?", [String(t.prefix(500)), id]) }; line = "The note now says: \(t)." + (c.was.map { " Before, it said: \($0)." } ?? ""); u.what = "The note is as before."
        case .editExpense(let id, let a, let cur, let what):
            guard let old = try journal().store.expenses().first(where: { $0.id == id }) else { throw Trouble.say("That expense is gone. Nothing was changed.") }
            guard c.was == nil || c.was == "\(JournalRouter.moneyText(old.amount, old.currency)) on \(old.what)" else { throw Trouble.say("That expense was changed since. Nothing was changed.") }
            if let a, !(a > 0 && a < 1e9) { throw JournalError.badAmount }
            try j { try $0.database.run("UPDATE expenses SET amount=?, currency=?, what=? WHERE id=?", [a ?? old.amount, cur ?? old.currency, what.map { String($0.prefix(80)) } ?? old.what, id]) }
            line = "Changed: \(JournalRouter.moneyText(a ?? old.amount, cur ?? old.currency)) on \(what ?? old.what)."; u.what = "It is \(JournalRouter.moneyText(old.amount, old.currency)) on \(old.what) again."
        case .editDecision(let id, let t, let conf):
            if let conf, !(1...99).contains(conf) { throw JournalError.badConfidence }
            guard let old = try journal().store.decisions().first(where: { $0.id == id }) else { throw Trouble.say("That decision is gone. Nothing was changed.") }
            guard c.was == nil || c.was == old.text else { throw Trouble.say("That decision was changed since. Nothing was changed.") }
            try j { try $0.database.run("UPDATE decisions SET text=?, confidence=? WHERE id=?", [t.map { String($0.prefix(300)) } ?? old.text, conf ?? old.confidence, id]) }
            line = "The decision is now: \(t ?? old.text)\((conf ?? old.confidence).map { ", \($0) percent sure" } ?? "")."; u.what = "The decision is as before."
        case .completeTask(let id, _):
            let r = await runtime.pipeline.run(.complete(id), words: c.words); await clear(r); focus = nil; return r.lines
        case .deleteTask(let id, _):
            let r = await runtime.pipeline.run(.delete(id), words: c.words); await clear(r); focus = nil; return r.lines
        }
        guard !u.isEmpty else { return [line] }
        changed()
        u.seq = await seq(); undo = u
        focus = Focus(change: c, undo: u, at: n, proposal: nil)
        extra.insert(line, at: 0)
        return extra
    }
    private func clear(_ r: Reply) async { for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) } }

    private func takeBack(_ u: Undo) async throws {
        changed()
        // If somebody changed one of the rows since, nothing at all happens. Of several changes to one row only the last can be checked.
        if let b = crmBooks, let s = u.crm.last { try b.ledger.check(s) }
        if let b = journalBooks, let s = u.journal.last { try b.ledger.check(s) }
        if let b = crmBooks { for s in u.crm.reversed() { try b.ledger.undo(s, now: now) } }
        if let b = journalBooks { for s in u.journal.reversed() { try b.ledger.undo(s, now: now) } }
        for id in u.tasks { _ = await runtime.pipeline.withdraw(id); await runtime.sink.clear(taskId: id) }
        if u.pipelineToo { _ = await runtime.pipeline.undoLast() }
    }

    // MARK: corrections

    private static let taskEvents: Set<String> = ["created", "rescheduled", "snoozed", "corrected", "completed", "deleted"]
    /// What "it" is on the reminder side: the last thing that happened there, or the reminder that just went off.
    private func lastTask() async throws -> (task: TaskItem, event: String)? {
        let events = (try? await runtime.store.changes(limit: 30)) ?? []
        if let p = await runtime.pipeline.pointed(), p.at > events.first?.ts ?? .distantPast, p.at >= runtime.nagHistory().last?.firedAt ?? .distantPast, let t = try await runtime.store.task(id: p.id), t.status == .open { return (t, "named") }
        let nag = runtime.nagHistory().last.flatMap { $0.collapsedCount == 1 && now.timeIntervalSince($0.firedAt) <= 3600 ? $0 : nil }
        if let e = events.first, Self.taskEvents.contains(e.kind), now.timeIntervalSince(e.ts) <= Self.window, nag.map({ $0.firedAt <= e.ts }) ?? true {
            func field(_ x: EventRecord, _ k: String) -> String? { ((try? JSONSerialization.jsonObject(with: Data(x.payload.utf8))) as? [String: Any])?[k] as? String }
            // Completing a recurring one also makes the next; that is still one thing.
            if let from = field(e, "recurring_from").flatMap(UUID.init), let t = try await runtime.store.task(id: from) { return (t, "completed") }
            // Several made or moved by one sentence.
            let ids = Set(events.prefix { $0.ts == e.ts && $0.kind == e.kind && field($0, "utterance") == field(e, "utterance") }.compactMap(\.taskId))
            guard ids.count == 1 else { throw Trouble.say("I am not sure which one you mean. Say it with the name.") }
            guard let id = ids.first, let t = try await runtime.store.task(id: id) else { return nil }
            return (t, e.kind)
        }
        if let nag, let t = try await runtime.store.task(id: nag.taskId), t.status == .open { return (t, "nagged") }
        return nil
    }

    /// nil = this is no correction of anything; the sentence goes on.
    private func correct(_ c: Correction, mine: Bool, raw: String) async throws -> [String]? {
        if case .undo = c { return try await undoLast(mine: mine) }
        // "Delete them" after a list was read out is about that list.
        if c == .drop, !mine, await runtime.pipeline.readOutList(since: now.addingTimeInterval(-Self.window)) { return nil }
        if !mine, let advisor, advisor.wants(SpokenForms.plain(raw).text) { return nil }
        let newer = await newest().map { [seq = undo?.seq ?? 0] in $0.seq > seq } ?? false
        let pointed = await runtime.pipeline.pointed()
        // A reminder named since is what "it" means now.
        if let f = focus, now.timeIntervalSince(f.at) <= Self.window, mine || pointed.map({ $0.at <= f.at }) ?? true, mine || !newer || f.proposal != nil {
            // A question that is no longer the last thing said is over.
            if f.proposal == "", !mine { focus = nil } else if mine || !newer { return try await correct(f, c, mine: mine, raw: raw) }
        }
        guard let (task, event) = try await lastTask() else {
            if case .to(let x, true, _) = c, NewTime.resolve(x, old: nil, now: now, resolver: resolver) != nil { return ["Which one? Say it with the name, and the new time."] }
            if c == .drop { return SpokenForms.plain(raw).text.range(of: #"\b(?:delete|remove|erase|scrap|discard|cancel)\b"#, options: [.regularExpression, .caseInsensitive]) != nil ? nil : ["Delete what? Say it with the name."] }
            return nil
        }
        // The model was silent on the sentence before, but the rules saved all of it, this task too: then "it" is not in doubt.
        // A part that was asked about or left out may be what "it" means, so then it is asked.
        let before = runtime.replyHistory().last?.reply.outcomes ?? [], saved = before.allSatisfy(\.savedTask) && before.contains { $0.task?.id == task.id }
        if runtime.lastTurnFailed, case .to = c, !saved { return ["I did not get your last sentence, so which one do you mean? The last I have is \"\(task.title)\". Say it with the name, and the new time."] }
        return try await correct(task, event, c, raw: raw)
    }

    private func undoLast(mine: Bool) async throws -> [String]? {
        if mine, let f = focus, let p = f.proposal { focus = nil; waiting.removeValue(forKey: p); return ["All right. Nothing was saved."] }
        guard let u = undo else { return nil }
        if await newest().map({ $0.seq > u.seq }) ?? false { undo = nil; return nil }        // the reminder side changed something later
        undo = nil; focus = nil
        let before = u.replaced
        guard now.timeIntervalSince(u.at) <= Self.window else { return [Self.nothingToUndo] }
        guard !u.isEmpty else { return [Self.nothingToUndo] }
        try await takeBack(u)
        // It was a correction: what stood there before comes back.
        if let before { let back = try await perform(before); focus = nil; undo = Undo(at: now, seq: await seq()); return ["Undone. As it was before the correction: " + (back.first ?? "")] }
        undo = Undo(at: now, seq: await seq())       // a second "undo" finds nothing, and nothing older
        return ["Undone. " + u.what]
    }

    private func correct(_ f: Focus, _ c: Correction, mine: Bool, raw: String) async throws -> [String]? {
        let live = f.proposal != nil
        var next: LogChange?
        switch c {
        case .undo, .finished: return nil
        case .drop:
            if live { focus = nil; f.proposal.map { _ = waiting.removeValue(forKey: $0) }; return ["All right. Nothing was saved."] }
            // Something else was said since, so "it" may mean that: the entry goes only with a yes, as a reminder does.
            if !mine, !f.undo.isEmpty, now.timeIntervalSince(f.undo.at) <= Self.window {
                let line = "Shall I take back \"\(f.change.words)\"?"
                question = Question(kind: .takeBack, line: line, until: now.addingTimeInterval(60))
                return [line]
            }
            return try await undoLast(mine: mine)
        case .to(let x, let explicit, _): next = try amended(f.change, x, explicit: explicit)
        case .swap(let old, let new):
            next = try amended(f.change, new, explicit: false) ?? replaced(f.change, old, new)
            if next == nil { return ["I did not hear \"\(old)\" in that. Nothing was changed."] }
        }
        guard var change = next else {
            guard case .to(_, true, _) = c else { return nil }
            return ["I am not sure what to change. Nothing was changed. Say \"undo\", or say the whole thing again."]
        }
        change.words = raw
        if live {
            if let id = f.proposal { waiting.removeValue(forKey: id) }
            if case .delete = change.op { return confirm(change) }
            // Looking somebody up may have turned the guess into something the rules know; it still waits for the yes.
            return propose(change)
        }
        // The old one goes only if the new one can be stored: put it back when that fails.
        try await takeBack(f.undo); undo = nil
        do { let r = try await perform(change); undo?.replaced = f.change; return r } catch { _ = try? await perform(f.change); throw error }
    }

    private static func swapWord(_ s: String, _ old: String, _ new: String) -> String? {
        let r = Rx(#"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: old) + #"(?![\p{L}\p{N}])"#)
        return r.matches(s) ? r.removing(from: s, with: NSRegularExpression.escapedTemplate(for: new)) : nil
    }
    private func replaced(_ c: LogChange, _ old: String, _ new: String) -> LogChange? {
        var c = c
        func s(_ t: String) -> String? { Self.swapWord(t, old, new) }
        switch c.op {
        case .note(let t): guard let x = s(t) else { return nil }; c.op = .note(x)
        case .decision(let t, let k): guard let x = s(t) else { return nil }; c.op = .decision(x, confidence: k)
        case .expense(let a, let cur, let w): guard let x = s(w) else { return nil }; c.op = .expense(amount: a, currency: cur, what: x)
        case .interaction(let k, let p, let a): guard let x = s(a) else { return nil }; c.op = .interaction(kind: k, with: p, about: x)
        case .newPerson(let k, let n, let a): if let x = s(n) { c.op = .newPerson(kind: k, name: x, about: a) } else if let x = s(a) { c.op = .newPerson(kind: k, name: n, about: x) } else { return nil }
        case .contact(let n, let o, let r): if let x = s(n) { c.op = .contact(name: x, org: o, role: r) } else if let x = o.flatMap(s) { c.op = .contact(name: n, org: x, role: r) } else { return nil }
        case .deal(let t, let o): guard let x = s(t) else { return nil }; c.op = .deal(title: x, org: o == t ? x : o)
        case .application(let p, let st, let d): guard let x = s(p) else { return nil }; c.op = .application(x, status: st, deadline: d)
        default: return nil
        }
        return c
    }

    static let noFigure = "The last thing was a note, and I do not see which number in it you mean. I changed nothing."
    static let noPart = "The last thing was a note, and I do not see what in it you mean. I changed nothing. Say the whole note again, or \"undo\"."
    private static func only(_ rx: String, in t: String) -> Range<String.Index>? {
        let o: String.CompareOptions = [.regularExpression, .caseInsensitive]
        guard let r = t.range(of: rx, options: o), t.range(of: rx, options: o, range: r.upperBound..<t.endIndex) == nil else { return nil }
        return r
    }
    private static let figure = Rx(#"^(?:number )?(\d[\d,.:]*)(?:\s*(%|\p{L}+))?$"#), dayName = #"\b(?:mon|tues|wednes|thurs|fri|satur|sun)day\b"#
    /// A figure changes its unit only within a row: "5 days" does not become "5 pm".
    private static let units: [Set<String>] = [["%", "percent"], ["am", "pm"], ["rupees", "rupee", "rs", "inr", "dollars", "euros", "pounds", "lakh", "lakhs", "crore", "crores", "k"],
                                               ["minutes", "minute", "hours", "hour", "days", "day", "weeks", "week", "months", "month", "years", "year"], ["km", "kg"]]
    /// "Change that to ninety", "to 10 am", "to Friday" is no new text for "the badge is in the drawer": the one figure or day in the note is
    /// meant, or something else altogether. nil: the words are a text of their own.
    private static func patched(_ t: String, _ x: String, isTime: Bool) throws -> String? {
        if let day = only(dayName, in: x), day == x.startIndex..<x.endIndex {
            guard let r = only(dayName, in: t) else { throw Trouble.say(noPart) }
            return t.replacingCharacters(in: r, with: x.prefix(1).uppercased() + x.dropFirst())
        }
        let said = SpokenForms.digits(x)
        if let g = figure.groups(said), let n = g[1] {
            if figure.matches(SpokenForms.digits(t)) { return nil }
            let base = t.contains(where: \.isNumber) ? t : SpokenForms.digits(t)
            guard let r = only(#"(?<![\w.,:])\d+(?:[.,:]\d+)*(?![\w:])"#, in: base) else { throw Trouble.say(noFigure) }
            guard let unit = g[2]?.lowercased() else { return base.replacingCharacters(in: r, with: n) }
            // "Ninety rupees" for "80 rupees", "10 am" for "9 am"; "5 pm" says nothing about "40 seats".
            guard let u = base.range(of: #"^\s*(?:%|\p{L}+)"#, options: .regularExpression, range: r.upperBound..<base.endIndex), case let was = base[u].trimmingCharacters(in: .whitespaces).lowercased(),
                  was == unit || units.contains(where: { $0.contains(was) && $0.contains(unit) }) else { throw Trouble.say(noFigure) }
            return base.replacingCharacters(in: r.lowerBound..<u.upperBound, with: n + (unit == "%" ? "%" : " " + (g[2] ?? "")))
        }
        // A time, or a word or two that have nothing to do with it: a whole note is not thrown away for that.
        let mine = Set(TaskMatcher.tokens(x))
        if isTime || x.split(separator: " ").count <= 2 && t.split(separator: " ").count >= 4 && mine.isDisjoint(with: TaskMatcher.tokens(t)) { throw Trouble.say(noPart) }
        return nil
    }

    private func amended(_ c: LogChange, _ x: String, explicit: Bool) throws -> LogChange? {
        var c = c
        let kinds = ["call": "call", "phone call": "call", "email": "email", "mail": "email", "meeting": "meeting", "chat": "chat", "message": "chat"]
        let bare = Rx("^(?:an? |the )").removing(from: x).lowercased()
        let about = Rx("^(?:about|regarding) (.+)$").groups(x)?[1]
        func who(_ make: (PersonRef) -> LogChange.Op) throws -> LogChange.Op? {
            let old = c
            return try people(x, change: { LogChange(op: make($0), at: old.at, words: old.words) }).first.map(make)
        }
        let logged: Bool
        switch c.op { case .note, .expense, .decision, .interaction, .newPerson: logged = true; default: logged = false }
        if explicit, case .note(let t) = c.op, let new = try Self.patched(t, x, isTime: { let e = resolver.extract(from: x); return e.whenText != nil && e.rest.trimmingCharacters(in: .whitespaces).isEmpty }()) { c.op = .note(new); return c }
        if logged, let d = forms.dayAlone(x) { c.at = d; return c }
        if logged, forms.saysNoDay(x) { throw Trouble.say(SpokenForms.whichOneDay) }
        switch c.op {
        case .note:
            guard explicit else { return nil }
            c.op = .note(x)
        case .expense(let a, let cur, let w):
            var x = SpokenForms.digits(Rx("^(?:i )?(?:spent|paid) ").removing(from: x))
            // "Make it 1,250, forgot the wrapping": the reason behind the amount is no new name for it.
            if SpokenForms.amount(in: x) == nil, let cut = x.range(of: #"[,;.] +(?=\p{L})"#, options: .regularExpression), !x[cut.upperBound...].contains(where: \.isNumber), SpokenForms.amount(in: String(x[..<cut.lowerBound])) != nil { x = String(x[..<cut.lowerBound]) }
            if SpokenForms.holdsUnread(x) { throw Trouble.say(JournalRouter.unreadAmount) }
            if let (n, k) = SpokenForms.amount(in: x) { c.op = .expense(amount: n, currency: k.isEmpty ? cur : k, what: w) }
            else if let g = Rx("^(?:on|for) (.+)$").groups(x), let y = g[1] { c.op = .expense(amount: a, currency: cur, what: y) }
            else if let g = Rx("^" + SpokenForms.amountPattern + " (?:on|for) (.+)$").groups(x), let (n, k) = SpokenForms.amount(g[1...4]), let y = g[5] { c.op = .expense(amount: n, currency: k.isEmpty ? cur : k, what: y) }
            else if explicit { c.op = .expense(amount: a, currency: cur, what: x) } else { return nil }
        case .decision(let t, let k):
            if let p = Self.percent(x) { c.op = .decision(t, confidence: p) } else if explicit { c.op = .decision(Rx("^to ").removing(from: x), confidence: k) } else { return nil }
        case .interaction(let kind, let p, let a):
            if let k = kinds[bare] { c.op = .interaction(kind: k, with: p, about: a) }
            else if let about { c.op = .interaction(kind: kind, with: p, about: about) }
            else if let op = try who({ .interaction(kind: kind, with: $0, about: a) }) { c.op = op }
            else if explicit || x.first?.isUppercase == true, Self.nameLike.matches(x) { throw Trouble.say("I do not know \(x) yet, so I left it at \(p.name). Say: add contact \(x), and then the company.") }
            else { return nil }
        case .newPerson(let kind, _, let a):
            if let k = kinds[bare] { c.op = .newPerson(kind: k, name: { if case .newPerson(_, let n, _) = c.op { return n }; return x }(), about: a) }
            else if let op = try who({ .interaction(kind: kind, with: $0, about: a) }) { c.op = op }
            else if explicit || x.first?.isUppercase == true, Self.nameLike.matches(x) { c.op = .newPerson(kind: kind, name: x, about: a) } else { return nil }
        case .contact(let n, let o, let r):
            if let g = Rx("^(?:from|at|with) (.+)$").groups(x), let y = g[1] { c.op = .contact(name: n, org: y, role: r) }
            else if let g = Rx("^as (?:the |an? )?(.+)$").groups(x), let y = g[1] { c.op = .contact(name: n, org: o, role: y) }
            else if explicit || x.first?.isUppercase == true, Self.nameLike.matches(x) { c.op = .contact(name: x, org: o, role: r) } else { return nil }
        case .deal(let t, let o): guard explicit || x.first?.isUppercase == true else { return nil }; c.op = .deal(title: x, org: o == t ? x : o)
        case .stage(let id, let title, let old):
            if let s = DealStage(rawValue: bare) { c.op = .stage(id: id, title: title, s) }
            else if let d = try deals(x).only { c.op = .stage(id: d.id, title: d.title, old) }
            else { return nil }
        case .application(let p, let st, let due):
            if let d = NewTime.resolve(x, old: due, now: now, resolver: resolver) { c.op = .application(p, status: st, deadline: d) }
            else if let s = AppStatus(rawValue: bare) { c.op = .application(p, status: s, deadline: due) }
            else if explicit { c.op = .application(x, status: st, deadline: due) } else { return nil }
        case .person(let p, let field, _): guard explicit || x.first?.isUppercase == true else { return nil }; c.op = .person(p, field, x)
        case .followUp(let p, let a, let due, let dueText):
            if let d = NewTime.resolve(x, old: due, now: now, resolver: resolver) { guard d > now else { throw Trouble.say("That time is already behind us. Nothing was changed.") }; c.op = .followUp(p, about: a, due: d, dueText: x) }
            else if let about { c.op = .followUp(p, about: about, due: due, dueText: dueText) }
            else if let op = try who({ .followUp($0, about: a, due: due, dueText: dueText) }) { c.op = op } else { return nil }
        case .moveFollowUp(let t, let p, let due, _):
            guard let d = NewTime.resolve(x, old: due, now: now, resolver: resolver) else { return nil }
            guard d > now else { throw Trouble.say("That time is already behind us. Nothing was changed.") }
            c.op = .moveFollowUp(task: t, p, due: d, dueText: x)
        case .delete, .restore, .resolveDecision, .editNote, .editExpense, .editDecision, .completeTask, .deleteTask: return nil
        }
        return c
    }

    // MARK: corrections of a reminder

    private func amend(_ t: TaskItem, title: String? = nil, due: Date? = nil) async -> [String] {
        let r = await runtime.pipeline.amend(t.id, title: title, due: due)
        await clear(r); focus = nil; undo = nil
        return r.lines
    }

    private func correct(_ t: TaskItem, _ event: String, _ c: Correction, raw: String) async throws -> [String]? {
        guard t.status == .open || event == "completed" || event == "deleted" else { return nil }
        switch c {
        case .undo: return nil
        case .finished:
            guard t.status == .open else { return nil }
            let r = await runtime.pipeline.run(.complete(t.id), words: raw); await clear(r); return r.lines
        case .drop:
            // Taking the tick back is the opposite of deleting.
            if event == "completed", Rx(#"\b(?:delete|remove|erase)\b"#).matches(SpokenForms.plain(raw).text) { return ["\"\(t.title)\" is ticked off already, so I changed nothing. Say \"undo\" to reopen it."] }
            if event == "created" || event == "completed" { return await runtime.pipeline.undoLast().lines }
            return t.status == .open ? confirm(LogChange(op: .deleteTask(t.id, title: t.title), at: now, words: raw)) : nil
        case .swap(let old, let new):
            if t.status == .open, let title = Self.swapWord(t.title, old, new) { return await amend(t, title: title) }
            // "Five, not nine": the time as it was said, with the right word in it.
            if t.status == .open, t.recurrence == nil, let was = t.dueText, let text = Self.swapWord(was, old, new), let d = resolver.resolve(text, now: now)?.date, d > now { return await amend(t, due: d) }
            if let lines = try await correct(t, event, .to(new, explicit: false, move: false), raw: raw) { return lines }
            return ["I did not hear \"\(old)\" in that. Nothing was changed."]
        case .to(let x, let explicit, let move):
            // "Move it to the same time as the dentist call": the time of that one, and not that one instead of this.
            if let name = Correction.sameAs.groups(x)?[1] {
                guard t.status == .open else { return nil }
                guard case .unique(let other, _) = TaskMatcher.decide(TaskMatcher.rank(query: name, tasks: try await runtime.store.openTasks().filter { $0.id != t.id }), confidence: 1), let d = other.due else { return ["I cannot find a time for \"\(name)\" on your list. Nothing was changed."] }
                guard d > now else { return ["That time is already behind us. Nothing was changed."] }
                guard t.recurrence == nil else { return ["\"\(t.title)\" repeats, so I left it alone. Delete it and say the new one in full."] }
                if event == "created" || event == "corrected" || !move { return await amend(t, due: d) }
                let r = await runtime.pipeline.run(.reschedule(t.id, to: d), words: raw); await clear(r); return r.lines
            }
            if t.status == .open, let d = NewTime.resolve(x, old: t.due, now: now, resolver: resolver) {
                if t.recurrence != nil { return ["\"\(t.title)\" repeats, so I left it alone. Delete it and say the new one in full."] }
                guard d > now else { return ["That time is already behind us. Nothing was changed."] }
                if event == "created" || event == "corrected" || !move { return await amend(t, due: d) }
                let r = await runtime.pipeline.run(.reschedule(t.id, to: d), words: raw); await clear(r); return r.lines
            }
            guard explicit else { return nil }
            if event == "completed" || event == "rescheduled" || event == "snoozed" {
                // The wrong one was taken: put it back, then do the same to the right one.
                let others = try await runtime.store.openTasks().filter { $0.id != t.id }
                guard case .unique(let other, _) = TaskMatcher.decide(TaskMatcher.rank(query: x, tasks: others), confidence: 1) else { return ["I cannot find \"\(x)\" on your list. Nothing was changed."] }
                let back = await runtime.pipeline.undoLast()
                guard back.outcomes.first?.kind == .undone else { return back.lines }
                let r: Reply
                if event == "completed" { r = await runtime.pipeline.run(.complete(other.id), words: raw) }
                else if event == "rescheduled", let d = t.due { r = await runtime.pipeline.run(.reschedule(other.id, to: d), words: raw) }
                else { return back.lines + ["Now say what to do with \"\(other.title)\"."] }
                await clear(r)
                return ["\"\(t.title)\" is back as it was."] + r.lines
            }
            guard t.status == .open, event == "created" || event == "corrected" else { return nil }
            let ex = resolver.extract(from: x)
            let words = Rx("^(?:to|remind me to) ").removing(from: ex.rest)
            var title: String?
            let names = t.title.split(separator: " ").dropFirst().filter { $0.first?.isUppercase == true }
            if words.split(separator: " ").count <= 2, words.first?.isUppercase == true, let n = names.only { title = Self.swapWord(t.title, String(n), words) }
            else if words.split(separator: " ").count >= 2 { title = words }
            guard let title else { return ["Change \"\(t.title)\" to what? Say the whole reminder again after \"I meant\"."] }
            return await amend(t, title: title, due: ex.whenText.flatMap { NewTime.resolve($0, old: t.due, now: now, resolver: resolver) })
        }
    }
}

private extension Collection { var only: Element? { count == 1 ? first : nil } }
