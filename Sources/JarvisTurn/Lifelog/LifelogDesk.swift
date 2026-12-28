import Foundation
import JarvisBrain
import JarvisCore
import JarvisGuard
import JarvisLifelog
import JarvisScheduler
import JarvisServices
import JarvisSuite

public final class LifelogDesk: UtteranceRouter, @unchecked Sendable {
    static let origin = "lifelog"
    static let unsure = "The life log did not answer, so I cannot say whether that was saved. Ask me what is in it before you say it again."
    static let away = "The life log is not connected right now, so I did not save that."
    static let kept = "I could not read that as a log entry. It sounds personal, so I kept it from the model. Say it simply, like: slept seven hours, or had two coffees."
    static let onScreen = "That is health, so I only show it on screen. Please type the question."
    static let notHere = "I do not do that in the life log by a sentence. Nothing was changed."
    static let locked = "Everything is locked down, so I did not log that."
    static let noUndo = "The life log did not answer, so I cannot say whether that was taken back. I changed nothing else."

    let runtime: Runtime, log: Lifelog
    private let switches: @Sendable () -> SuiteSwitches
    private enum Ask { case yes(@Sendable () async -> String, no: String), more(text: String, guess: String?) }
    private struct Held { let ask: Ask, turn: Int, channel: TurnChannel }
    /// `entry`: the one it replaced, when it was a correction.
    private struct Acted { let batch: String, at: Date, mark: WriteMark, entry: String?; var turn: Int }
    private let lock = NSLock()
    /// Batches whose words Vitalis got as well.
    private var handed: Set<String> = []
    /// The turn whose sentence only Vitalis got: a correction after it is not about an entry here.
    private var onlyVitalis: Int?
    /// The rule that was made or ended last, and the state that undoes it.
    private var ruled: (id: String, name: String, back: String, at: Date, mark: WriteMark)?
    private var held: Held?, acted: Acted?, open: (id: String, turn: Int)?, repeated: (id: String, ids: [String], turn: Int)?

    init(runtime: Runtime, door: LifelogDoor) {
        self.runtime = runtime
        let path = SuiteWiring.switchesPath(on: runtime)
        switches = door.switches ?? { SuiteSwitches.load(path: path) }
        let clock = runtime.clock
        log = Lifelog(link: door.link ?? LifelogProcess(folder: LifelogDoor.folder(in: runtime.options.dataDir)), zone: runtime.options.timeZone, now: { clock.now() })
    }

    private var now: Date { runtime.clock.now() }
    private var words: LogWords { LogWords(zone: runtime.options.timeZone, now: now) }
    private var spoken: Bool { TurnChannel.current == .spoken }
    private func say(_ s: String..., asks: Bool = false) -> RoutedReply { RoutedReply(lines: s.filter { !$0.isEmpty }, privateInput: true, asksBack: asks) }

    private func crisis() -> RoutedReply { RoutedReply(lines: CrisisCue.lines(region: SuiteWiring.helplineRegion(path: SuiteWiring.helplineRegionPath(on: runtime))), privateInput: true) }

    // MARK: the turn

    public func route(_ raw: String) async -> RoutedReply? {
        // What is left of a sentence after its part for the log.
        // Crisis wording has its own answer behind this desk, and an evening review that asked something gets its answer first.
        guard !SplitTurn.isRest, !CrisisCue.matches(raw), TurnWiring.rituals(on: runtime)?.isWaiting != true, TurnWiring.rituals(on: runtime)?.takes(raw) != true else { return nil }
        if switches().lifelog, raw.count <= 1000, let g = LifelogCues.twoParts.groups(raw), let mine = g[1], let other = g[2], !LifelogCues.others.matches(SpokenForms.plain(mine).text),
           let x = try? await log.read(mine, spoken: spoken), x["behaviour"].string == "log", var r = await one(mine) {
            r.rest = other; return r
        }
        return await one(raw)
    }
    /// Hours that are still ahead: "three hours of calls left".
    private static let toCome = Rx(#"\b(?:(?:hours?|hrs?|minutes?|mins?)\b[^,.;]*\b(?:left|to go|remaining|ahead)|tomorrow|have to|need to|going to|gonna|will|i'll|should|must|might)\b"#)
    /// Whether the log reads something done in it, with how much of it: hours of work, time with somebody. A mood alone is none. Only reads; stores nothing.
    func tellsWhatWasDone(_ raw: String) async -> Bool {
        let text = SpokenForms.plain(raw).text
        guard switches().lifelog, raw.count <= 1000, !raw.contains(where: { "{}<>".contains($0) }), !LifelogCues.others.matches(text), !LifelogCues.met.matches(text), !LifelogCues.wish.matches(text), !LifelogCues.asks.matches(text), !Self.toCome.matches(text),
              let x = try? await log.read(raw, spoken: spoken), x["behaviour"].string == "log" else { return false }
        return x["drafts"].list.contains { !Self.isBody($0) && $0["type"].string != "spend" && $0["qty"] != .null }
    }
    private func one(_ raw: String) async -> RoutedReply? {
        let sw = switches(), turn = runtime.turns, channel = TurnChannel.current
        let (mine, again) = lock.withLock { () -> (Held?, (id: String, ids: [String], turn: Int)?) in
            defer { held = nil; repeated = nil }
            return (held.flatMap { $0.turn == turn - 1 && $0.channel == channel ? $0 : nil }, repeated.flatMap { $0.turn >= turn - 2 ? $0 : nil })
        }
        // "Is Momentum running?" and all else that names a service is that service's.
        if let a = ServiceAsk.parse(raw) { if case .advice(_, _, named: false) = a, !ServiceAsk.isStrained(raw) {} else { return nil } }
        guard sw.lifelog, raw.count <= 1000, !raw.contains(where: { "{}<>".contains($0) }) else { return nil }
        let text = SpokenForms.plain(raw).text, ops = FallbackParser(resolver: TimeResolver(timeZone: runtime.options.timeZone)).parse(raw, now: now).map(\.op)
        if case .yes(let run, let no)? = mine?.ask {
            if ops.first == .confirm { return sw.killSwitch ? say(Self.locked) : say(await run()) }
            if ops.first == .deny { return say(no, lock.withLock { open.map { handed.contains($0.id) } == true } ? Self.oldWords : "") }
        }
        if let again, LifelogCues.again.matches(text) { return sw.killSwitch ? say(Self.locked) : say(await save(again.id, again.ids, channel == .spoken ? .spokenYes : .typedYes, again: true)) }
        if LifelogCues.waiting.matches(text) { return await waiting() }
        if LifelogCues.saved.matches(text), let r = await saved(mine) { return r }
        if LifelogCues.undoes.matches(text), let r = await unruled(sw) { return r }
        // "How are my habits and my work going": the log knows the first half, Momentum the second.
        if DayAsk.parse(raw) == .habitsAndWork {
            let q = "how are my habits"
            guard var r = try? await take(q, q, [.chat], sw) else { return nil }
            // The work first: the habits are many, and only the beginning is heard.
            r.lines = (await TurnWiring.services(on: runtime)?.besideHabits() ?? []) + r.lines
            return r
        }
        // Never an entry. What the log cannot answer about it is Momentum's.
        if case .track? = DayAsk.parse(raw), !LifelogCues.ownRule.matches(text) { return nil }
        if LifelogCues.week.matches(text) || LifelogCues.overwork.matches(text), let r = await week(raw, hoursOnly: !LifelogCues.week.matches(text)) { return r }
        do {
            if case .more(let first, let guess)? = mine?.ask, let r = try await answered(first, guess, text, ops.first, sw) { return r }
            return try await take(raw, text, ops, sw)
        } catch {
            // "Undo" meant the entry just logged: it must not go on to something older.
            if LifelogCues.undoes.matches(text), isNewest { return say(Self.noUndo) }
            // Without lifelog everything goes on as before, but not for what plainly was meant for it.
            guard ops.allSatisfy({ $0 == .chat || $0 == .complete }), !LifelogCues.others.matches(text), !LifelogCues.met.matches(text), LifelogCues.named.matches(text) || LifelogCues.health.matches(text) || LifelogCues.activity.matches(text) && !LifelogCues.notSport.matches(text) || HealthClauses.matches(text) else { return nil }
            return await passedOn(raw, to: say(Self.away))
        }
    }

    private func take(_ raw: String, _ text: String, _ ops: [IntentOp], _ sw: SuiteSwitches) async throws -> RoutedReply? {
        let named = LifelogCues.named.matches(text), habit = LifelogCues.habit.matches(text)
        // "Move the passport run to Friday 11": an order about the list, and nobody ran.
        if !named, !habit, LifelogCues.reschedules.matches(text) { return nil }
        if LifelogCues.spending.matches(text) || LifelogCues.weighing.matches(text) || !habit && LifelogCues.wish.matches(text) && !LifelogCues.had.matches(text) { return nil }
        if LifelogCues.money.matches(text), !LifelogCues.had.matches(text), !LifelogCues.paidBill.matches(text) { return nil }
        if !named, !habit {
            if LifelogCues.asleep.matches(text), !HealthClauses.matches(raw) { return nil }
            if LifelogCues.others.matches(text) || LifelogCues.met.matches(text) { return nil }
            // A short answer to a question somebody else asked.
            if let l = runtime.replyHistory().last?.reply, !l.privateInput, l.outcomes.last?.kind == .askWhich || l.lines.last?.hasSuffix("?") == true, text.split(separator: " ").count <= 6,
               !LifelogCues.health.matches(text), !LifelogCues.activity.matches(text) { return nil }
        }
        // Entries are stored at once now, so what corrects one must be said of it: right after it, or by its name.
        let near = lock.withLock { open?.turn == runtime.turns - 1 || acted?.turn == runtime.turns - 1 || onlyVitalis == runtime.turns - 1 }
        // "Log my swim", then "30 minutes".
        if near, !isOpen, LifelogCues.amount.matches(text), let b = try await lastBatch(), let e = b.entries.first(where: \.isLive), b.entries.count == 1, e.isGeneral, e.json["qty"] == .null {
            let y = try await log.read("log \(LogWords.bare(e.type)) \(text)", spoken: spoken)
            if let d = y["drafts"].list.first, y["drafts"].list.count == 1, d["type"].string == e.type {
                return try await correct([.object(["op": "supersede", "prior_index": .number(0), "entry": .object(e.json.object.merging(["qty": d["qty"], "unit": d["unit"]]) { _, n in n })])], [e], b, sw)
            }
        }
        // What the sentence may correct: the proposal that is still open, else what was logged last, if nothing else happened since.
        let base = try await lastBatch(), prior = base?.entries.filter { $0.isLive || $0.isDraft } ?? []
        var x = JSON.null
        if !named, !habit, !LifelogCues.activity.matches(text), LifelogCues.corrects.matches(text), LifelogCues.notMine.matches(text) || !near && !LifelogCues.undoes.matches(text) { return nil }
        if !habit, LifelogCues.corrects.matches(text) || LifelogCues.adds.matches(raw) || isOpen && LifelogCues.amount.matches(text) {
            if !prior.isEmpty {
                x = try await log.read(raw, spoken: spoken, prior: prior.map(\.json))
                if x["behaviour"].string != "correct", let new = Self.meant(text) { x = try await log.read("change it to " + new, spoken: spoken, prior: prior.map(\.json)) }
            }
            // "Log my swim", then "30 minutes".
            if isOpen, let base, x["behaviour"].string != "correct", LifelogCues.amount.matches(text), prior.count == 1, prior[0].isDraft, prior[0].json["qty"] == .null {
                let y = try await log.read("log \(LogWords.bare(prior[0].type)) \(text)", spoken: spoken)
                if let d = y["drafts"].list.first, y["drafts"].list.count == 1, d["type"].string == prior[0].type {
                    let r = try await propose([.object(d.object.merging(["date": prior[0].json["date"]]) { _, b in b })])
                    await drop(base); return r
                }
            }
            if x["behaviour"].string != "correct" {
                if LifelogCues.activity.matches(text), let r = try await older(raw, text, sw) { return r }
                if LifelogCues.removes.matches(text) {
                    let titles = ((try? await runtime.store.openTasks()) ?? []).map(\.title)
                    guard LifelogCues.activity.matches(text), !LifelogCues.elsewhere.matches(text), !OwnerWords.pointsAtTask(text, titles) else { return named ? say(Self.notHere) : nil }
                    return say("I found no such entry in the log. Nothing was changed.")
                }
                x = try await log.read(raw, spoken: spoken)
            }
        } else { x = try await log.read(raw, spoken: spoken) }
        // "Log two hours on the backend" is work, which lifelog knows by its verb.
        if x["behaviour"].string != "log", !LifelogCues.health.matches(text), !LifelogCues.activity.matches(text), !HealthClauses.matches(raw), let g = LifelogCues.hoursOn.groups(text), let much = g[1], let what = g[2] {
            let y = try await log.read("worked \(much) on \(what)", spoken: spoken)
            if y["behaviour"].string == "log" { x = y }
        }
        if x["behaviour"].string == "log", x["drafts"].list.count == 1, LifelogCues.often.matches(text) {
            x = try await log.read("I want to " + text, spoken: spoken)
            guard x["behaviour"].string == "rule" else { return nil }
        }
        // "Ate junk" sounds like something finished to the task rules.
        if let did = LifelogCues.didI.groups(text)?[1], ["log", "no_log", "needs_model"].contains(x["behaviour"].string ?? "") {
            x = try await log.read("what days did I \(did)", spoken: spoken)
            guard x["behaviour"].string == "query" else { return nil }
        }
        // "Where is my gym bag?" tells of no visit to the gym.
        if x["behaviour"].string == "log", !named, LifelogCues.asks.matches(text) { return nil }
        let chat = ops.allSatisfy { $0 == .chat || $0 == .complete }
        switch x["behaviour"].string {
        case "crisis":
            // "End it all by Friday, the GST stuff I mean": lifelog knows no figures of speech. Without the figure it must find nothing of the kind.
            let plain = FigureOfSpeech.plain(raw)
            guard plain != raw, TurnWiring.safety(on: runtime)?.keepsFromModel != true else { return crisis() }
            let y = try await log.read(plain, spoken: spoken)
            guard y["behaviour"].string != "crisis" else { return crisis() }
            return y["behaviour"].string == "log" ? try await entries(y, plain, SpokenForms.plain(plain).text, ops, named, sw) : nil
        case "refuse": return named ? say(Self.notHere) : nil
        case "log": return try await entries(x, raw, text, ops, named, sw)
        case "query": return try await answer(oneDay(x["query"], text))
        case "correct":
            guard let base else { return nil }
            return try await correct(x["ops"].list, prior, base, sw)
        case "rule":
            guard chat || named || habit, !x["rule"].object.isEmpty else { return nil }
            if x["rule"]["action"].string == "stop" { return stop(x["rule"], sw) }
            // A do or don't that was plainly said is kept at once; undo takes it back. One about the body or a relationship still needs a yes.
            return habit || !named && !LifelogCues.health.matches(text) && !LifelogCues.closeOnes.matches(text) && !LifelogCues.hedged.matches(text) && !SpokenForms.plain(raw).question ? await keep(x["rule"], raw, sw) : rule(x["rule"], raw, sw)
        case "clarify":
            let why = x["clarify"]["reason"].string ?? ""
            guard named || habit || chat && LifelogCues.askable.contains(why) && (LifelogCues.activity.matches(text) || LifelogCues.health.matches(text)), let q = x["clarify"]["question"].string else { return LifelogCues.health.matches(text) && chat && why != "ambiguous_reference" ? await kept(raw) : nil }
            hold(.more(text: raw, guess: x["clarify"]["guess"]["qty"].number.flatMap { n in x["clarify"]["guess"]["unit"].string.map { "\(n) \($0)" } }))
            return say(LogWords.line(q), asks: true)
        case "needs_model":
            guard chat || named, named || LifelogCues.health.matches(text), !SpokenForms.plain(raw).question else { return nil }
            // "Log 350 for parking", "log this as a decision": money and decisions have a place of their own, under the same rule of who may read them.
            if LifelogCues.otherRecord.matches(text) && !LifelogCues.health.matches(text) && !LifelogCues.activity.matches(text) || LifelogCues.price.matches(text), !HealthClauses.matches(raw), !HealthClauses.isUnclear(raw), !HealthCue.matches(raw) { return nil }
            return await kept(raw)
        default: return nil
        }
    }

    // MARK: new entries

    private func entries(_ x: JSON, _ raw: String, _ text: String, _ ops: [IntentOp], _ named: Bool, _ sw: SuiteSwitches, words said: String? = nil) async throws -> RoutedReply? {
        let all = x["drafts"].list, type = { (d: JSON) in d["type"].string ?? "" }
        // Money is the expense list's; a call or a coffee with somebody is the contacts'.
        // "Read me my list" is no reading, unless a time is said.
        // Servers run, tests ran, a bug ate two hours: a run or a meal is one only where a person did it. The health rules know the difference.
        let person = named || HealthClauses.matches(raw) || !LifelogCues.notSport.matches(text)
        let drafts = all.filter { type($0) != "spend" && (named || type($0) != "habit.reading" || $0["qty"] != .null) && (person || !Self.isVitalis($0)) }
        guard !drafts.isEmpty else { return nil }
        if !named {
            if drafts.allSatisfy({ type($0) == "startup.action" && ($0["attrs"]["contact"].string != nil || $0["qty"] == .null) || type($0) == "rel.friends_time" && $0["qty"] == .null }) { return nil }
            if ops.first == .complete {
                let tokens = Set(TaskMatcher.tokens(text)), tasks = (try? await runtime.store.openTasks()) ?? []
                if tasks.contains(where: { !tokens.isDisjoint(with: TaskMatcher.tokens($0.title)) }) { return nil }
                // "Saat baje utha" (got up at seven) sounds like an alarm to the task rules; lifelog reads only what is past.
            } else if let op = ops.first, op != .chat, op != .add || !LifelogCues.otherPart.matches(text) && !drafts.contains(where: { type($0).hasPrefix("sleep.") }), op != .query || drafts.allSatisfy({ $0["qty"] == .null }) { return nil }
            // "Running smoothly, what is next?"
            if x["advice_question"].bool || SpokenForms.plain(raw).question, drafts.allSatisfy({ $0["qty"] == .null && $0["approval"].string == "A" }) { return nil }
        }
        if sw.killSwitch { return say(Self.locked) }
        var rest: [String] = []
        if drafts.count < all.count { rest.append("The money I left out: tell me that on its own.") }
        if LifelogCues.otherPart.matches(text) { rest.append("Only the log part, though: tell me the rest on its own.") }
        else if let r = x["residue"].strings.first(where: { !LifelogCues.filler.matches($0) }) { rest.append(LifelogCues.health.matches(r) || HealthCue.matches(r) || spoken ? "I did not get all of it." : "I did not get \"\(LogWords.line(r))\".") }
        if x["advice_question"].bool { rest.append("I only log here and give no medical advice.") }
        let forVitalis = drafts.contains(where: Self.isVitalis) || x["residue"].strings.contains(where: HealthClauses.matches), plain = x["explicit"].bool || drafts.allSatisfy(Self.isCheckIn)
        // Sleep, mood, symptoms and medicine are Vitalis' alone: once it has the words nothing of them is kept or asked here.
        if drafts.contains(where: Self.isBody) {
            let to = await handOver(said ?? raw), left = drafts.filter { !Self.isBody($0) }
            let mine = to.got || to.first
            if mine, left.isEmpty || to.first {
                lock.withLock { onlyVitalis = runtime.turns }
                return say(to.got ? SuiteRouter.handedOver : to.lines.joined(separator: " "))
            }
            // Vitalis has been asked already, so a failure here must not hand the same words over again.
            do { return try await propose(mine ? left : drafts, x["utterance"], rest, handed: to, plain: plain) }
            catch { return say(([Self.away] + to.lines).joined(separator: " ")) }
        }
        return try await propose(drafts, x["utterance"], rest, forVitalis ? said ?? raw : nil, plain: plain)
    }

    /// Reads back, then asks. The entries wait in lifelog as drafts.
    private func propose(_ drafts: [JSON], _ utterance: JSON = .null, _ rest: [String] = [], _ said: String? = nil, handed to: Handed? = nil, plain: Bool = false) async throws -> RoutedReply {
        let b = try await log.propose(drafts, utterance: utterance), health = b.health
        var general = b.general
        // The same words within two minutes give the batch that was logged with them.
        if general.isEmpty, health.isEmpty, b.entries.contains(where: \.isLive) {
            let b = try await log.propose(drafts), ids = b.general.map(\.id)
            guard !ids.isEmpty else { return say("That is in the log already.") }
            lock.withLock { repeated = (b.id, ids, runtime.turns) }
            return say("That is in the log already. Say log it again to add it a second time.")
        }
        guard !b.id.isEmpty, !(general.isEmpty && health.isEmpty) else { throw LifelogError.unreachable }
        var lines: [String] = []
        let now = plain ? general.filter(\.isGeneral) : []
        if !now.isEmpty { lines.append(await store(b.id, now)); general.removeAll { now.contains($0) } }
        if !(general.isEmpty && health.isEmpty) { lock.withLock { open = (b.id, runtime.turns) }; newest() }
        if !general.isEmpty { lines.append(words.entries(general).firstCapital + ".") }
        if !health.isEmpty { lines.append(click(b)) }
        lines += rest
        var given = to
        if given == nil, let said { given = await handOver(said) }
        if let (l, got, first) = given {
            if got { _ = lock.withLock { handed.insert(b.id) } }
            lines = first ? l + lines : lines + l
        }
        guard !general.isEmpty else { return RoutedReply(lines: lines, privateInput: true) }
        let ids = general.map(\.id), id = b.id
        return ask(lines, "Shall I log \(ids.count == 1 ? "it" : ids.count == 2 ? "both" : "all \(ids.count)")", [id] + ids) { [self] c in await save(id, ids, c) }
    }

    /// Stores what was plainly said and reads it back.
    private func store(_ id: String, _ l: [LogEntry]) async -> String {
        let ids = l.map(\.id)
        guard let b = try? await log.commit(id, .statement, only: ids) else { return Self.unsure }
        let live = b.entries.filter { ids.contains($0.id) && $0.isLive }
        if !live.isEmpty { did(id) }
        if live.count == ids.count { return "Logged: \(words.entries(live))." }
        lock.withLock { repeated = (id, ids, runtime.turns) }
        return (live.isEmpty ? "That is" : "Logged: \(words.entries(live)). The rest is") + " in the log already. Say log it again to add it a second time."
    }

    // MARK: Vitalis

    private typealias Handed = (lines: [String], got: Bool, first: Bool)
    /// "Done with the planning for today", about a habit the user has named.
    static func isCheckIn(_ d: JSON) -> Bool { d["type"].string == "habit.custom" && ["kept", "slipped"].contains(d["attrs"]["kind"].string ?? "") && !LifelogCues.health.matches(d["attrs"]["name"].string ?? "") }
    static func isBody(_ d: JSON) -> Bool { let t = d["type"].string ?? ""; return ["sleep", "health", "mood", "energy"].contains { t == $0 || t.hasPrefix($0 + ".") } }
    static let withVitalis = "Vitalis has your words too. They wait there for your OK."
    static let noVitalis = "I could not reach Vitalis, so it did not get this. Open it and say it there."
    static let vitalisOff = "The link to Vitalis is switched off, so it did not get this."
    static let oldWords = "Vitalis still has your first words. Change or drop them there."
    /// Runs, food, sleep, mood and the body are for Vitalis as well.
    static func isVitalis(_ d: JSON) -> Bool { let t = d["type"].string ?? ""; return t.hasPrefix("exercise.") && t != "exercise.none" || LogWords.isHealth(d) }

    private func handOver(_ said: String) async -> Handed {
        guard let suite = runtime.routers.lazy.compactMap({ $0 as? SuiteRouter }).first, suite.healthRouting else { return ([], false, false) }
        let l = await suite.propose(HealthClauses.split(said)?.health ?? said).lines
        switch l.first {
        case SuiteRouter.handedOver: return ([Self.withVitalis], true, false)
        case SuiteRouter.unreachable: return ([Self.noVitalis], false, false)
        case SuiteRouter.linksOff: return ([Self.vitalisOff], false, false)
        default: return (l, false, true)
        }
    }
    private func passedOn(_ raw: String, to r: RoutedReply) async -> RoutedReply {
        guard let part = HealthClauses.split(raw)?.health else { return r }
        let (l, _, first) = await handOver(part)
        var r = r; r.lines = first ? l + r.lines : r.lines + l
        return r
    }
    /// Health that lifelog cannot read is Vitalis' alone. The turn ends here either way: nothing of such a sentence goes on to a model.
    private func kept(_ raw: String) async -> RoutedReply {
        guard let suite = runtime.routers.lazy.compactMap({ $0 as? SuiteRouter }).first, suite.healthRouting, let part = HealthClauses.split(raw) else { return say(Self.kept) }
        var r = await suite.propose(part.health)
        if part.rest != nil { r.lines.append(SuiteRouter.partLeft) }
        return r
    }

    /// Puts the health entries of a batch on a card. Only the count is a line of the reply; what they are stands on the card.
    private func click(_ b: LogBatch) -> String {
        let n = b.health.count, what = n == 1 ? "One health entry waits" : "\(n) health entries wait"
        guard let cards = TurnApprovals.current else { return "\(what) for you: run jarvisctl lifelog approve on this Mac." }
        TurnReport.current?.hush = true
        let id = b.id, ids = b.health.map(\.id)
        cards.add(RoutedApproval(preview: "Log " + words.entries(b.health), digest: ["lifelog", id] + ids, tool: "lifelog.health", origin: Self.origin, isHealth: true) { [self] in await save(id, ids, .click) })
        return "\(what) for your click on screen."
    }

    private func waiting() async -> RoutedReply {
        guard let l = try? await log.waiting() else { return say(Self.away) }
        guard !l.isEmpty else { return say("Nothing is waiting in the life log.") }
        let lines = l.prefix(5).map(click)
        return say(l.count == 1 ? lines[0] : "\(l.map(\.health.count).reduce(0, +)) health entries wait for \(TurnApprovals.current == nil ? "you: run jarvisctl lifelog approve on this Mac" : "your click on screen")." + (l.count > 5 && TurnApprovals.current != nil ? " Only the first 5 cards are there now: ask again after those." : ""))
    }

    private func save(_ id: String, _ ids: [String], _ channel: LogApproval, again: Bool = false) async -> String {
        guard !switches().killSwitch else { return Self.locked }
        do {
            let b = try await log.commit(id, channel, only: ids, again: again), n = b.entries.filter { ids.contains($0.id) && $0.isLive }.count
            if n > 0 { did(id) }
            guard n < ids.count else { return n == 1 ? "Logged." : "Logged all \(n)." }
            if b.duplicates > 0 {
                lock.withLock { repeated = (id, ids, runtime.turns) }
                return (n == 0 ? "That is" : "Logged \(n). The rest is") + " in the log already. Say log it again to add it a second time."
            }
            return n == 0 ? "That is no longer waiting, so I logged nothing." : "Logged \(n) of \(ids.count)."
        } catch LifelogError.refused { return "That is no longer waiting, so I logged nothing." } catch { return Self.unsure }
    }

    // MARK: questions

    /// "How much did I work yesterday": lifelog reads the week when the verb is not one it knows, and seven hours of two days are no answer.
    private func oneDay(_ q: JSON, _ text: String) -> JSON {
        let days = Rx(#"\b(today|yesterday|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b"#).all(text)
        guard days.count == 1, !Rx(#"\b(?:since|until|till|up to|from|before|week|month|including|counting|except|longest|most)\b"#).matches(text), q["parts"].list.isEmpty, ["sum", "days", "count_days"].contains(q["metric"].string ?? ""), q["from"].string != nil else { return q }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = runtime.options.timeZone; f.dateFormat = "yyyy-MM-dd"
        var cal = Calendar(identifier: .gregorian); cal.timeZone = runtime.options.timeZone
        let said = days[0].lowercased(), names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let back = said == "today" ? 0 : said == "yesterday" ? 1 : ((cal.component(.weekday, from: now) - 1 - (names.firstIndex(of: said) ?? 0) + 7) % 7)
        let far = back == 0 && said != "today" ? 7 : back
        let day = JSON.string(f.string(from: cal.date(byAdding: .day, value: -far, to: now) ?? now))
        return .object(q.object.merging(["from": day, "to": day]) { _, n in n })
    }
    private func answer(_ q: JSON) async throws -> RoutedReply {
        if q["metric"].string == "scorecard" { return try await scores(q) }
        let health = LogWords.isHealth(q)
        if health, spoken, !switches().speaksHealth { return say(Self.onScreen) }
        let r = try await log.answer(q)
        if health, !switches().speaksHealth { TurnReport.current?.hush = true }
        // Vitalis has had these since it takes the words itself.
        return say(words.answer(q, r), Self.isBody(q) && runtime.routers.contains { ($0 as? SuiteRouter)?.healthRouting == true } ? "What you say about sleep, mood and medicine is kept in Vitalis." : "")
    }

    static let onlyShown = "The ones about food, drink and sleep I only show on screen."
    /// "How am I doing on my habits": aloud only what is not health.
    private func scores(_ q: JSON) async throws -> RoutedReply {
        let r = try await log.answer(q), s = words.scores(r)
        if s.health > 0, switches().speaksHealth { return say(words.answer(q, r)) }
        if s.health == 0 { return say(s.general.isEmpty ? "You have no habits or rules in the life log yet." : s.general.joined(separator: " ")) }
        if spoken { return s.general.isEmpty ? say(Self.onScreen) : say(s.general.joined(separator: " "), Self.onlyShown) }
        TurnReport.current?.hush = true
        return say(words.answer(q, r))
    }
    /// Whether anything about work was logged today. nil: switched off, or no answer.
    func workedToday() async -> Bool? {
        guard switches().lifelog, !switches().killSwitch else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = runtime.options.timeZone; f.dateFormat = "yyyy-MM-dd"
        let day = JSON.string(f.string(from: now))
        return try? await (log.answer(.object(["metric": "sum", "type": "work.*", "unit": "min", "from": day, "to": day]))["logged_days"].number ?? 0) > 0
    }
    /// Hours, runs and habits of this week, worded here and never given to a model. The rest of the answer is whoever's it was before.
    private func week(_ raw: String, hoursOnly: Bool) async -> RoutedReply? {
        var cal = Calendar(identifier: .iso8601); cal.timeZone = runtime.options.timeZone
        guard let monday = cal.dateInterval(of: .weekOfYear, for: now)?.start else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = runtime.options.timeZone; f.dateFormat = "yyyy-MM-dd"
        let span: [String: JSON] = ["from": .string(f.string(from: monday)), "to": .string(f.string(from: now))]
        func q(_ d: [String: JSON]) -> JSON { .object(span.merging(d) { _, b in b }) }
        let work = q(["metric": "sum", "type": "work.*", "unit": "min"]), runs = q(["metric": "days", "type": "exercise.run"]), card = q(["metric": "scorecard"])
        guard let r = try? await log.answer(.object(["metric": "multi", "parts": .list(hoursOnly ? [work] : [work, runs, card])])) else { return nil }
        let p = r["parts"].list
        guard p.count == (hoursOnly ? 1 : 3) else { return nil }
        var lines: [String] = []
        if p[0]["logged_days"].number ?? 0 > 0 { lines.append(words.answer(work, p[0]).replacingOccurrences(of: "Work: ", with: "Work logged this week: ")) }
        if !hoursOnly {
            var s = words.scores(p[2])
            if !p[1]["dates"].list.isEmpty {
                // With a habit about runs its own line says how many; the distance goes with it.
                if let i = p[2]["scorecard"].list.filter({ !LogWords.isHealth(.object(["type": $0["type"]])) }).firstIndex(where: { $0["type"].string == "exercise.run" }), i < s.general.count {
                    if let km = p[1]["total_km"].number, km > 0 { s.general[i] = s.general[i].dropLast() + ", \(LogWords.plain(km)) km in all." }
                } else { lines.append(words.answer(runs, p[1])) }
            }
            lines += s.general
            if s.health > 0 { lines.append(Self.onlyShown) }
        }
        guard !lines.isEmpty else { return nil }
        var reply = RoutedReply(lines: [lines.joined(separator: " ")], privateInput: true); reply.rest = raw
        return reply
    }
    /// "Did that get saved?", from what lifelog holds and not from memory.
    private func saved(_ mine: Held?) async -> RoutedReply? {
        guard let b = try? await lastBatch() else { return nil }
        let live = b.entries.filter(\.isLive).count, health = b.health.count, general = b.general.count
        if general > 0, let mine { hold(mine.ask) }      // the question stands
        lock.withLock { if open?.id == b.id { open = (b.id, runtime.turns) }; if acted?.batch == b.id { acted?.turn = runtime.turns } }
        var l: [String] = []
        if live > 0 { l.append(live == 1 && general + health == 0 ? "Yes, it is in the life log." : "\(live) of \(b.entries.count) are in the life log.") }
        if general > 0 { l.append("Not in the life log yet: \(general == 1 ? "it waits" : "\(general) entries wait") for your yes.") }
        if health > 0 { l.append("\(health == 1 ? "One health entry waits" : "\(health) health entries wait") for your click.") }
        if lock.withLock({ handed.contains(b.id) }) { l.append(Self.withVitalis) }
        return l.isEmpty ? say("No. Nothing of that is in the life log.") : say(l.joined(separator: " "), asks: false)
    }

    /// The answer to a question of this desk, read together with the sentence it was about.
    private func answered(_ first: String, _ guess: String?, _ text: String, _ op: IntentOp?, _ sw: SuiteSwitches) async throws -> RoutedReply? {
        if op == .deny { return say("Okay, I did not log that.") }
        guard op == .confirm || op == .chat || op == nil, text.split(separator: " ").count <= 10, let more = op == .confirm ? guess : Self.meant(text) ?? text else { return nil }
        for s in ["\(first) no wait \(more)", "\(first) \(more)", "\(first), \(more)"] {
            var x = try await log.read(s, spoken: spoken)
            // "Five" with nothing else: lifelog proposes the unit the user has just used.
            if let n = x["clarify"]["guess"]["qty"].number, let u = x["clarify"]["guess"]["unit"].string { x = try await log.read("\(first) no wait \(LogWords.plain(n)) \(u)", spoken: spoken) }
            if x["behaviour"].string == "log", let r = try await entries(x, s, s, [.chat], true, sw, words: "\(first), \(text)") { return r }
        }
        // Not to be taken for a correction of what was logged before.
        return LifelogCues.corrects.matches(text) || LifelogCues.amount.matches(text) ? say("I still could not read that, so I logged nothing. Please say the whole thing again.") : nil
    }
    /// "No wait, 6k", "I meant 6k", "6k": the new words alone.
    private static func meant(_ text: String) -> String? {
        if case .to(let x, _, _)? = Correction.parse(text) { return x }
        return LifelogCues.amount.matches(text) ? text : nil
    }
    private var isOpen: Bool { lock.withLock { open?.turn == runtime.turns - 1 } }

    // MARK: corrections

    private func lastBatch() async throws -> LogBatch? {
        guard let id = lock.withLock({ newestBatch }) else { return nil }
        return try await log.batch(id)
    }
    /// The batch that "undo" means now. Call with the lock held.
    private var newestBatch: String? {
        if onlyVitalis == runtime.turns - 1 { return nil }
        if let open, open.turn == runtime.turns - 1 { return open.id }
        return acted.flatMap { now.timeIntervalSince($0.at) < 600 && $0.mark == others && !changedSince($0.at) ? $0.batch : nil }
    }
    private var isNewest: Bool { lock.withLock { newestBatch != nil } }
    /// Ends what still waits in a batch, and nothing that is logged: undoing a batch takes its saved entries back too. What fails here runs out by itself.
    private func drop(_ b: LogBatch) async {
        if b.entries.contains(where: \.isLive) { for e in b.entries where e.isDraft { try? await log.remove(e.id) } } else { try? await log.undo(b.id) }
    }
    private var others: WriteMark { LastElsewhere.files(runtime) }
    private func changedSince(_ d: Date) -> Bool { LastElsewhere.changed(runtime, since: d) }
    /// The log is what changed last: "undo" must not reach a setting, a reminder or anything else that is older.
    private func newest() { TurnWiring.elsewhere(on: runtime)?.clear(); TurnWiring.dialogue(on: runtime)?.dialogue.othersActed() }
    private func did(_ batch: String, fixed: String? = nil) { let a = Acted(batch: batch, at: now, mark: others, entry: fixed, turn: runtime.turns); lock.withLock { acted = a; open = nil; ruled = nil }; newest() }
    /// Something else was changed by a card: "undo" means that now.
    func othersActed() { lock.withLock { acted = nil; open = nil; ruled = nil } }
    /// The sentence corrects what this desk has just read back, so its cards are out of date.
    func corrects(_ text: String) -> Bool { lock.withLock { open?.turn == runtime.turns } && Correction.parse(SpokenForms.plain(text).text) != nil }

    /// An entry of the last days that the sentence names: "delete the run from Monday".
    private func older(_ raw: String, _ text: String, _ sw: SuiteSwitches) async throws -> RoutedReply? {
        var l = Array(try await log.entries(days: 8).suffix(30)), raw = raw
        if let g = LifelogCues.removesOn.groups(text), let day = g[1]?.lowercased(), let what = g[2] {
            l = l.filter { words.day($0.date).lowercased() == day }; raw = "remove the " + what
        }
        guard !l.isEmpty else { return nil }
        let x = try await log.read(raw, spoken: spoken, prior: l.map(\.json))
        guard x["behaviour"].string == "correct", !x["ops"].list.contains(where: { $0["op"].string == "undo" }) else { return nil }
        return try await correct(x["ops"].list, l, nil, sw)
    }

    private func correct(_ ops: [JSON], _ prior: [LogEntry], _ base: LogBatch?, _ sw: SuiteSwitches) async throws -> RoutedReply? {
        guard var r = try await corrected(ops, prior, base, sw) else { return nil }
        // Vitalis keeps what it was given until the user decides there.
        if let id = base?.id, lock.withLock({ () -> Bool in
            guard handed.contains(id) else { return false }
            if let new = acted?.batch { handed.insert(new) }
            return true
        }), r.lines != [Self.locked] { r.lines.insert(Self.oldWords, at: r.asksBack ? max(0, r.lines.count - 1) : r.lines.count) }
        return r
    }
    private func corrected(_ ops: [JSON], _ prior: [LogEntry], _ base: LogBatch?, _ sw: SuiteSwitches) async throws -> RoutedReply? {
        guard let op = ops.first else { return nil }
        if sw.killSwitch { return say(Self.locked) }
        let target = op["prior_index"].number.flatMap { prior.indices.contains(Int($0)) ? prior[Int($0)] : nil }
        if op["op"].string == "undo" {
            guard let base else { return nil }
            let fixed = lock.withLock { acted?.batch == base.id ? acted?.entry : nil }
            try await log.undo(base.id)
            lock.withLock { acted = nil; open = nil }
            if let fixed {
                guard let e = try? await log.entries(days: 400).first(where: { $0.id == fixed }), !e.isHealth else { return say("Taken back. The entry is as it was before.") }
                return say("Taken back. It is \(words.entries([e])) again.")
            }
            let live = base.entries.filter(\.isLive)
            return say(live.isEmpty ? "Okay, I did not log that." : live.contains(where: \.isHealth) ? "Taken back: \(live.count == 1 ? "the last entry" : "the last \(live.count) entries")." : "Taken back: \(words.entries(live)).")
        }
        guard ops.count == 1, let e = target else { return say("Please correct one entry at a time.") }
        let remove = op["op"].string == "delete", new = op["entry"]
        guard remove || !new.object.isEmpty else { return nil }
        if e.isDraft, let base {
            // Not saved yet: the proposal is made again with the change in it.
            var drafts = base.entries.filter(\.isDraft).map(\.json)
            guard let i = drafts.firstIndex(where: { $0["id"].string == e.id }) else { return nil }
            if remove { drafts.remove(at: i) } else { drafts[i] = .object(new.object.filter { ["type", "date", "qty", "unit", "attrs", "at"].contains($0.key) }) }
            let r = drafts.isEmpty ? say("Okay, I did not log that.") : try await propose(drafts)
            if drafts.isEmpty { lock.withLock { open = nil } }
            await drop(base)
            if let id = lock.withLock({ open?.id }), lock.withLock({ handed.contains(base.id) }) { _ = lock.withLock { handed.insert(id) } }
            return r
        }
        let id = e.id
        if remove {
            let what = e.isHealth ? "that health entry" : words.entries([e])
            return ask([], "Shall I delete \(what)", ["delete", id]) { [self] _ in
                do { try await log.remove(id); lock.withLock { acted = nil }; TurnWiring.elsewhere(on: runtime)?.note { LastElsewhere.deleted }; return "Deleted from the log." } catch LifelogError.refused { return "That entry is no longer there." } catch { return Self.unsure }
            }
        }
        var c: [String: JSON] = [:]
        for k in ["type", "date", "qty", "unit", "attrs", "at"] where new[k] != e.json[k] && new.object[k] != nil { c[k] = new[k] }
        guard !c.isEmpty else { return say("It is in the log like that already.") }
        let changes = c, after = LogEntry(new)
        @Sendable func change(_ channel: LogApproval) async -> String {
            guard !switches().killSwitch else { return Self.locked }
            do { let b = try await log.correct(id, changes, channel); did(b.id, fixed: id); return channel == .statement ? "Changed to \(words.entries([after]))." : "Corrected." }
            catch LifelogError.refused { return "I could not change that entry." } catch { return Self.unsure }
        }
        if e.isHealth || after.isHealth {
            guard let cards = TurnApprovals.current else { return say("Correcting a health entry needs a click in the app.") }
            TurnReport.current?.hush = true
            cards.add(RoutedApproval(preview: "Change to " + words.entries([after]), digest: ["lifelog", "change", id, "\(changes.keys.sorted())", words.entry(after)], tool: "lifelog.health", origin: Self.origin, isHealth: true) { await change(.click) })
            return say("The correction waits for your click on screen.")
        }
        if e.isGeneral, after.type == e.type { return say(await change(.statement)) }
        return ask([], "Shall I change it to \(words.entries([after]))", ["change", id, words.entries([after])]) { await change($0) }
    }

    // MARK: rules of the user

    private func rule(_ spec: JSON, _ raw: String, _ sw: SuiteSwitches) -> RoutedReply {
        if sw.killSwitch { return say(Self.locked) }
        let name = LogWords.line(spec["text"].string ?? raw)
        return ask([], "Shall I keep the rule \"\(name)\"", ["rule", name]) { [self] _ in
            do { try await log.addRule(spec["text"].string == nil ? .object(spec.object.merging(["text": .string(name)]) { a, _ in a }) : spec); return "The rule is kept. Ask how you are doing with your rules any time." }
            catch LifelogError.refused { return "The life log does not take that rule." } catch { return Self.unsure }
        }
    }

    private func keep(_ spec: JSON, _ raw: String, _ sw: SuiteSwitches) async -> RoutedReply {
        if sw.killSwitch { return say(Self.locked) }
        let name = LogWords.line(spec["text"].string ?? raw)
        do {
            if try await log.rules().contains(where: { $0["status"].string == "active" && $0["text"].string?.lowercased() == name.lowercased() }) { return say("I keep that one already: \(name).") }
            if let id = try await log.addRule(.object(spec.object.merging(["text": .string(name)]) { a, _ in a })) { didRule(id, name, back: "retired") }
            return say("I keep it as a habit: \(name). Say undo to drop it.")
        } catch LifelogError.refused { return say("The life log does not take that habit.") } catch { return say(Self.unsure) }
    }
    private func stop(_ spec: JSON, _ sw: SuiteSwitches) -> RoutedReply? {
        guard let id = spec["id"].string, !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) }) else { return nil }
        if sw.killSwitch { return say(Self.locked) }
        let name = LogWords.line(spec["text"].string ?? "that habit")
        return ask([], "Shall I stop tracking \"\(name)\"", ["stop", id]) { [self] _ in
            do { try await log.setRule(id, "retired"); didRule(id, name, back: "active"); return "Stopped. What you logged for it stays. Say undo to bring it back." }
            catch LifelogError.refused { return "That habit is no longer there." } catch { return Self.unsure }
        }
    }
    private func didRule(_ id: String, _ name: String, back: String) { let r = (id, name, back, now, others); lock.withLock { ruled = r; acted = nil; open = nil }; newest() }
    /// "Undo", when a habit was the last thing that changed.
    private func unruled(_ sw: SuiteSwitches) async -> RoutedReply? {
        guard let r = lock.withLock({ open == nil ? ruled : nil }), now.timeIntervalSince(r.at) < 600, r.mark == others, !changedSince(r.at) else { return nil }
        if sw.killSwitch { return say(Self.locked) }
        do { try await log.setRule(r.id, r.back) } catch { return say(Self.unsure) }
        lock.withLock { ruled = nil }
        return say(r.back == "active" ? "I track it again: \(r.name)." : "Dropped: \(r.name).")
    }

    // MARK: the model's part

    static let noAnswer = "The life log has no answer to that."
    /// Asked for every turn of the model.
    var tools: [ToolSpec] { let s = switches(); return !s.lifelog ? [] : s.lifelogModel ? [ToolCatalog.lifeQuery, ToolCatalog.lifeAdd] : [ToolCatalog.lifeQuery] }
    /// What `log_query` may ask: closed choices of general things, worded by code.
    func look(_ type: String, _ measure: String, from: Date, to: Date) async -> RoutedReply? {
        guard switches().lifelog, !LogWords.isHealth(.object(["type": .string(type)])) else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = runtime.options.timeZone; f.dateFormat = "yyyy-MM-dd"
        var q: [String: JSON] = ["metric": .string(measure), "type": .string(type), "from": .string(f.string(from: from)), "to": .string(f.string(from: to))]
        if measure == "sum" { q["unit"] = .string(["exercise.run", "exercise.walk", "exercise.cycle"].contains(type) ? "km" : "min") }
        return try? await answer(.object(q))
    }
    /// What `log_add` may propose: the model points at the user's words, lifelog reads the number out of them, and the user says yes.
    func add(_ type: String, words said: String, amount: String?, in raw: String) async -> RoutedReply? {
        let sw = switches()
        guard sw.lifelog, sw.lifelogModel, !LogWords.isHealth(.object(["type": .string(type)])), let whole = raw.span(of: said) else { return nil }
        if sw.killSwitch { return say(Self.locked) }
        var c: [String: JSON] = ["type": .string(type), "date_ref": .string(Self.day(in: raw)), "text_span": whole, "confidence": .number(0.7)]
        if let amount { guard let s = raw.span(of: amount) else { return nil }; c["qty_span"] = s }
        guard let x = try? await log.normalise(raw, c), !x["drafts"].list.isEmpty, x["behaviour"].string == "log" else { return nil }
        // The model only points: what goes on are the characters of the user's sentence.
        let mine = x["drafts"].list.contains(where: Self.isVitalis) ? raw.range(of: said, options: .caseInsensitive).map { String(raw[$0]) } : nil
        return try? await propose(x["drafts"].list, x["utterance"], [], mine)
    }
    /// The day comes from the user's words, never from the model.
    static func day(in raw: String) -> String {
        let l = raw.lowercased()
        if Rx(#"\b(?:yesterday|last night)\b"#).matches(l) { return Rx(#"\bday before yesterday\b"#).matches(l) ? "day_before" : "yesterday" }
        return Rx(#"\b((?:mon|tues|wednes|thurs|fri|satur|sun)day)\b"#).groups(l)?[1] ?? "today"
    }

    // MARK: asking

    private func hold(_ a: Ask) { lock.withLock { held = Held(ask: a, turn: runtime.turns, channel: TurnChannel.current) } }
    /// One yes. Spoken in the app it is judged by the approval rules there (window, echo, lock screen); elsewhere the very next sentence answers.
    private func ask(_ lines: [String], _ question: String, _ digest: [String], _ go: @escaping @Sendable (LogApproval) async -> String) -> RoutedReply {
        let switches = switches
        // Locked down between the question and the yes: nothing is written.
        let run: @Sendable (LogApproval) async -> String = { switches().killSwitch ? Self.locked : await go($0) }
        if spoken, let cards = TurnApprovals.current {
            cards.add(RoutedApproval(preview: question, digest: ["lifelog"] + digest, tool: "focus_guard.log_life", origin: Self.origin) { await run(.spokenYes) })
            return RoutedReply(lines: lines, privateInput: true)
        }
        let channel: LogApproval = spoken ? .spokenYes : .typedYes
        hold(.yes({ await run(channel) }, no: digest.first == "stop" ? "Okay, I still track it." : "Okay, I did not log that."))
        return RoutedReply(lines: lines + [question + "?"], privateInput: true, asksBack: true)
    }
}

private extension String {
    var firstCapital: String { prefix(1).uppercased() + dropFirst() }
    /// Where `part` stands, in characters as Python counts them. nil when it does not, or stands there twice.
    func span(of part: String) -> JSON? {
        guard !part.isEmpty, let r = range(of: part, options: .caseInsensitive), range(of: part, options: .caseInsensitive, range: r.upperBound..<endIndex) == nil else { return nil }
        let a = unicodeScalars.distance(from: unicodeScalars.startIndex, to: r.lowerBound), n = unicodeScalars.distance(from: r.lowerBound, to: r.upperBound)
        return .list([.number(Double(a)), .number(Double(a + n))])
    }
}
