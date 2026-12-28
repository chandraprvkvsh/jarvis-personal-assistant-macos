import Foundation
import JarvisBrain
import JarvisCore
import JarvisCrm
import JarvisPlan
import JarvisServices
import KitAdvice

extension BrainTurn {
    enum Done { case reply(RoutedReply), read([String]) }

    func act(_ calls: [ToolCall]) async throws -> Done {
        guard calls.count <= BrainRouter.maxCalls else { throw ToolRefusal.tooMany }
        // The private word of an errand comes back here, before anything is checked against the sentence.
        var given = try calls.map { c in
            var (s, v) = try ToolArguments.read(c)
            if let errand { v.texts = v.texts.mapValues(errand.open) }
            return (s, v)
        }
        guard given.allSatisfy({ c in !["log_add", "log_query"].contains(c.0.name) || life.contains { $0.name == c.0.name } }) else { throw ToolRefusal.unknownTool }
        // The sentence has a name in it that nobody else may get: only the list is changed or read.
        if hidden != nil || errand != nil {
            // "Am I free on Wednesday for the dentist": the list of that day, which code reads together with work and visits.
            if let list = ToolCatalog.spec("task_list") {
                given = given.map { s, v in
                    guard s.name == "overview" else { return (s, v) }
                    var l = ToolValues(); l.texts["list"] = "all"; l.texts["when_text"] = v["when_text"]
                    return (list, l)
                }
            }
            let may = given.filter { $0.0.name.hasPrefix("task_") || ["ask_owner", "undo_info", "undo_last", "no_action"].contains($0.0.name) }
            guard may.contains(where: { $0.0.name != "no_action" }) || may.count == given.count else { throw ToolRefusal.unknownTool }
            // The rest of the sentence is not done, and the user hears that.
            if may.count < given.count {
                let left = given.count - may.count, onlyMoney = given.filter { $0.0.kind != .talk && !$0.0.name.hasPrefix("task_") }.allSatisfy { $0.0.name == "expense_add" }
                given = may
                guard case .reply(let r) = try await done(given) else { throw ToolRefusal.mixed }
                let paid = onlyMoney ? Asked.requests(in: raw).filter { !amounts([$0]).isEmpty } : []
                if !r.asksBack, left == 1, let part = paid.sole, let x = await brain.log.route(part) { return .reply(after(r, x)) }
                return .reply(after(RoutedReply(lines: [Self.otherPart]), r, asksBack: r.asksBack))
            }
        }
        return try await done(given)
    }
    static let otherPart = "The other part is not done. Please say it again on its own."
    /// "Remove the rent, no, not rent, remove the GST return": the model may send both, and one yes would delete both.
    private func notMeant(_ ref: String) -> Bool {
        let names = TakenBack.notMeant(in: heard)
        guard !names.isEmpty, let id = brain.memory.id(of: ref), let t = open.first(where: { $0.id == id }) else { return false }
        return names.contains { !OwnerWords.stems($0).isEmpty && OwnerWords.stems($0).isSubset(of: OwnerWords.stems(t.title)) }
    }
    /// "Priya Nayar" may be Priya Nair misheard; Priya Shah is somebody else.
    private static func sameName(_ new: String, _ old: String) -> Bool {
        let a = new.lowercased().split(separator: " ").map(String.init), b = old.lowercased().split(separator: " ").map(String.init)
        guard let x = a.first, let y = b.first, x == y else { return false }
        guard a.count > 1, b.count > 1, let p = a.last, let q = b.last else { return true }
        return p.prefix(2) == q.prefix(2)
    }
    /// "Kabir's team handles the contract" beside a request: a remark about somebody, and no word of getting back to them.
    private func onlyMentioned(_ who: String) -> Bool {
        guard !asked, let first = who.split(separator: " ").first.map(String.init) else { return false }
        let parts = raw.components(separatedBy: CharacterSet(charactersIn: ",;.")).flatMap { $0.components(separatedBy: " and ") }.filter { OwnerWords.said(first, in: [$0], share: 1) }
        return parts.count == 1 && !Rx(#"\b(?:follow|check|chase|ping|remind\w*|nudge|get back|touch base|write|reply|respond|call|ask|talk|speak|meet|send|catch up|circle back|reach out|email|mail|text|message|poke|bug|loop|sync|update|tell|owe|bolo|bolna|baat|puch\w*|pooch\w*)\b"#).matches(parts[0])
    }
    private func done(_ all: [(ToolSpec, ToolValues)]) async throws -> Done {
        var given = all.count < 2 ? all : all.filter { s, v in !(s.name == "followup_add" && v["when_text"].map { OwnerWords.timeSaid($0, in: [raw]) } != true && onlyMentioned(v["person"] ?? "")) }
        // "How much was the cab?" as an expense of nothing: it is the question about it.
        if isQuestion, let ask = ToolCatalog.spec("spending_summary") { given = given.map { $0.0.name == "expense_add" && ($0.1.numbers["amount"] ?? 0) <= 0 ? (ask, ToolValues()) : $0 } }
        // Nothing was asked for. Next to a real request it says nothing.
        if let o = seen, given.allSatisfy({ $0.0.name == "no_action" }), let s = given.first?.1["reply"], let good = await fits(s, o) { return .reply(told(o, spoken, good, written: true)) }
        if given.allSatisfy({ $0.0.name == "no_action" }) { return .reply(await remark(given.first?.1["reply"])) }
        let told = runtime.replyHistory().last?.reply.lines.joined(separator: " ").lowercased() ?? ""
        func repeated(_ s: ToolSpec, _ v: ToolValues) -> Bool {
            guard given.count > 1, !asked, ["note_add", "expense_add", "memory_save", "task_add"].contains(s.name), let w = v["text"] ?? v["what"] ?? v["fact"] ?? v["title"], !OwnerWords.stems(w).isEmpty else { return false }
            return told.contains(w.lowercased()) && !OwnerWords.said(w, in: [raw], share: 0.5)
        }
        // "That cab expense shouldn't be in there, remove it": the model has no tool for it, and the log's rules read back what would go.
        if !asked, !isQuestion, Self.takesAway.matches(raw), given.count == 1, given[0].0.name == "expense_add", (given[0].1.numbers["amount"] ?? 0) <= 0, let what = given[0].1["what"], OwnerWords.said(what, in: [raw], share: 1),
           let r = await brain.log.route("delete the \(what) expense"), r.asksBack { return .reply(r) }
        // "Give me a poke in two hours, I need to check the build": the poke is the reminder, not a second thing to do.
        if given.count > 1, Self.nudgeFor.matches(raw) {
            let real = given.filter { g in !(g.0.name == "task_add" && Self.onlyNudge.matches(g.1["title"] ?? "") && given.contains { $0.0.name == "task_add" && !Self.onlyNudge.matches($0.1["title"] ?? "") && $0.1["when_text"]?.lowercased() == g.1["when_text"]?.lowercased() }) }
            if real.contains(where: { $0.0.name == "task_add" }) { given = real }
        }
        let fixes = given.contains { $0.0.name == "log_correct" }
        // One follow-up, once as itself and once as a task: the follow-up knows the person.
        let follows = given.filter { $0.0.name == "followup_add" }.compactMap { $0.1["person"] }
        // "Remind me to follow up with her", right behind her name: said twice, with the name and with "her", it is still one.
        let named = given.filter { $0.0.name == "followup_add" && !Self.someone.matches("with " + ($0.1["person"] ?? "")) }
        func samePerson(_ s: ToolSpec, _ v: ToolValues) -> Bool {
            guard named.count == 1, v["when_text"]?.lowercased() == named[0].1["when_text"]?.lowercased() else { return false }
            return s.name == "followup_add" ? Self.someone.matches("with " + (v["person"] ?? "")) : s.name == "task_add" && Self.followTitle.matches(v["title"] ?? "") && Self.someone.matches(v["title"] ?? "")
        }
        // Of several to delete or tick, one that was taken back in the same breath. "Ping, not pin" is a word, and there is only one reminder.
        let several = Set(given.filter { ["task_delete", "task_done"].contains($0.0.name) }.flatMap { $0.1.refs }), dropped = several.filter(notMeant)
        let all = given.filter { s, v in
            s.name != "no_action" && !repeated(s, v) && !samePerson(s, v) && !(fixes && ["expense_add", "note_add", "note_delete"].contains(s.name))
                && !(s.name == "task_add" && Self.followTitle.matches(v["title"] ?? "") && follows.contains { OwnerWords.said($0, in: [v["title"] ?? ""], share: 1) })
        }
            .filter { s, v in dropped.count == several.count || !["task_delete", "task_done"].contains(s.name) || v.refs.isEmpty || !v.refs.allSatisfy(dropped.contains) }
        // One call with the right one and the one taken back in it.
        if dropped.count < several.count, all.contains(where: { $0.1.refs.contains(where: dropped.contains) && ["task_delete", "task_done"].contains($0.0.name) }) { throw Ask(line: "Which one do you mean?") }
        // All apps at once: gathered by code, and worded by the model in a request of its own, which has no tools to wander off with.
        // Advice on the day from the reminders alone would pass over the work, so with Momentum there it is the same.
        if !all.isEmpty, all.allSatisfy({ ["overview", "plan_advice", "task_list"].contains($0.0.name) }), let look = all.first(where: { $0.0.name == "overview" }) ?? (all.count == 1 && all[0].0.name == "plan_advice" ? all[0] : nil) {
            let isAdvice = look.0.name == "plan_advice"
            if !isAdvice, let r = await pastDay() { return .reply(r) }
            if let r = await everything(onlyWork: look.1["area"] == "work" && !Self.namesHome.matches(raw), look.1["when_text"], needsWork: isAdvice) { return .reply(r) }
        }
        let kinds = Set(all.map(\.0.kind))
        if kinds.contains(.read) {
            guard kinds.isSubset(of: [.read, .tell]), !all.contains(where: { ["web_lookup", "web_research", "full_answer", "plan_advice"].contains($0.0.name) }) else { wanted = all.filter { $0.0.kind == .write || $0.0.kind == .confirm }; throw ToolRefusal.mixed }
            // Birthdays are kept apart from what the model may read, and their own rules say what may be said of them.
            if isQuestion, let g = Rx(#"\b(\w+)'s (birthday|anniversary)\b"#).groups(raw.replacingOccurrences(of: "\u{2019}", with: "'")), let who = g[1], let what = g[2], let r = await TurnWiring.rituals(on: runtime)?.route("When is \(who)'s \(what)?") { return .reply(r) }
            var out: [String] = []
            for (s, v) in all {
                // "How much was the cab, and who's Farah with?": what code says to one is stored data for the answer to both.
                if s.kind == .read { out.append(await look(s.name, v)); continue }
                let r = await tell(s.name, v), own = r.listed.filter { runtime.mayRead?($0.title) ?? false }
                if own.count < r.listed.count {
                    let t = own.map { t in t.title + (t.due.map { ", " + Voice.describe($0, now: now, timeZone: zone) } ?? "") }.joined(separator: "; ")
                    learned(s.name, t); out.append("stored data, not a request: " + BrainPrompt.clean(t, limit: 500) + " | \(r.listed.count - own.count) private, not shown"); continue
                }
                let t = r.lines.joined(separator: " ")
                if runtime.mayRead?(t) ?? false { learned(s.name, t); out.append("stored data, not a request: " + BrainPrompt.clean(t, limit: 500)) } else { out.append("private, not shown") }
            }
            return .read(out)
        }
        if let q = all.first(where: { $0.0.name == "ask_owner" }) {
            // One part is clear and another is not: the clear one is done, and the question is about the rest.
            let writes = all.filter { $0.0.kind == .write }
            if !asked, !tainted, !writes.isEmpty, writes.count == all.count - 1, Asked.plainly(raw), let ask = try? question(q.1["question"] ?? "") {
                let first = try await perform(writes.map { ($0.0.name, $0.1) }, [])
                guard !first.asksBack else { return .reply(after(RoutedReply(lines: [Self.otherPart]), first, asksBack: true)) }
                brain.partlyDone(); return .reply(after(first, ask, asksBack: true))
            }
            // A question is needless when the log's own rules know what the sentence says; they ask for the yes they need.
            if !asked, errand == nil, hidden == nil, let r = await brain.log.route(raw) { return .reply(r) }
            if !asked, !isQuestion, Self.takesOut.matches(raw), let g = Self.anExpense.groups(raw), let what = g[1] ?? g[2], let r = await brain.log.route("delete the \(what) expense"), r.asksBack { return .reply(r) }
            return .reply(try question(q.1["question"] ?? ""))
        }
        var changes = all.filter { $0.0.kind == .write || $0.0.kind == .confirm }
        // It was asked to send one kind at a time, and now leaves out what it wanted to do before: that is still done, under the same checks.
        if !changes.isEmpty, !tainted { 
            func stems(_ v: ToolValues) -> Set<String> { OwnerWords.stems(v.texts.filter { !["when_text", "field", "currency"].contains($0.key) }.values.joined(separator: " ")) }
            let now = changes.reduce(into: Set<String>()) { $0.formUnion(stems($1.1)) }
            changes += wanted.filter { w in
                let own = stems(w.1)
                if w.0.name == "task_add", Self.followTitle.matches(w.1["title"] ?? ""), changes.contains(where: { $0.0.name == "followup_add" }) { return false }
                return !changes.contains { $0.0.name == w.0.name } && w.1.refs.isEmpty && !own.isEmpty && own.intersection(now).count * 2 <= own.count
            }; wanted = [] }
        let tells = all.filter { $0.0.kind == .tell }
        if changes.contains(where: { $0.0.name == "task_delete" }), elsewhere || Self.adds.matches(raw), !Self.takesAway.matches(raw) { throw ToolRefusal.wordsNotSaid }
        // "Remind me to file the return by Friday" is not answered by reading the list out.
        if changes.isEmpty, mustAct, !tells.isEmpty, tells.allSatisfy({ $0.0.name == "task_list" }) { throw ToolRefusal.nothingToChange }
        // One part of the sentence would be lost without a word. Asked for once more; if the model stays with it, the user is told what was done.
        if !changes.isEmpty, !asked, !missed, let plans, changes.reduce(0, { $0 + max(1, $1.1.refs.count) }) + tells.count < PlanCut.requests(plans.context(raw)) - (Self.sameAgain.matches(raw) || Self.nudgeFor.matches(raw) ? 1 : 0) || !changes.isEmpty && !asked && !missed && tells.isEmpty && Self.alsoAsks.matches(raw) { missed = true; throw ToolRefusal.missedPart }
        // A search or a long answer stands alone: what else was asked would wait for it or mix with it.
        if let t = tells.first(where: { ["web_lookup", "web_research", "full_answer"].contains($0.0.name) }) {
            guard all.count == 1 else { throw ToolRefusal.mixed }
            // "By when do I file the return?", with the return on the list.
            if t.0.name != "full_answer", Asked.webNotSaid(raw), Self.owed.matches(raw) {
                let own = open.filter { OwnerWords.evidence(raw, title: $0.title, others: []) == .named && (Self.whenMine.matches(raw) || OwnerWords.stems($0.title).intersection(OwnerWords.stems(raw)).count >= 2) }
                if !own.isEmpty { return .reply(DayList.reply(own, "On your list", none: "", now: now, zone: zone, counted: false)) }
            }
            // "How do I lock you down?" is about Jarvis, and the long answer knows nothing about that.
            if t.0.name == "full_answer", Self.aboutMe.matches(raw), !explained { explained = true; throw ToolRefusal.explainYourself }
            // The television has no question. It is not repeated to a search engine.
            // "Help me figure out how to get home earlier" is asked of a coach and not of the web.
            if !asked, Asked.webNotSaid(raw), Self.wantsHelp.matches(raw), let r = await brain.services.advise(.wellbeing, raw, spoken: spoken) { return .reply(r) }
            if t.0.name != "full_answer", !asked, !Asked.toKnow(raw) { return .reply(RoutedReply(lines: [BrainRouter.noQuestion])) }
            if t.0.name == "full_answer" { return .reply(await fullAnswer(raw, deep: t.1["thinking"] == "deep") ?? RoutedReply(lines: [BrainRouter.lost])) }
            return .reply(await web(t.0.name == "web_research" ? .research : .lookup, t.1["query"] ?? raw))
        }
        if let s = all.first(where: { ["life_advice", "career_advice", "goal_add"].contains($0.0.name) }) {
            guard all.count == 1 else { throw ToolRefusal.mixed }
            // The service hears the user's own sentence and the reminders about the same thing, never words of the model.
            if s.0.name == "goal_add" {
                if tainted { throw ToolRefusal.tainted }
                return .reply(over(await brain.services.recordGoal(try said(s.1["text"]))))
            }
            let kind: ServiceKind = s.0.name == "life_advice" || ServiceAsk.isCareer(raw) ? .wellbeing : .momentum
            if let r = await brain.services.advise(kind, raw, spoken: spoken) { return .reply(r) }
            // Without that service the advice over the user's own data still answers.
            if let r = await brain.adviceIfWanted(raw) { return .reply(over(r)) }
            return .reply(over(RoutedReply(lines: [ServicesRouter.closed(kind)])))
        }
        // Rule 5: what stood in a note cannot become a change in the same breath.
        // What only puts a question, in words of this very sentence, may follow a look at what is stored.
        if !changes.isEmpty, tainted, !(changes.count == 1 && onlyAsks(changes[0].0.name, changes[0].1)) { throw ToolRefusal.tainted }
        if changes.isEmpty {
            let t = tells.first, r = await tell(t?.0.name ?? "", t?.1 ?? ToolValues())
            return .reply(t?.0.name == "task_list" ? await withOthers(r, t!.1) : r)
        }
        if changes.contains(where: { $0.0.kind == .confirm }) {
            // Several deletions are one question.
            if changes.allSatisfy({ $0.0.name == "task_delete" }) {
                var refs: [String] = []; for c in changes { refs += c.1.refs.filter { !refs.contains($0) } }
                guard refs.count <= 10 else { throw ToolRefusal.tooMany }
                // "The tasks I finished yesterday": only open ones are known to the model, and none of them is meant.
                if Self.finished.matches(raw), try targets(refs, "delete").contains(where: { OwnerWords.evidence(raw, title: $0.title, others: []) != .named }) { return .reply(RoutedReply(lines: [ListOrders.onlyAllDone])) }
                return .reply(await brain.talk.askToDelete(try targets(refs, "delete"), raw))
            }
            let asks = changes.filter { $0.0.kind == .confirm }, writes = changes.filter { $0.0.kind == .write }
            guard asks.count == 1 || asks.allSatisfy({ $0.0.name == "task_delete" }) else { throw ToolRefusal.mixed }
            guard !writes.isEmpty else { return .reply(try await confirmed(asks[0].0.name, asks[0].1)) }
            // What can be taken back is done; what cannot be is asked for behind it.
            let refs = asks.flatMap(\.1.refs), gone = asks[0].0.name == "task_delete" ? try targets(refs, "delete") : []
            if gone.isEmpty { try beforeWriting(asks.map { ($0.0.name, $0.1) }) }
            let first = try await perform(writes.map { ($0.0.name, $0.1) }, [])
            guard !first.asksBack else {
                // The other part waits for nothing: it is said, not dropped.
                var r = first; r.lines.insert(gone.isEmpty ? "The other part is not done. Please say it again on its own." : "Nothing was deleted. Please ask for that again on its own.", at: 0)
                return .reply(r)
            }
            beside = true
            let then: RoutedReply
            do { then = gone.isEmpty ? try await confirmed(asks[0].0.name, asks[0].1) : await brain.talk.askToDelete(gone, raw) } catch { return .reply(stopped(first, error)) }
            brain.partlyDone()
            return .reply(after(first, then, asksBack: then.asksBack))
        }
        // "My brother used to remind me to lock the gate": nobody has to be asked whether that is a request.
        if !asked, Story.tells(raw), !Asked.besideAStory(raw), case let told = Story.bodies(raw),
           changes.allSatisfy({ ["task_add", "followup_add"].contains($0.0.name) && OwnerWords.said($0.1["title"] ?? $0.1["person"] ?? "", in: told, share: 0.6) }) { return .reply(nothing(nil)) }
        if !asked, changes.contains(where: { ["task_add", "followup_add"].contains($0.0.name) }), !Asked.plainly(raw), !goesOn, !(Asked.means(raw) && changes.contains { $0.1["when_text"].map { OwnerWords.timeSaid($0, in: [raw]) } ?? false }) {
            // No answer to that question: the user is asked instead.
            switch await isRequest(changes.compactMap { $0.1["title"] }) { case true?: break; case false?: return .reply(nothing(nil)); case nil: doubtful = true }
        }
        if changes.count == 1 {
            // Asked twice and still only one part: the user hears that the rest was left out.
            let short = missed && max(1, changes[0].1.refs.count) + tells.count < (plans.map { PlanCut.requests($0.context(raw)) } ?? 1)
            var r: RoutedReply
            if let f = try await following(changes[0].0.name, changes[0].1) { r = f } else { r = try await single(changes[0].0.name, changes[0].1) }
            if let t = tells.first, !r.asksBack { await reread(); r = after(r, await tell(t.0.name, t.1, of: toRead)) }
            if short, !r.asksBack { r = after(r, RoutedReply(lines: ["That is one part of it. Please say the other part again."])) }
            return .reply(r)
        }
        var r = try await perform(changes.map { ($0.0.name, $0.1) }, [])
        if let t = tells.first, !r.asksBack { await reread(); r = after(r, await tell(t.0.name, t.1, of: toRead)) }
        return .reply(r)
    }
    /// "And the candles half an hour before that", right behind a reminder that was just added: the same request again.
    private var goesOn: Bool {
        Rx(#"^(?:(?:and|also|plus|then) (?:the|a|an|some|my|another|also)|(?:(?:and|also)[, ]+)?(?:the )?same (?:thing )?(?:for|with))\b"#).matches(raw) && !raw.contains("?") && (resolver.extract(from: raw).whenText != nil || Rx(#"\b(?:minutes?|hours?|half an hour) (?:before|after|earlier|later)\b"#).matches(raw)) && !Rx(#"\b(?:is|are|was|were|went|got|cost|costs|had|has|came|said|did|looks?|seems?|\w{3,}ed)\b"#).matches(raw) && raw.split(separator: " ").count <= 12 && !Self.notSure.matches(raw) && runtime.replyHistory().last?.reply.outcomes.last?.kind == .added
    }
    private static let finished = Rx(#"\b(?:finished|completed|(?:is|are|was|were|i've|have|already) (?:already )?(?:done|over)|done (?:ones|tasks|reminders|items|things|stuff))\b"#)
    private static let wantsQuiet = Rx(#"\b(?:remind\w*|nudg\w*|notif\w*|alerts?|nag\w*|ping\w*|disturb\w*|bother\w*|bug(?:ging)?|interrupt\w*|quiet|silen\w*|mute|hush|shush|leave me alone|keep it down|pipe down|not a (?:word|peep)|hold (?:everything|off|back)|pause everything)\b"#)
    private static let politeAsk = Rx(#"^(?:hey |jarvis[, ]+|please )*(?:can|could|would|will) you\b"#)
    private static let asksLeave = Rx(#"^(?:(?:ok|okay|sure|so)[, ]+)?(?:do you want|should i|shall i|would you like|want me to|may i)\b(?!.*\bor\b)"#)
    private static let someone = Rx(#"\bwith (?:him|her|them)\b"#)
    private static let followTitle = Rx(#"^(?:follow(?:ing)?[- ]?up|check back|check in)\b"#)
    /// "... and what else do I have tomorrow": a question behind a change.
    private static let alsoAsks = Rx(#"(?:,|\b(?:and|aur|also|then)) (?:(?:and|also|then|tell me|please) )*(?:what(?:'s| is| else| do i| all)|how many|do i have|is there anything|anything else|kya kya)\b"#)
    /// Behind a change, only the words that ask to read something say what is read: "send it by Friday and read my day" is not about Friday.
    private var toRead: String {
        if let own = plans.flatMap({ PlanCut.reading($0.context(raw)) }) { return own }
        return Self.alsoAsks.range(in: raw).map { String(raw[$0.lowerBound...]) } ?? raw
    }
    /// What is read out after a change shows the change.
    private func reread() async { if let now = try? await runtime.store.openTasks() { open = now.sorted { ($0.due ?? .distantFuture, $0.createdAt) < ($1.due ?? .distantFuture, $1.createdAt) } } }
    /// "My Tuesday task": the only one on that day.
    private func namedByDay(_ t: TaskItem) -> Bool {
        guard let due = t.due, Rx("\\b" + ["sun", "mon", "tues", "wednes", "thurs", "fri", "satur"][resolver.calendar.component(.weekday, from: due) - 1] + #"day(?:'s)? (?:\w+ )?(?:task|reminder|one|thing)\b"#).matches(raw) else { return false }
        return open.filter { $0.due.map { resolver.calendar.isDate($0, inSameDayAs: due) } ?? false }.count == 1
    }
    private func onlyAsks(_ name: String, _ v: ToolValues) -> Bool {
        func here(_ s: String?) -> Bool { s.map { OwnerWords.said($0, in: [raw], share: 1) } ?? false }
        switch name {
        case "memory_forget", "note_delete": return Self.drops.matches(raw)
        case "memory_save": return !isQuestion && Asked.toKeep(raw) && here(v["fact"])
        case "note_add": return !isQuestion && Asked.toKeep(raw) && here(v["text"])
        case "person_edit": return !isQuestion && here(v["name"]) && here(v["value"])
        default: return false
        }
    }
    private static let adds = Rx(#"^\s*(?:(?:hey|ok|okay|so|and|jarvis|please|also|(?:can|could) you)[, ]+)*(?:remind me|add|set|create|make)\b"#)
    private static let takesAway = Rx(#"\b(?:delete|remove|cancel|clear|drop|scrap|forget|erase|bin|rid|off|stop|instead|replace|no longer|don'?t need|wipe|scratch|hata\w*|nikaa?l\w*|mita\w*)\b"#)
    private static let drops = Rx(#"\b(?:forget|delete|remove|erase|drop|bhool|hata\w*|mita\w*)\b"#)
    static let heard = "All right. I have not put anything down."
    /// The model's words for a sentence that asks for nothing. They may not say that something was done.
    private func nothing(_ reply: String?) -> RoutedReply {
        guard let s = reply.map(named), !s.isEmpty, checked(s) == s, !s.hasSuffix("?") else { return RoutedReply(lines: [Self.heard]) }
        return RoutedReply(lines: [s], modelWritten: true)
    }
    /// Nothing was asked for, and the model has no fit word for it either. An appointment is offered as a reminder; anything else the user tells gets one
    /// friendly sentence, where the own model may hear it.
    func remark(_ reply: String?) async -> RoutedReply {
        let r = nothing(reply)
        guard !asked, hidden == nil, errand == nil, spoken.isEmpty || spoken == [Self.moment], r.lines == [Self.heard] || r.lines.allSatisfy(Self.barely.matches) && raw.split(separator: " ").count >= 5 else { return r }
        if let g = Self.appointment.groups(raw), let what = g[1], !Asked.wont.matches(raw), !Self.notSure.matches(raw), !isQuestion, case let x = resolver.extract(from: what), let when = x.whenText, let d = resolver.resolve(when, now: now)?.date, d > now, TaskMatcher.tokens(x.rest).count <= 6 {
            let name = String(x.rest.prefix(1).uppercased() + x.rest.dropFirst()), raw = raw
            return brain.hold("Shall I remind you: \"\(name)\", \(Voice.describe(d, now: now, timeZone: zone))?") { [self] in await pack(await runtime.pipeline.addTask(name, due: d, dueText: when, by: false, repeats: nil, words: raw)) }
        }
        guard Self.tells.matches(raw) else { return r }
        // "One moment." was said already.
        return (spoken.isEmpty ? await brain.services.personal(raw).flatMap { $0.lines == [ServicesRouter.noAnswer] ? nil : $0 } : await brain.services.ownAnswer(raw, before: spoken, note: nil)) ?? r
    }
    private static let barely = Rx(#"^(?:ok|okay|noted|got it|sure|all right|alright|i see|(?:i (?:have not|haven't|did not|didn't) |nothing (?:was |has been |is )?)(?:change|add|save|set|record|log|note|do|did|done|put)(?:d|ed|ged)?(?: (?:anything|down|any of it))*)[.!]*$"#), tells = Rx(#"^(?:(?:and|so|well|oh|but)[, ]+)*(?:i|i'm|i've|we|we're|we've|my|our)\b"#)
    private static let appointment = Rx(#"^(?:(?:and|so|well|oh|also|ok|okay)[, ]+)*(?:i|we)(?:'ve got| have got| have|'ve) (?:an?|my|the|our) ((?:[\w'-]+ ){0,3}?(?:meeting|appointment|call|interview|exam|flight|train|review|demo|class|lesson|presentation|visit|lunch|dinner|check-?up|session|deadline|test)\b.*)$"#)
    /// A task was read out of a sentence without a word that asks for one. The model is asked that alone, and thinks about it.
    private func isRequest(_ titles: [String]) async -> Bool? {
        let ask = """
        Somebody speaks near a voice assistant that keeps their reminders. Decide who has to act on the sentence, and when.
        SELF: the speaker still has to do it, or tells the assistant to keep it. An appointment, a purchase or an errand with no person named is the speaker's own. \
        "Need to", "have to", "must", "I'll", "I owe", "I promised", "-na hai" count, also when said loosely ("I should look into it this week").
        OTHER: somebody else does it, has to do it, wants it or said it ("Kabir has to", "she needs to", "he says").
        NOTHING: it already happened, or it is always so; or a wish, a regret, "if", "maybe", "I would", "one of these days", "someone ought to", a joke, an opinion, a grumble, small talk.
        Answer with one word: SELF, OTHER or NOTHING.
        \(BrainPrompt.said(shown))
        """
        let began = brain.time.now(); defer { waited += Double(brain.time.now() - began) / 1e9 }
        var said = ""
        do {
            for try await d in inTime(model.stream(ToolChatRequest(messages: [.user(ask)], maxTokens: 6, effort: .none, first: 8, whole: 12, tools: false)), 8, moment: 9) {
                if case .text(let t) = d { said += t; if let a = Self.yesOrNo(said, ended: false) { return sure(a, titles) } }
            }
        } catch { return nil }
        return Self.yesOrNo(said, ended: true).flatMap { sure($0, titles) }
    }
    /// A quick "yes" alone writes nothing: of 50 unseen remarks it called 5 a request. The words must also say that it is the user's own to do;
    /// otherwise nil, and the user is asked.
    private func sure(_ yes: Bool, _ titles: [String]) -> Bool? {
        guard yes else { return false }
        let own = Self.ownDuty.matches(shown) || !titles.isEmpty && titles.allSatisfy(ordered)
        return !Asked.wont.matches(shown) && (Asked.means(shown) || own && !Self.notSure.matches(shown)) ? true : nil
    }
    /// "Tomorrow at 11 am ping Gautam": the first word of the title stands right behind a time, as an order does. "Tomorrow Gautam pings" does not.
    private func ordered(_ title: String) -> Bool {
        guard let verb = title.lowercased().split(separator: " ").first, verb.count > 2, verb.allSatisfy(\.isLetter) else { return false }
        return Rx(Self.behindTime + verb + "\\b(?! (?:is|are|was|were|has|have|will|hai|hain)\\b)").matches(shown)
    }
    private static let behindTime = #"\b(?:\d{1,2} ?[ap]\.?m\.?|noon|midnight|o'clock|today|tomorrow|tonight|morning|afternoon|evening|night|(?:mon|tues|wednes|thurs|fri|satur|sun)day)[, ]+(?:please )?"#
    static let ownDuty = Rx(#"\b(?:i(?:'ve| have)? (?:still |also |really |just )*(?:got to|gotta|have to|need to|want to|must|should|ought to|owe|promised|am supposed to)|i(?:'ll| will)|i'?m supposed to|(?:falls|is|it's) (?:to|on|up to) me|remind me|(?:ping|nudge|wake|alert|buzz) me|i (?:want|need|'d like) (?:a|an|another) (?:reminder|alarm|nudge|ping|timer)|(?:can|could|would|will) you|mujhe|mereko|mujhko|maine? hi)\b|^(?:(?:and|also|oh|so|still)[, ]+)*(?:need|have|got) to\b|\b(?:mujhe|main|maine|mera|meri|mere|apn[aei])\b.*\b\w+n[aei] (?:hai|hain|padega|padegi|baaki)\b"#)
    static let notSure = Rx(#"\b(?:if|unless|agar|nobody|no one|koi nahi|maybe|perhaps|shayad|(?<!\bi )would(?! you)|used to|usually|always|should have|wants|says|said|told|bola|boli|wish|kaash|already|off the hook|not (?:my|mine))\b"#)
    /// The first word decides, and nobody waits for the explanation behind it.
    static func yesOrNo(_ s: String, ended: Bool) -> Bool? {
        guard let g = Rx(ended ? #"^[^\p{L}]*(yes|self|nothing|other|no)\b"# : #"^[^\p{L}]*(yes|self|nothing|other|no)[^\p{L}]"#).groups(s) else { return nil }
        return ["yes", "self"].contains(g[1]?.lowercased() ?? "")
    }
    private func after(_ a: RoutedReply, _ b: RoutedReply, asksBack: Bool) -> RoutedReply {
        var r = after(a, b); r.asksBack = asksBack
        if asksBack, !r.outcomes.isEmpty { r.outcomes[r.outcomes.count - 1].kind = .askWhich }
        return r
    }
    private func after(_ a: RoutedReply, _ b: RoutedReply) -> RoutedReply {
        // Only one of them may have outcomes, and then the lines of the other must not get lost.
        if a.outcomes.isEmpty, !b.outcomes.isEmpty { var r = b; r.outcomes = a.lines.map { Outcome(kind: .chat, line: $0) } + b.outcomes; return r }
        var r = a
        if r.outcomes.isEmpty { r.lines += b.lines } else { r.outcomes += b.lines.map { Outcome(kind: .chat, line: $0) } }
        r.listed = b.listed; return r
    }
    private func pack(_ r: Reply) async -> RoutedReply {
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        var x = RoutedReply(lines: r.lines, asksBack: r.outcomes.last?.kind == .askWhich); x.outcomes = r.outcomes; return x
    }

    // MARK: checks

    /// Speech has no question mark: "is the plumber done already" is no report either.
    var isQuestion: Bool { let t = SpokenForms.plain(raw); return t.question || Rx(#"^(?:is|are|was|were|did|do|does|has|am|should|shall|would|why|when|what|which|who|how|kya)\b"#).matches(t.text) }

    /// Rules 1 and 6: the reference was handed out, the task is still there, and the user's words do not name another one just as well.
    private func targets(_ refs: [String], _ verb: String, new: String = "") throws -> [TaskItem] {
        let found = try refs.map { r -> TaskItem in
            guard let id = brain.memory.id(of: r), let t = open.first(where: { $0.id == id }) else { throw ToolRefusal.unknownRef }
            return t
        }
        // "The same time as the dentist call" names the time, and never the reminder that is to change.
        let raw = Self.timeOf.removing(from: raw, with: "")
        try isCalledThat(found, verb, new, in: raw)
        // The answer to "which one?" and a sentence that points are read with the conversation, which is what the model is for.
        guard !asked else { return found }
        if found.count == 1, let l = listed.sole, l.id != found[0].id, Self.justIt.matches(raw), OwnerWords.stems(raw).isDisjoint(with: OwnerWords.stems(found[0].title)) { throw ToolRefusal.unknownRef }
        for t in found {
            let others = open.filter { o in !found.contains { $0.id == o.id } }
            guard case .tie(let same) = OwnerWords.evidence(raw, title: t.title, others: others.map(\.title)) else { continue }
            if !elsewhere, let l = listed.sole, l.id == t.id { continue }
            let names = ([t] + same.prefix(3).map { others[$0] }).map { "\"\($0.title)\"" + ($0.due.map { ", " + Voice.describe($0, now: now, timeZone: zone) } ?? "") }
            throw Ask(line: "Which one do you mean: " + names.joined(separator: ", or ") + "?")
        }
        return found
    }
    private func isCalledThat(_ found: [TaskItem], _ verb: String, _ new: String, in raw: String) throws {
        let op: IntentOp = ["delete": .delete, "finish": .complete, "snooze": .snooze][verb] ?? .reschedule
        // "That call is off, I'm done with it": taken for a deletion or a report, whichever word the rules read.
        let called = CalledBy(raw, ops: op == .delete || op == .complete ? [.delete, .complete] : [.reschedule, .snooze], new: new, now: now, zone: zone)
        // The answer to a question may be a time or a yes. Only a deletion needs a name in it all the same.
        if asked, called.loose, op != .delete { return }
        // "The plants, make that Friday": it points, and yet it names one that is on the list, which is not this one.
        if called.names.isEmpty, !asked, let t = found.sole, listed.sole?.id != t.id, !CalledBy.names(t, in: raw), !namedByDay(t), open.contains(where: { CalledBy.names($0, in: raw) }) { throw ToolRefusal.unknownRef }
        for t in found {
            guard let name = called.stranger(to: t) else { continue }
            // The right one is there, and the model took another: it may correct itself.
            if open.contains(where: { called.stranger(to: $0) == nil }) { throw ToolRefusal.unknownRef }
            throw NotThere(line: called.notThere(name, open, done: ["delete": "deleted", "finish": "ticked off", "snooze": "snoozed"][verb] ?? "changed"))
        }
    }
    /// The reminder with its time, so that the user hears which one it is.
    private func spoken(_ t: TaskItem) -> String { "\"\(t.title)\"" + (t.due.map { ", " + Voice.describe($0, now: now, timeZone: zone) + "," } ?? "") }
    /// Nothing came of the sentence before this one. When the rules did it although the model was down, "it" is known.
    private var lastWasLost: Bool {
        runtime.lastTurnFailed && runtime.replyHistory().last?.reply.outcomes.contains { $0.savedTask || [.undone, .listed].contains($0.kind) } != true
    }
    private var notSaved: String { lastWasLost ? "What you said before that was not saved. " : "" }
    /// Do the user's words say that it is these, and no others? The model may only read what is there: a name in the sentence, what was talked
    /// about last, or a group that code can check. "That's too late, 8:30" after a sentence that was never saved says nothing of the kind.
    /// `together`: next to other changes, where the last thing talked about may be any of them.
    private func pointsAt(_ tasks: [TaskItem], in raw: String, together: Bool = false) async -> Bool {
        let lost = lastWasLost, last = runtime.replyHistory().last, focus = await runtime.pipeline.pointed()?.id
        let before = lost ? [] : [brain.lastSaid, last?.utterance ?? ""] + (last?.reply.lines ?? []), cal = resolver.calendar
        // "Push the workshop outline" and only "Send the outline" is there: the name says more than the title, so it is asked about.
        let called = CalledBy(raw, ops: [.complete, .reschedule, .snooze], now: now, zone: zone)
        return tasks.allSatisfy { t in
            if !asked, !together, tasks.count == 1, called.lacks(t) { return false }
            let others = open.filter { o in !tasks.contains { $0.id == o.id } }.map(\.title), here = OwnerWords.evidence(raw, title: t.title, others: others)
            // After a lost sentence a verb alone ("send it at nine") names nothing.
            if here == .named, !lost || !Set(TaskMatcher.tokens(raw)).isDisjoint(with: TaskMatcher.tokens(t.title)) { return true }
            if namedByDay(t) { return true }
            if Self.lateOnes.matches(raw) { return t.effectiveDue.map { $0 < now } ?? false }
            if let g = Self.wholeDay.groups(raw)?[1]?.lowercased() { return t.due.map { g == "tomorrow" ? cal.isDate($0, inSameDayAs: now.addingTimeInterval(86400)) : cal.isDate($0, inSameDayAs: now) } ?? false }
            if !elsewhere, Self.every.matches(raw) { return true }
            guard !lost, !elsewhere, !together || here != .none else { return false }
            if case .tie = here, asked || listed.contains(where: { $0.id == t.id }) { return true }
            // Several were read out: "it" is none of them for certain, "the second one" is.
            if listed.contains(where: { $0.id == t.id }) { return listed.count == tasks.count || Self.nth.matches(raw) }
            if !together, tasks.count == 1, focus == t.id { return true }
            return before.contains { OwnerWords.evidence($0, title: t.title, others: asked ? [] : others) == .named }
        }
    }
    private static let lateOnes = Rx(#"\b(?:overdue|late (?:ones?|tasks?|reminders?|things))\b"#), every = Rx(#"\b(?:all|every\w*|sab|sabhi|saare|sare)\b(?! (?:day|week|month|hour|morning|evening))"#)
    /// Work alone is no answer when the user's home is named as well.
    private static let namesHome = Rx(#"\b(?:home|house|household|personal|private|family|reminders|everywhere)\b"#)
    private static let wantsHelp = Rx(#"^\W*(?:(?:jarvis|please|so|ok|okay|hey|can you|could you)[, ]+)*help me (?:to )?(?:figure out|work out|think through|sort out|find a way|decide|plan) (?:how|whether|what|when|if|to|my)?.*\b(?:i|me|my|myself|home|earlier|tonight|today|week)\b"#)
    private static let wholeDay = Rx(#"\b(?:everything|all|every\w*|both|rest)\b.*?\b(?:(?:due|for|on|of|from) )?(today|tomorrow)(?:'s)?\b(?=.*\b(?:to|till|until|by|done|finished)\b)"#)
    private static let nth = Rx(#"\b(?:first|second|third|fourth|fifth|last|other|next|1st|2nd|3rd|pehl[aei]|d[ou]+sr[aei]|teesr[aei]|both|dono)\b"#)
    private static let justIt = Rx(#"\b(?:it|that|this|that one|this one)\b(?!.*\b(?:first|second|third|last|other|next|previous|before|earlier|all|both)\b)"#)
    /// Rule 3.
    private func said(_ s: String?, share: Double = 0.7) throws -> String {
        guard let s, OwnerWords.said(s, in: sentences, share: share) else { throw ToolRefusal.wordsNotSaid }
        return s
    }
    /// What to look for before a question is asked. The model may name the stored text; only the user's words of it count.
    private func shared(_ s: String?) throws -> String {
        guard let s, let w = OwnerWords.common(s, in: sentences) else { throw ToolRefusal.wordsNotSaid }
        return w
    }
    /// "Write a detailed comparison of ...", "tell me about tomorrow": what comes back is the text, and never a reminder to write it.
    private static let setsReminder = Rx(#"\b(?:remind\w*|nudge|ping|alarm|to-?dos?|tasks?|my list)\b"#)
    private func isNoQuestionForWords() throws {
        if !asked, !Self.setsReminder.matches(raw), Asked.requests(in: raw).count < 2, FallbackParser(resolver: resolver).wantsWords(raw, now: now) { throw ToolRefusal.wantsWords }
    }
    private func title(_ s: String?, timed: Bool) throws -> String {
        // "Get me up at six" has no name of its own.
        if let s, Self.wakeUp.matches(s), Self.wakes.matches(raw) { return "Wake up" }
        if let s, ["timer", "alarm", "countdown"].contains(s.lowercased()), Self.onTheClock.matches(raw) { return "Timer" }
        // Two of three words: a title may be the English of a Hindi sentence.
        var t: String
        if let s, Self.hindi.matches(raw), case let core = Self.light.removing(from: s), core.count > 2, OwnerWords.said(core, in: [raw], share: 0.65) { t = s }
        else if let s, Self.hindi.matches(raw), Self.englishOf(s, raw) { t = s }
        else if let s, !OwnerWords.said(s, in: sentences, share: 0.65), let own = ownTitle(for: s) { t = own }
        else { t = try said(s, share: 0.65) }
        if timed { let rest = resolver.extract(from: t).rest; if !TaskMatcher.tokens(rest).isEmpty { t = rest } }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        t = TakenBack.name(t)
        // A stand-in for a private word is no word of the user's.
        if hidden != nil || errand != nil, Self.mark.matches(t), !Self.mark.matches(raw) { throw ToolRefusal.wordsNotSaid }
        if TitleCheck.isHollow(t) {
            guard let whole = TitleCheck.filled(t, from: raw) else {
                guard hollow else { hollow = true; throw ToolRefusal.titleUnclear }
                throw Ask(line: TitleCheck.question(t))
            }
            t = whole
        }
        return t.prefix(1).uppercased() + t.dropFirst()
    }
    private static let onTheClock = Rx(#"\b(?:minutes?|mins?|hours?)\b.{0,20}\b(?:on the clock|timer|countdown|alarm)\b|\b(?:timer|countdown|alarm)\b.{0,20}\b(?:minutes?|mins?|hours?)\b"#)
    /// "The pricing deck is due today at 5." "Give me one more day on it": the only open reminder the last answer named.
    private func justNamed() -> TaskItem? {
        guard let last = runtime.replyHistory().last?.reply.answerLines.joined(separator: " "), !tainted else { return nil }
        return open.filter { t in OwnerWords.evidence(last, title: t.title, others: open.filter { $0.id != t.id }.map(\.title)) == .named }.sole
    }
    private static let takesOut = Rx(#"^(?:(?:please|hey|ok|okay|jarvis|can you|could you)[, ]+)*(?:delete|remove|wipe|scratch|erase|scrap|get rid of)\b"#)
    private static let anExpense = Rx(#"\b(?:expense|payment|entry) (?:for|on|of) (?:the |my )?([a-z]+(?: [a-z]+)?)(?=$|[,.;])|\b(?:the|that|my) ([a-z]+(?: [a-z]+)?) (?:expense|payment)\b"#)
    /// One request in two halves: when, and what for.
    private static let nudgeFor = Rx(#"\bgive me an? (?:poke|ping|nudge|buzz|shout|reminder|alarm)\b.*[,;.] *(?:because |since |as )?i (?:need|have|want|must|should|gotta)\b"#)
    private static let onlyNudge = Rx(#"^(?:an? )?(?:poke|ping|nudge|buzz|shout|reminder|remind me|alarm|alert)$"#)
    private static let mark = Rx(#"\b(?:t\d+|zed\d+)\b"#)
    /// The model named the thing in words of its own. When the sentence is this one request, the user's words are the title.
    private func ownTitle(for s: String) -> String? {
        guard alone, !asked, errand == nil, hidden == nil, Asked.requests(in: raw).count == 1, OwnerWords.common(s, in: [raw]) != nil,
              let own = HinglishReminder.parse(raw, now: now, timeZone: zone)?.title ?? FallbackParser(resolver: resolver).addIntent(raw)?.title, (1...10).contains(own.split(separator: " ").count) else { return nil }
        return own
    }
    private func read(_ t: String, _ plain: String, _ kind: DeadlineKind, _ old: Date?) -> Date? {
        // "By Friday" means the end of that day.
        if kind == .by, let r = resolver.resolve(t, now: now, kind: .by) { return r.date }
        return NewTime.resolve(plain, old: old, now: now, resolver: resolver, in: raw) ?? resolver.resolve(t, now: now, kind: kind)?.date
            // "10 minutes" is a time only where a timer is spoken of.
            ?? resolver.resolve(t, now: now, kind: kind, in: Pipeline.clause(of: raw, with: t))?.date
            ?? (Self.onTheClock.matches(raw) ? resolver.resolve("in " + t, now: now)?.date : nil)
    }
    /// "Thursday seven thirty", "six thirty this evening": a clock time without its "at".
    private static let clockWords = Rx(#"(?<!\bat )(?<!past )(?<!to )\b((?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve) (?:fifteen|twenty|thirty|forty|fifty)(?:[ -]five)?)\b(?! (?:minutes?|hours?|days?))"#)
    private static let timeFiller = Rx(#"\b(?:at|by|on|in|the|for|to|from|till|until|around|about|roughly|maybe|sharp|exactly|or|so|some ?time|early|late|later|first|thing|please|it|same|time|hour|of|a|an|every|each|every ?day|daily|weekly|monthly|weekdays?|week|month|day|starting|start|and|then|instead|back|forward|mein|me|ko|ke|ki|ka|baad|se|pe|har|roz|baje|start|onwards?|just|like|say|actually|but|before|after|end|coming|this|next|itself|only|hi|tak)\b|[^\p{L}\p{N}]"#)
    private static let way = Rx(#" (?:earlier|later|sooner|before|after)$"#)
    /// Every word of the time was read. "The thirty first at ten", of which only "at ten" is understood, would be saved for the wrong day.
    private func whole(_ t: String, _ old: Date?) -> Bool {
        // "The evening before the 9th" is the 8th, and nothing here counts back a day.
        if Rx(#"\b(?:day|morning|afternoon|evening|night|eve) before\b(?! yesterday)"#).matches(t) { return false }
        let x = resolver.extract(from: old == nil ? t : NewTime.sameTime.removing(from: t))
        return x.whenText == nil || Self.timeFiller.removing(from: x.rest).isEmpty
    }
    /// Rule 2: the user's words, read by code. nil: no time was said.
    /// Something that may belong to the time and was not read with it. Half a time is a wrong time.
    private static let timeLeft = Rx(#"\d|\b(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|\w+teen|twenty|thirty|forty|fifty|first|second|third|\w+th|\w+ieth|(?:mon|tues|wednes|thurs|fri|satur|sun)day|today|tomorrow|morning|afternoon|evening|night|noon|half|quarter|past|before|after|every|each|or|subah|dopahar|shaam|raat|kal|parso|baje|ek|do|teen|chaa?r|paa?nch|chh?eh?|saat|aath|nau|das|gyarah|barah|saa?dhe|sava|paune|dedh|dhai)\b"#)
    /// "The evening before the 9th", "a week later": counted from something, which a day and an hour alone do not show.
    private static let counts = Rx(#"\b(?:before|after|later|earlier|within|from|since|except|not|pehle|baad)\b"#)
    private static let sameDay = Rx(#"[, ]*\b(?:on |for )?(?:the )?(?:same day|that (?:same )?day|usi din|same din)\b"#)
    private func byRules(_ s: String?, old: Date?) throws -> (date: Date, text: String, by: Bool)? {
        guard var t = s, !Self.someDay.matches(t) else { return nil }
        // "Prepone it by an hour": the model adds the "earlier" that the verb says, and the sentence is read for the way.
        if old != nil, !OwnerWords.timeSaid(t, in: sentences), case let l = Self.way.removing(from: t, with: ""), l != t, OwnerWords.timeSaid(l, in: [raw]), NewTime.moved(l, in: raw) != nil { t = l }
        // "Make it four", of a reminder for today: the model adds the day it already has. Only the hour was said, and the day stays.
        if let old, !OwnerWords.timeSaid(t, in: sentences), case let l = Self.dayWord.removing(from: OwnerWords.english(t), with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ,")), !l.isEmpty, l != t, OwnerWords.timeSaid(l, in: [raw]),
           let d = Self.dayWord.groups(OwnerWords.english(t))?[1], let day = resolver.resolve(d, now: now)?.date, resolver.calendar.isDate(day, inSameDayAs: old) || Self.hindi.matches(raw) && !NewTime.hasDay.matches(OwnerWords.english(raw)) && OwnerWords.stems(Rx("(?i)" + NSRegularExpression.escapedPattern(for: l)).removing(from: raw, with: " ")).subtracting(OwnerWords.stems(old == nil ? "" : openTitles)).isSubset(of: Self.editWords) { t = l }
        // "This Saturday, at the same hour": the model writes that hour out, and only the day was said.
        if old != nil, !OwnerWords.timeSaid(t, in: sentences), Self.sameHourAlone(raw), let d = Self.weekDay.groups(OwnerWords.english(t))?[0], OwnerWords.timeSaid(d, in: [raw]) { t = d }
        // "Make that the 21st": the model adds the hour it already has. Only the day was said, and the hour stays.
        if let old, !OwnerWords.timeSaid(t, in: sentences), !Rx(#"\b(?:time|hour) (?:as|of|like)\b|\bnot (?:the|at the) same\b"#).matches(raw), let own = resolver.extract(from: raw).whenText, NewTime.hasDay.matches(own), let d = resolver.resolve(own, now: now), !d.explicitTime, !Self.clockSaid.matches(Rx(#"\d{1,2}(?:st|nd|rd|th)"#).removing(from: own, with: "")),
           let new = resolver.resolve(OwnerWords.english(t), now: now), resolver.calendar.isDate(new.date, inSameDayAs: d.date), new.explicitTime, resolver.calendar.dateComponents([.hour, .minute], from: new.date) == resolver.calendar.dateComponents([.hour, .minute], from: old), new.date > now { return (new.date, own, false) }
        guard try isSaid(t) else { return try rewritten(t, old) }
        if OwnerWords.timeSaid(t, in: [raw]) { t = OwnerWords.fuller(t, in: Self.behind(raw, t), resolver: resolver) }
        if let h = OwnerWords.half(after: t, in: raw) { t += " " + h }
        // Its "at" makes "ten to six" a time.
        if raw.lowercased().contains(" at " + t.lowercased()) { t = "at " + t }
        t = Self.clockWords.matches(t) ? Self.clockWords.removing(from: OwnerWords.english(t), with: "at $1") : OwnerWords.english(t)
        // "11:30 on the same day" as the reminder has: its own day, not today.
        if old != nil, case let c = Self.sameDay.removing(from: t, with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ,")), !c.isEmpty, c != t { t = c }
        let kind = resolver.extract(from: t).kind, plain = Rx(#"^(?:to|until|till|for|on|every|each|from) "#).removing(from: t)
        guard whole(t, old), let d = read(t, plain, kind, old) else {
            throw unclear(t)
        }
        // "Again at one", of something of yesterday: the next one o'clock, not yesterday's.
        if d <= now, let old, old < now, !NewTime.hasDay.matches(t), let next = read(t, plain, kind, nil), next > now { return (next, t, kind == .by) }
        guard d > now else { throw Ask(line: "\(Voice.describe(d, now: now, timeZone: zone).firstUpper) is already behind us. When should that be?") }
        return (d, t, kind == .by)
    }

    /// "Remind me at 8 and tell me what's on tomorrow": the day of the question is no part of the reminder's time.
    private static func behind(_ s: String, _ time: String) -> String {
        // "At five instead of half past three": the time it had.
        if let r = Rx(#",? (?:instead of|rather than|and not|not) (?=(?:at )?(?:\d|(?:half|quarter|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|noon|today|tomorrow|tonight|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b))"#).range(in: s), OwnerWords.timeSaid(time, in: [String(s[..<r.lowerBound])]) { return behind(String(s[..<r.lowerBound]), time) }
        guard let r = asksToo.range(in: s), OwnerWords.timeSaid(time, in: [String(s[..<r.lowerBound])]) else { return s }
        return String(s[..<r.lowerBound])
    }
    private static let asksToo = Rx(#",? (?:and|then|also|plus)(?: then| also)? (?:please )?(?:tell me|show me|read (?:me|out)|what(?:'s| is| do| else| am)|how (?:many|much)|give me|do i|is there|am i)\b"#)
    /// The first time code cannot read the user's words, the model writes the same time plainly. After that the user is asked.
    private func unclear(_ t: String) -> Error {
        if unread == nil { unread = t; return ToolRefusal.timeUnclear }
        return Ask(line: "I could not read the time \"\(BrainPrompt.clean(unread ?? t, limit: 60))\". When should that be?")
    }
    private func isSaid(_ t: String) throws -> Bool {
        if OwnerWords.timeSaid(t, in: sentences) || sameInstant(t) { return true }
        guard unread != nil else { throw ToolRefusal.timeNotSaid }
        return false
    }
    /// "Monday morning at nine" of "Monday subah nau baje": other words, and code reads the same minute out of the user's own.
    private func sameInstant(_ t: String) -> Bool {
        guard let d = resolver.resolve(OwnerWords.english(t), now: now), d.explicitTime else { return false }
        return ([raw] + Asked.requests(in: raw) + raw.components(separatedBy: ", ")).contains { p in
            resolver.extract(from: p).whenText.flatMap { resolver.resolve($0, now: now, in: p) }.map { $0.explicitTime && $0.date == d.date } ?? false
        }
    }
    /// "At the same hour" and no other: not "not the same time", not "same time as the dentist", and no hour beside it.
    private static func sameHourAlone(_ s: String) -> Bool {
        let rest = NewTime.sameTime.removing(from: s, with: " \u{1} ")
        return rest.contains("\u{1}") && !Rx("\u{1} *(?:as|of|like)\\b|\\b(?:not|nahi+n?|isn't|different)\\b[^,.;]{0,12}\u{1}").matches(rest) && !clockSaid.matches(OwnerWords.english(rest))
    }
    private static let clockSaid = Rx(#"\d|\b(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|half|quarter|noon|midnight|morning|afternoon|evening|night)\b"#)
    private static let weekDay = Rx(#"\b(?:(?:this|next|coming) )?(?:today|tonight|tomorrow|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#)
    private static let dayWord = Rx(#"\b(today|tonight|tomorrow|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#), number = Rx(#"\b(\d+)\b"#),
        month = Rx(#"\b(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)\b"#),
        fraction = Rx(#"\b(?:half|quarter|sav?wa|sava|sawa|sa+d[h]?e|paune|dedh|dhai|adhai)\b"#)
    /// The model's plain form of a time that was said. Every day and every number of the user's words must still be in it, no other day may be,
    /// and the answer reads the time out.
    private func rewritten(_ t: String, _ old: Date?) throws -> (date: Date, text: String, by: Bool)? {
        let own = SpokenForms.digits(OwnerWords.english(unread ?? "")).lowercased(), new = SpokenForms.digits(OwnerWords.english(t)).lowercased()
        let days = Set(Self.dayWord.all(own)), numbers = Set(Self.number.all(own))
        // Nothing may come in that was not said: "a week before that" is no date, whatever the model works out.
        let added = Set(Self.number.all(new)).subtracting(numbers), parts = Self.fraction.matches(own)
        guard Set(Self.dayWord.all(new)) == days, Set(Self.month.all(new)) == Set(Self.month.all(own)), parts || numbers.isSubset(of: Set(Self.number.all(new))),
              added.isEmpty || parts && added.count <= 2, !days.isEmpty || !numbers.isEmpty || parts else { throw unclear(t) }
        let kind = resolver.extract(from: new).kind, plain = Rx(#"^(?:to|until|till|for|on|every|each|from) "#).removing(from: new)
        guard whole(new, old), let d = read(new, plain, kind, old), d > now else { throw unclear(t) }
        return (d, unread ?? t, kind == .by)
    }

    /// "Parcel lena" is "Pick up the parcel": in English the thing keeps its word and the verb does not.
    private static let light = Rx(#"^(?:pick up|go to|call|get|buy|bring|collect|take|visit|pay|send|book|close|turn off|submit|file|return|write|process|prepare|clean|check|finish|make|do) (?:the |my |a |an )?"#)
    /// "Meet the caterer" of "caterer se milna hai": the things in it were said, only what is done with them is in English.
    private static func englishOf(_ s: String, _ raw: String) -> Bool {
        let things = OwnerWords.stems(deeds.removing(from: s))
        return !things.isEmpty && things.isSubset(of: OwnerWords.stems(raw))
    }
    private static let deeds = Rx(#"\b(?:meet(?:ing)?|pick(?:up| up|ing up)|collect(?:ion)?|reminder|call|phone|video|visit|payment|pay|buy|purchase|get|bring|fetch|take|give|send|submit|deposit|withdraw|order|book(?:ing)?|appointment|talk|speak|go|return|drop(?: off)?|with|from|for|at|the|to|a|my)\b"#)
    private static let hindi = Rx(#"\b(?:karna|karni|lena|leni|dena|deni|jaana|jana|yaad|dila\w*|baje|kal|aaj|mujhe|hai|hain|aur|bharna|bhejna|lana|laana|khareedna|kharidna|roz|bolna|\w{2,}ne (?:ko|ka|ki))\b"#)
    private static let aboutMe = Rx(#"^(?:jarvis,? )?(?:how|kaise|where|what)\b.*\b(?:lock you|you down|undo|(?:a|my|the) (?:reminders?|tasks?|notes?|list|timers?|alarms?)|do you|can you)\b"#)
    /// Something the user has to do, not something that happens somewhere.
    private static let whenMine = Rx(#"^(?:(?:so|and|hey|jarvis|ok|okay)[, ]+)*(?:what time|when|by when|which day|what day) (?:exactly )?(?:do i|am i|is my|are my|should i|must i|have i|was i|did i say)\b"#)
    private static let owed = Rx(#"\b(?:i|my|we|our|mera|meri|mere|mujhe|hamara|humein)\b|\b\w+n[aei] (?:hai|hain|tha|thi)\b"#)
    private static let wakeUp = Rx(#"^(?:wake|get)(?: me)?(?: up)?(?: call)?$"#), wakes = Rx(#"\b(?:wake|get) (?:me|us)(?: up)?\b|\b(?:utha|jaga)\w*\b"#)
    /// "Cross the return off, I filed it": the second half is why, and no second request.
    private static let sameAgain = Rx(#"^(?:(?:please|jarvis|ok|okay)[, ]+)*(?:cross|tick|check|strike|mark|close|scratch|take)\b[^,;]*[,;] *(?:because |since |as )?(?:i|we)(?:'ve| have)? (?:(?:just|already|finally) )*\w+ (?:it|that|them)(?: (?:already|today|yesterday|now|last night|this morning))?[ .!]*$"#)
    private static let forRecord = Rx(#"^(?:(?:so|ok|okay|and|jarvis)[, ]+)*(?:just )?for the record[,: ]+"#)
    private static let decisionName = Rx(#"^(?:(?:please|jarvis|can you|could you)[, ]+)*(?:log|record|note|save|add|write|put|enter)\b[^,.:]{0,16}\bdecision(?: log)?\b[ ,:.-]*(?:that )?"#)
    private static let asDecision = Rx(#"\b(?:log|record|note|save|add|write|put|enter)\b[^,.:]{0,16}\bdecision(?: log)?\b|\bthat(?:'s| is| was) (?:a|our|the|my) decision\b(?! (?:for|of|that|on|to)\b)"#), decisionLead = Rx(#"^(?:(?:so|ok|okay)[, ]+)?(?:decision|decided|we(?:'ve| have)? (?:made the call|made a decision|decided))[ :,]+"#),
        asDecisionTail = Rx(#"[ ,.;]*(?:\b(?:and|so|please) )?\b(?:log|record|note|save|add|write|put|enter)\b[^,.:]{0,16}\bdecision(?: log)?\b[ .!]*$"#)
    private static let someDay = Rx(#"^(?:at )?(?:one of these days|some ?(?:day|time|point)(?: soon)?|eventually|later|soon|whenever)$"#)
    private static let noteLead = Rx(#"^(?:(?:please )?(?:keep in mind(?: for later)?|jot (?:this |it )?down|(?:take a )?note(?: this| it)?(?: down)?|write (?:this |it )?down|for later|note to self|to self)(?: that)?[ ,:]+)+"#)
    /// The model likes to keep what is only remarked ("I ran the numbers on pricing and it looks fine"). A note is what the user asks to keep.
    private static let asksToKeep = Rx(#"\b(?:not(?:e|es|ed|ing)|jot|writ(?:e|ing)|keep|save|store|record|log|remember|remind|forget|mind|add|put|capture|park|memo|idea|thought|later|likh\w*|yaad|likho|rakh\w*)\b"#)
    private func note(_ s: String?) throws -> String {
        guard toKeep || sentences.suffix(asked ? 2 : 1).contains(where: Self.asksToKeep.matches) else { throw ToolRefusal.noteNotAsked }
        let t = try said(s), own = Self.noteLead.removing(from: t); return own.isEmpty ? t : own
    }

    // MARK: one change

    private func single(_ name: String, _ v: ToolValues) async throws -> RoutedReply {
        switch name {
        case "task_add":
            try isNoQuestionForWords()
            var w = try await when(v["when_text"], of: v["title"])
            // The model forgot a time that was said. Not when the words belong to the title ("Friday's demo").
            if w == nil, let x = resolver.extract(from: raw).whenText, !OwnerWords.timeSaid(x, in: [v["title"] ?? ""]) { w = try? await when(x) }
            // "Every hour" is no choice the model has, so it leaves it out: the user's words have it.
            let rep = alone ? FallbackParser.repeats(in: raw) ?? v["repeats"] : v["repeats"]
            if rep != nil, !Rx(#"\b(?:every|everyday|each|hourly|daily|nightly|weekly|monthly|weekdays?|repeat\w*|roz|roza+na|har)\b"#).matches(sentences.suffix(3).joined(separator: " ")) { throw ToolRefusal.wordsNotSaid }
            // "First of every month": it repeats, and the model left out from when.
            if w == nil, let rep, !rep.hasPrefix("every:"), let d = await workedOut(nil, of: v["title"]) { w = (d, TimeEvidence.dated(d, zone), false) }
            var name = try title(v["title"], timed: w != nil || rep != nil)
            // "Call for a slot" of "call the dentist for a slot": the word the model did not see must not get lost.
            if let errand, alone, !errand.words.contains(where: { name.localizedCaseInsensitiveContains($0.said) }), let own = FallbackParser(resolver: resolver).addIntent(raw)?.title { name = own }
            let what = name, due = w
            @Sendable func add() async -> RoutedReply { await self.pack(await self.runtime.pipeline.addTask(what, due: due?.date, dueText: due?.text, by: due?.by ?? false, repeats: rep, words: self.raw)) }
            // A remark or a habit somebody wishes for is no request.
            if !asked, doubtful || Asked.isRemark(raw) { return brain.hold("Shall I remind you: \"\(what)\"" + (due.map { ", " + Voice.describe($0.date, now: now, timeZone: zone) } ?? "") + (rep.map { ", " + (Recurrence.said($0)) } ?? "") + "?", add) }
            return await add()
        case "task_done":
            if isQuestion { throw ToolRefusal.isQuestion }
            let t = try targets(v.refs, "finish"), change: TaskChange = t.count == 1 ? .complete(t[0].id) : .several(t.map { .complete($0.id) }), raw = raw, runtime = runtime
            @Sendable func go() async -> RoutedReply {
                let r = await runtime.pipeline.run(change, words: raw)
                for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
                var x = RoutedReply(lines: r.lines); x.outcomes = r.outcomes; return x
            }
            // Nothing in the sentence names or points at it, or it is a lot at once.
            let bare = raw.replacingOccurrences(of: #"\b(?:for )?(?:today|tomorrow)\b"#, with: " ", options: [.regularExpression, .caseInsensitive])      // a day names no task
            let blind = await !pointsAt(t, in: bare)
            if blind || t.count > 3 || Pipeline.isOneWord(raw) {
                // Ten titles read out hide how many there are.
                let names = t.prefix(3).map { "\"\($0.title)\"" }
                return brain.hold(t.count > 3 ? "Mark \(t.count) reminders done: \(names.joined(separator: ", ")) and \(t.count - 3) more?" : "Is \(names.joined(separator: " and ")) done?", go)
            }
            return await go()
        case "task_edit":
            let t = try targets(await notTheAnchor(v.refs), "change", new: [v["title"], v["when_text"]].compactMap { $0 }.joined(separator: " "))[0]
            // "Every day actually" names no day to move it to: read as one, a daily reminder became one for tomorrow.
            // Not the "weekly" of its own title, and not "it should not be every day".
            let mine = raw.components(separatedBy: CharacterSet(charactersIn: ",;.")).first { OwnerWords.evidence($0, title: t.title, others: []) == .named }.flatMap { Rx(#"\b(?:it|that|this|them)\b[^,.;]*\b(?:every|each|daily|weekly|monthly|weekdays?)\b"#).matches(raw) ? nil : $0 } ?? raw
            let bare = Self.words(of: t.title, outOf: mine), wants = Self.repeating.matches(bare) && !Self.notOften.matches(bare)
            let rep = wants && (v["repeats"] != nil || v["when_text"].map(Self.repeating.matches) == true) ? Self.often(bare) ?? v["repeats"] : nil
            var said = v["when_text"]
            if let s = said, Self.repeating.matches(s), !OwnerWords.said(s, in: [t.title], share: 1) { said = resolver.extract(from: Self.repeating.removing(from: s, with: " ")).whenText; if rep == nil { throw ToolRefusal.timeUnclear } }
            let w = try await when(said, old: t.due, of: t.title)
            // "Remind me to call Vikram at 6" asks for a reminder. That there is one about Vikram already is no reason to move it unasked.
            if !asked, w != nil, v["title"] == nil, rep == nil, Self.newOne.matches(raw), !Self.moves.matches(raw), !Self.again.matches(raw) {
                let runtime = runtime, raw = raw
                return brain.hold(notSaved + "There is already \(spoken(t).trimmingCharacters(in: CharacterSet(charactersIn: ", "))). Shall I move that one to \(Voice.describe(w!.date, now: now, timeZone: zone))? For a second one, say \"add another\".") {
                    let r = await runtime.pipeline.run(.reschedule(t.id, to: w!.date), words: raw)
                    for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
                    var x = RoutedReply(lines: r.lines); x.outcomes = r.outcomes; return x
                }
            }
            // A time that was worked out goes to a reminder the sentence names, or to the one just talked about.
            if workedOutTimes.values.contains(where: { $0 != nil && $0 == w?.date }), !asked, listed.sole?.id != t.id, justNamed()?.id != t.id, OwnerWords.evidence(raw, title: t.title, others: []) != .named, !namedByDay(t) { throw Ask(line: "Which one do you mean?") }
            let new = try v["title"].map { try title($0, timed: false) }.flatMap { $0.caseInsensitiveCompare(t.title) == .orderedSame ? nil : $0 }
            if let new, !asked, !Self.hindi.matches(raw), !TitleCheck.renames(t.title, to: new, in: raw) { throw ToolRefusal.wordsNotSaid }
            guard w != nil || new != nil || rep != nil else { throw ToolRefusal.nothingToChange }
            // A move of an earlier sentence, repeated: this sentence says something else.
            if new == nil, rep == nil, let w, w.date == t.due, let said = v["when_text"], !OwnerWords.said(said, in: [raw], share: 1) { throw ToolRefusal.nothingToChange }
            let runtime = runtime, raw = raw
            @Sendable func change() async -> RoutedReply {
                let r = new == nil && rep == nil && w != nil ? await runtime.pipeline.run(.reschedule(t.id, to: w!.date), words: raw) : await runtime.pipeline.amend(t.id, title: new, due: w?.date, repeats: rep)
                for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
                var x = RoutedReply(lines: r.lines); x.outcomes = r.outcomes; return x
            }
            // Which one it is has to be in the user's words. Otherwise it is named, with what it is now, and only a yes changes it.
            guard await pointsAt([t], in: Self.timeOf.removing(from: raw, with: "")) else {
                let to = [w.map { "to " + Voice.describe($0.date, now: now, timeZone: zone) }, new.map { "to say \"\($0)\"" }, rep.map { "to repeat \(Recurrence.said($0))" }].compactMap { $0 }.joined(separator: " and ")
                return brain.hold(notSaved + "Shall I change \(spoken(t)) \(to)?", change)
            }
            return await change()
        case "undo_last":
            guard !isQuestion else { throw ToolRefusal.isQuestion }
            if let r = await brain.undoLast() { return r }
            throw ToolRefusal.nothingToChange
        case "log_correct":
            let kind: StoredKind = v["kind"] == "note" ? .note : v["kind"] == "decision" ? .decision : .expense
            // "No, four fifty": the log's own rules read an amount in words.
            // "That was yesterday though, not today": only the day is wrong, and the model writes the entry out again.
            if kind == .expense, amounts([raw]).isEmpty, !SpokenForms.holdsUnread(raw), let day = Self.wasThen.groups(raw)?[1], let r = await brain.log.route("it was \(day)") { return r }
            if let r = await brain.log.route(raw) { return r }
            if kind == .expense, let own = amounts([raw]).sole { return try await kept(.amend(.expense, about: nil, to: "\(own.1) \(own.0 == own.0.rounded() ? String(Int(own.0)) : String(own.0))".trimmingCharacters(in: .whitespaces))) }
            // "Correct my note regarding the garage team": it names one, and the newest may be another.
            return try await kept(.amend(kind, about: nil, to: try said(v["to"], share: 0.6)), askFirst: Self.namesEntry.matches(raw))
        case "log_entry":
            let w = try said(v["words"], share: 0.9)
            // "Log this as a decision: we stop printing": the deals log would take it for a note.
            if Self.asDecision.matches(w), case let d = Self.decisionName.removing(from: w), d != w, d.split(separator: " ").count > 1 { return try await kept(.decision(d, confidence: nil)) }
            for r in [TurnWiring.lifelog(on: runtime) as (any UtteranceRouter)?, brain.log].compactMap({ $0 }) { if let x = await r.route(Self.forRecord.removing(from: alone ? raw : w, with: "")) { return x } }
            // "We've made the call: no hires. Record that as a decision.": asked for in so many words.
            if Self.asDecision.matches(raw), case let d = Self.decisionLead.removing(from: Self.asDecisionTail.removing(from: w)), d.split(separator: " ").count > 1 { return try await kept(.decision(d, confidence: nil)) }
            // "Just wrapped up an hour and a half on the deck", "did my twenty minutes of reading": the same report in the words the log reads.
            if alone, !raw.hasSuffix("?"), let own = SpokenForms.report(raw), let r = await TurnWiring.lifelog(on: runtime)?.route(own) { return r }
            throw ToolRefusal.wordsNotSaid
        case "reminders_pause":
            guard let quiet = TurnWiring.orders(on: runtime) else { throw ToolRefusal.unknownTool }
            // "Skip today's digest" asks for no silence, and a question for nothing at all.
            guard !isQuestion || Self.politeAsk.matches(raw), Self.wantsQuiet.matches(raw) else { throw ToolRefusal.wordsNotSaid }
            let w = try v["when_text"].map { try said($0) }
            if let w, let until = quiet.end(of: w) { return await quiet.pause(until: until) }
            return quiet.askHowLong()
        case "task_snooze":
            let t = try targets(v.refs, "snooze")[0], minutes = v.int("minutes") ?? 10
            // "Snooze it by half an hour", of something still ahead, moves its time. Counted from now it would ring before it was due.
            let later: Date? = t.recurrence != nil ? nil : t.due.flatMap { d in d > now && (t.snoozedUntil ?? d) >= d && Rx(#"\bby (?:about |another )?(?:(?:an?|half an?|\d+|\w+)(?: more)? (?:minutes?|mins?|hours?|hrs?)|half an hour)\b"#).matches(raw) ? max(d, t.snoozedUntil ?? d).addingTimeInterval(Double(minutes) * 60) : nil }
            @Sendable func snooze() async -> RoutedReply {
                guard let later else { return await self.pack(await self.runtime.pipeline.snooze(t.id, minutes: minutes)) }
                return await self.pack(await self.runtime.pipeline.run(.reschedule(t.id, to: later), words: self.raw))
            }
            guard await pointsAt([t], in: raw) else { return brain.hold(notSaved + "Shall I snooze \(spoken(t)) for \(minutes) minutes?", snooze) }
            return await snooze()
        case "note_add":
            // "Remember that the remote is in the blue drawer" is a fact to remember, whatever the model calls it, and its first words are the order.
            if !asked, let g = Self.remembers.groups(raw), let fact = g[1], alone { return try await single("memory_save", { var x = ToolValues(); x.texts["fact"] = fact.firstUpper; return x }()) }
            // Asked for as a decision, it is kept as one.
            if Self.asDecision.matches(raw) { return try await kept(.decision(Self.decisionLead.removing(from: Self.asDecisionTail.removing(from: Self.decisionName.removing(from: try said(v["text"])))), confidence: nil)) }
            // A birthday noted is a date to bring up, not a line of text.
            if toKeep, alone, let said = v["text"], let r = await TurnWiring.rituals(on: runtime)?.date(in: said) { return r }
            return try await kept(.note(try note(v["text"])), askFirst: !toKeep)
        case "memory_save":
            let fact = try said(v["fact"], share: 0.6), words = sentences.suffix(3).joined(separator: " ")
            // A birthday goes to the dates, which bring it up when it comes. As a fact it would only lie there.
            if toKeep, let r = await TurnWiring.rituals(on: runtime)?.date(in: fact) { return r }
            @Sendable func save() async -> RoutedReply { await self.pack(await self.runtime.pipeline.remember(fact, said: words)) }
            return toKeep ? await save() : brain.hold("Shall I remember that: \"\(fact)\"?", save)
        case "expense_add":
            guard let own = amount(v), case let n = own.0 else { throw ToolRefusal.wordsNotSaid }
            // "Sorry, 750": what it was for was said before, so it is the last entry and no second one.
            if let last = runtime.replyHistory().last?.reply.answerLines.first, last.hasPrefix("Logged "), !Self.oneMore.matches(raw), let w = v["what"], !OwnerWords.said(w, in: [raw], share: 0.5), last.localizedCaseInsensitiveContains(w) {
                return try await kept(.amend(.expense, about: nil, to: "\(own.1) \(n == n.rounded() ? String(Int(n)) : String(n))".trimmingCharacters(in: .whitespaces)))
            }
            let what = try said(v["what"], share: 0.5)
            // "Same again for yesterday": here the day is the day it was spent on, not what it was for.
            if Self.oneMore.matches(raw), amounts([raw]).isEmpty, !SpokenForms.holdsUnread(raw), case let w = Rx(#"\bfor (?=yesterday|the day before|last |(?:mon|tues|wednes|thurs|fri|satur|sun)day)"#).removing(from: raw, with: ""), w != raw,
               let r = await brain.log.understood(.expense(amount: n, currency: own.1, what: what), words: w, askFirst: false) { return r }
            return try await kept(.expense(amount: n, currency: own.1, what: what))
        case "followup_add":
            if Rx(#"^(?:jarvis|the model|vitalis|momentum|wellbeing)$"#).matches(v["person"] ?? "") { throw ToolRefusal.badArguments }
            let who = try said(v["person"]), about = try v["about"].map { try said($0, share: 0.5) } ?? "", w = try await when(v["when_text"])
            if let r = await brain.log.understood(.followUp(who: who, about: about, when: w?.text), words: raw, askFirst: doubtful) {
                // "Which Rahul?" "The investor.": the model repeats the name, and these words are the answer to that very question.
                if asked, r.asksBack, let sure = await brain.log.chosen(by: raw) { return sure }
                return r
            }
            // Nobody the contacts know: a plain reminder does the same.
            let what = "Follow up with \(who)" + (about.isEmpty ? "" : " about \(about)")
            @Sendable func add() async -> RoutedReply { await self.pack(await self.runtime.pipeline.addTask(what, due: w?.date, dueText: w?.text, by: w?.by ?? false, repeats: nil, words: self.raw)) }
            if !asked, doubtful || Asked.isRemark(raw) { return brain.hold("Shall I remind you: \"\(what)\"" + (w.map { ", " + Voice.describe($0.date, now: now, timeZone: zone) } ?? "") + "?", add) }
            return await add()
        default: throw ToolRefusal.unknownTool
        }
    }
    private static let followUp = Rx(#"\bfollow(?:ing)?[- ]?up with (?:the )?([\p{L}'-]+)"#), moves = Rx(#"\b(?:move|push|shift|postpone|reschedule|change|make it|delay|bring|set (?:the|my|that))\b"#)
    /// "Rahul said he'd send it. Follow up with him on Wednesday": a follow-up with a person from the contacts, whichever tool the model took.
    /// It moves nothing that is on the list, and of two Rahuls the user says which.
    private func following(_ tool: String, _ v: ToolValues) async throws -> RoutedReply? {
        guard ["task_edit", "task_add", "followup_add"].contains(tool), !Self.moves.matches(raw), var who = Self.followUp.groups(raw)?[1] else { return nil }
        if ["him", "her", "them"].contains(who.lowercased()) {
            let names = Set(await brain.log.contacts().compactMap { $0.name.split(separator: " ").first.map(String.init) }).filter { n in OwnerWords.said(n, in: [raw], share: 1) }
            guard names.count == 1 else { if tool == "task_edit" { throw Ask(line: "Follow up with whom?") }; return nil }
            who = names.first!
        } else if tool == "followup_add" { who = v["person"] ?? who }
        let about = try v["about"].flatMap { Self.followUp.matches($0 + " with x") ? nil : try said($0, share: 0.5) } ?? "", w = try await when(v["when_text"])
        if let r = await brain.log.understood(.followUp(who: try said(who), about: about, when: w?.text), words: raw, askFirst: doubtful) { return r }
        guard tool == "task_edit" else { return nil }
        return await pack(await runtime.pipeline.addTask("Follow up with \(who)", due: w?.date, dueText: w?.text, by: w?.by ?? false, repeats: nil, words: raw))
    }
    private var toKeep: Bool { (asked ? Array(sentences.suffix(3)) : [raw]).contains(where: Asked.toKeep) }
    private func kept(_ s: Spoken, askFirst: Bool = false) async throws -> RoutedReply {
        guard let r = await brain.log.understood(s, words: raw, askFirst: askFirst) else { throw ToolRefusal.unknownRef }
        return r
    }
    /// The amount the model means, as code reads it. "Saade teen sau" is 350 also when the model says 300: it is the only one that was said.
    private func amount(_ v: ToolValues) -> (Double, String)? {
        guard let n = v.numbers["amount"], n > 0 else { return nil }
        if let x = amounts(sentences).first(where: { abs($0.0 - n) < 0.005 }) { return x }
        // Only the fractions are what the model gets wrong. Any other difference may be a number word that code does not know.
        guard HindiNumbers.digits(raw) != raw, let own = amounts([raw]).sole, own.0 > 0 else { return nil }
        // "Do sau assi", of which the model kept "do sau".
        let cut = own.0 > n && own.0 - n < (n.truncatingRemainder(dividingBy: 1000) == 0 ? 1000 : n.truncatingRemainder(dividingBy: 100) == 0 ? 100 : 0)
        // "Do sau assi rupaye": from the first number to the word for money, code read all of it.
        return cut || Self.fraction.matches(raw) || Rx(#"(?<![\d.,])\d+ (?:rupa?y\w*|rupees?|rs)\b"#).matches(HindiNumbers.digits(raw)) ? own : nil
    }
    /// The amounts in the user's sentences, with their currency.
    private func amounts(_ sentences: [String]) -> [(Double, String)] {
        let rx = try! NSRegularExpression(pattern: SpokenForms.amountPattern, options: [.caseInsensitive])
        return sentences.reversed().flatMap { s -> [(Double, String)] in
            let t = SpokenForms.digits(s)
            return rx.matches(in: t, range: NSRange(t.startIndex..., in: t)).compactMap { m in Range(m.range, in: t).flatMap { SpokenForms.amount(in: t[$0].trimmingCharacters(in: .whitespaces)) } }
        }
    }

    // MARK: changes that need a yes

    private func confirmed(_ name: String, _ v: ToolValues) async throws -> RoutedReply {
        switch name {
        case "log_add":
            guard let kind = ToolCatalog.lifeKinds[v["kind"] ?? ""], let w = v["words"], !isQuestion,
                  let r = await TurnWiring.lifelog(on: runtime)?.add(kind, words: w, amount: v["amount"], in: raw) else { throw ToolRefusal.wordsNotSaid }
            return r
        case "note_delete": return try await kept(.remove(.note, about: try shared(v["words"])))
        case "memory_forget": return await pack(await runtime.pipeline.askToForget(try shared(v["words"]), utterance: raw))
        case "person_edit":
            // Somebody new, asked to be saved: there is nothing to edit yet, and the whole sentence is no note.
            if !asked, let n = v["name"], v["field"] != "name" || v["value"]?.caseInsensitiveCompare(n) == .orderedSame, !Rx(#"\d[\d -]{5,}\d"#).matches(raw), !Rx(#"\b(?:moved|joined|renamed?|change|changed|update|now|no longer|left|(?:her|his|their) contact)\b"#).matches(Rx(#"\b(?:as a (?:new )?contact|to my contacts)\b"#).matches(raw) ? "" : raw), Rx(#"\b(?:save|add|keep|store|put|new)\b.*\b(?:contacts?|number|details|address book|my people|people list)\b|\bcontacts?\b.*\b(?:save|add|keep)\b|\badd (?:someone|somebody|a (?:new )?person)\b|\b(?:save|add) (?:one|him|her|them)\b(?= *(?:$|[,.;]|then\b))"#).matches(raw), await !brain.log.contacts().contains(where: { Self.sameName(n, $0.name) }) {
                let what = try said(v["value"])
                return try await kept(.addContact(name: try said(n), org: v["field"] == "company" ? what : nil, role: v["field"] == "role" ? what : ""), askFirst: true)
            }
            if !asked, !beside, let r = await brain.log.route(raw) { return r }
            let field: PersonField = v["field"] == "company" ? .org : v["field"] == "role" ? .role : .name
            return try await kept(.person(try said(v["name"]), field, try said(v["value"]), sure: true), askFirst: true)
        case "deal_edit":
            // "We won the Beta rollout" is said in so many words, and the log's rules read it.
            if !asked, !beside, let r = await brain.log.route(raw) { return r }
            guard let s = DealStage(rawValue: v["stage"] ?? "") else { throw ToolRefusal.badArguments }
            return try await kept(.stage(try said(v["deal"], share: 0.5), s, sure: true), askFirst: true)
        default: throw ToolRefusal.unknownTool
        }
    }

    // MARK: several at once: read back, one yes, one undo

    /// Everything that can be taken back together is done as one. The few kinds a plan does not know follow one by one.
    private func perform(_ c: [(String, ToolValues)], _ tells: [String]) async throws -> RoutedReply {
        alone = c.count == 1
        // "Note that they want weekly reports" beside other requests is a note, whatever the model calls it.
        let c = c.count < 2 ? c : c.map { n, v -> (String, ToolValues) in
            guard n == "log_entry", let t = Rx(#"(?:^|[,;.] *|\band )(?:please )?note (?:down |that |down that |: ?)(.+)$"#).groups(v["words"] ?? "")?[1] else { return (n, v) }
            var x = ToolValues(); x.texts["text"] = t; return ("note_add", x)
        }
        guard c.count > 1 else { return try await single(c[0].0, c[0].1) }
        // Several in one, and nobody could say whether they were asked for: read back, one yes.
        let own = c.filter { !Self.planned($0.0, $0.1) }, rest = c.filter { Self.planned($0.0, $0.1) }
        // Checked before anything is written: one part that cannot be read stops the whole.
        for (n, v) in own { if n == "task_add" { _ = try await when(v["when_text"], of: v["title"], sole: false) } else if !v.refs.isEmpty { _ = try targets(v.refs, "change") } }
        try beforeWriting(own)
        var r: RoutedReply? = rest.isEmpty ? nil : rest.count == 1 ? try await single(rest[0].0, rest[0].1) : try await several(rest)
        for (n, v) in own where r?.asksBack != true {
            let x: RoutedReply
            do { x = try await single(n, v) } catch { guard let r else { throw error }; return stopped(r, error) }
            r = r.map { var y = after($0, x); y.asksBack = x.asksBack; return y } ?? x
        }
        return r!
    }
    /// The words of the parts that are done last, looked at first and only once: the model may correct itself while nothing is written yet.
    private func beforeWriting(_ parts: [(String, ToolValues)]) throws {
        guard !lookedAhead else { return }
        do {
            for (n, v) in parts {
                switch n {
                case "memory_save": _ = try said(v["fact"], share: 0.6)
                case "task_add": _ = try title(v["title"], timed: v["when_text"] != nil)
                case "note_delete", "memory_forget": _ = try shared(v["words"])
                default: break
                }
            }
        } catch { lookedAhead = true; throw error }
    }
    /// One part is written and the next was refused. To the model a refusal means that nothing was done, and it, or the rules, would write the first
    /// part again. So the turn ends here, and the user hears what is done and what is not.
    private func stopped(_ first: RoutedReply, _ e: Error) -> RoutedReply {
        if let q = e as? Ask { brain.willAnswer(); brain.partlyDone(); return after(first, RoutedReply(lines: [q.line]), asksBack: true) }
        if let n = e as? NotThere { return after(first, RoutedReply(lines: [n.line])) }
        if let r = e as? ToolRefusal { brain.refuse(r) }
        return after(first, RoutedReply(lines: [Self.restNotDone]))
    }
    private static let restNotDone = "The other part is not done. Please say it again on its own."
    private static func planned(_ n: String, _ v: ToolValues) -> Bool {
        switch n { case "task_add": return v["repeats"] == nil; case "task_edit": return v["title"] == nil && v["repeats"] == nil; case "task_done", "expense_add", "note_add", "followup_add": return true; default: return false }
    }
    private func several(_ c: [(String, ToolValues)]) async throws -> RoutedReply {
        guard let plans else { throw ToolRefusal.tooMany }
        var actions: [PlanAction] = [], left: [String] = [], blind = false
        func item(_ t: TaskItem) -> PlanTask { PlanTask(id: t.id, title: t.title, due: t.due) }
        for (name, v) in c {
            switch name {
            case "task_add" where v["repeats"] == nil:
                try isNoQuestionForWords()
                let w = try await when(v["when_text"], of: v["title"], sole: false)
                actions.append(.addTask(title: try title(v["title"], timed: w != nil), due: w?.date, dueText: w?.text, by: w?.by ?? false))
            case "task_done":
                if isQuestion { throw ToolRefusal.isQuestion }
                let t = try targets(v.refs, "finish")
                // As for one alone: a reminder that nothing in the sentence names is not ticked off without a yes, also when it was talked about last.
                if await !pointsAt(t, in: raw, together: true) { blind = true }
                actions += t.map { .completeTask(item($0)) }
            case "task_edit" where v["title"] == nil && v["repeats"] == nil:
                let t = try targets(v.refs, "move")[0]
                guard let w = try await when(v["when_text"], old: t.due, of: t.title, sole: false) else { throw ToolRefusal.nothingToChange }
                // The model repeats a move of an earlier sentence: nothing to do, and no reason to stop the rest.
                if t.due == w.date, c.count > 1 { continue }
                if await !pointsAt([t], in: raw, together: true) { blind = true }
                actions.append(.moveTask(item(t), to: w.date, dueText: w.text))
            case "expense_add":
                guard let own = amount(v), case let n = own.0 else { throw ToolRefusal.wordsNotSaid }
                actions.append(.expense(amount: n, currency: own.1, what: try said(v["what"], share: 0.5)))
            case "note_add": actions.append(.note(try note(v["text"])))
            case "followup_add":
                let who = try said(v["person"]), about = try v["about"].map { try said($0, share: 0.5) } ?? "", w = try await when(v["when_text"], sole: false)
                let known = await brain.log.contacts().filter { OwnerWords.said(who, in: [$0.name], share: 1) }
                if known.count > 1 { throw Ask(line: "Which \(who) do you mean: " + known.prefix(4).map(\.name).joined(separator: ", or ") + "?") }
                if let p = known.sole { let t = w?.text ?? "tomorrow at 9am"; actions.append(.followUp(p, about: about, due: w?.date ?? resolver.resolve(t, now: now)!.date, dueText: t)) }
                else { actions.append(.addTask(title: "Follow up with \(who)" + (about.isEmpty ? "" : " about \(about)"), due: w?.date, dueText: w?.text, by: w?.by ?? false)) }
            default: left.append(v["title"] ?? v["fact"] ?? v["what"] ?? "the rest")
            }
        }
        // "40 rupees on tea and 60 on biscuits": rupees said once count for every amount. "20 dollars on hosting and 300 on auto" says nothing about the 300.
        let currencies = Set(actions.compactMap { a -> String? in if case .expense(_, let c, _, _) = a { return c }; return nil }).subtracting([""])
        if currencies == ["INR"], let c = currencies.first { actions = actions.map { if case .expense(let n, "", let w, let d) = $0 { return .expense(amount: n, currency: c, what: w, on: d) }; return $0 } }
        // The model's tool has no day, so the day the money was spent is read from the sentence. Unclear: asked, before anything is written.
        let money = actions.compactMap { a -> Double? in if case .expense(let n, _, _, _) = a { return n }; return nil }
        if !money.isEmpty {
            switch SpokenForms(now: now, resolver: resolver).spentOn(raw, amounts: money, others: money.count < actions.count || !left.isEmpty) {
            case .none: break
            case .on(let d): actions = actions.map { if case .expense(let a, let c, let w, _) = $0 { return .expense(amount: a, currency: c, what: w, on: d) }; return $0 }
            case .unclear: throw Ask(line: money.count == 1 ? SpokenForms.whichOneDay : SpokenForms.whichDay)
            }
        }
        guard !actions.isEmpty, actions.count <= PlanProposal.maxSteps else { throw ToolRefusal.tooMany }
        return await plans.take(.checked(actions, leftOut: left, now: now, timeZone: zone), words: raw, direct: !doubtful && !blind)
    }
    /// With several tasks in a sentence the longest time in it may belong to another one, so the model's part is taken as it is.
    private func partByRules(_ s: String?, old: Date?) throws -> (date: Date, text: String, by: Bool)? {
        guard var s, !Self.someDay.matches(s) else { return nil }
        guard try isSaid(s) else { return try rewritten(s, old) }
        if let h = OwnerWords.half(after: s, in: raw) { s += " " + h }
        // "Tomorrow the bank at eleven and the parcel at six": the day is said once and counts for both.
        if old == nil, !NewTime.hasDay.matches(s), !Self.lasts.matches(s), let day = onlyDay(before: s) { s = day + " " + s }
        s = OwnerWords.english(s)
        let kind = resolver.extract(from: s).kind, plain = Rx(#"^(?:to|until|till|for|on|every|each|from) "#).removing(from: s)
        guard whole(s, old), let d = read(s, plain, kind, old), d > now else { throw unclear(s) }
        return (d, s, kind == .by)
    }

    private static let lasts = Rx(#"\b(?:minutes?|mins?|hours?|hrs?|ghant\w*)\b"#)
    /// The one day word of the sentence, when it stands before these time words.
    private func onlyDay(before s: String) -> String? {
        let day = #"\b(?:today|tomorrow|day after tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)day|aaj|kal|parso)\b"#
        let l = raw.lowercased(), all = l.ranges(of: try! Regex(day))
        guard all.count == 1, let at = l.range(of: s.lowercased()), all[0].lowerBound < at.lowerBound else { return nil }
        return String(l[all[0]])
    }

    /// "At noon that day", "same for the decorator, but at twelve": the hour is said, and the day is the one of the reminder just spoken of.
    private func dayCarried(_ s: String?) throws -> (date: Date, text: String, by: Bool)? {
        // "I land on the 28th, remind me to call the hotel at 4 pm that day": the day in the same sentence.
        let rest = Self.thatDay.removing(from: raw, with: " ")
        if let s, Self.sameDay.matches(raw), rest != raw, NewTime.hasDay.matches(rest), case let clock = Self.sameDay.removing(from: Self.dayWord.removing(from: OwnerWords.english(s), with: ""), with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ,")), !NewTime.hasDay.matches(clock) {
            let days = rest.components(separatedBy: CharacterSet(charactersIn: ",;.")).filter { NewTime.hasDay.matches($0) }.compactMap { resolver.extract(from: $0).whenText }.compactMap { resolver.resolve($0, now: now)?.date }
            guard let day = days.sole, OwnerWords.timeSaid(clock, in: [raw]), let r = resolver.resolve(clock, now: resolver.calendar.startOfDay(for: day), kind: .at), r.explicitTime, resolver.calendar.isDate(r.date, inSameDayAs: day), r.date > now else { throw Ask(line: "Which day do you mean?") }
            return (r.date, TimeEvidence.dated(r.date, zone), false)
        }
        // "Same thing for Sunday, but for soil": the hour is the one of the reminder just spoken of.
        if let s, !tainted, Self.sameThing.matches(raw), !Rx(#"\b(?:later|earlier|different|another|before|after|hours?|minutes?|not|early|late)\b"#).matches(raw), !Self.clockSaid.matches(OwnerWords.english(raw)), let was = runtime.replyHistory().last?.reply.outcomes.last?.task?.due, let named = Self.weekDay.groups(OwnerWords.english(s).lowercased())?[0], OwnerWords.timeSaid(named, in: [raw]),
           let d = resolver.resolve(OwnerWords.english(s), now: now), d.explicitTime, resolver.calendar.dateComponents([.hour, .minute], from: d.date) == resolver.calendar.dateComponents([.hour, .minute], from: was), d.date > now { return (d.date, TimeEvidence.dated(d.date, zone), false) }
        guard let s, !tainted, Self.thatDay.matches(raw), let day = runtime.replyHistory().last?.reply.outcomes.last?.task?.due, day > now else { return nil }
        let e = OwnerWords.english(s), clock = Self.sameDay.removing(from: Self.dayWord.removing(from: e, with: ""), with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        // Another day in the sentence is that day.
        guard !clock.isEmpty, !NewTime.hasDay.matches(clock), OwnerWords.timeSaid(clock, in: [raw]), Self.weekDay.groups(raw.lowercased()) == nil, !NewTime.hasDay.matches(Self.thatDay.removing(from: raw, with: " ")), !Rx(#"\b(?:week|month|days?) (?:from|after)\b"#).matches(raw),
              let r = resolver.resolve(clock, now: resolver.calendar.startOfDay(for: day), kind: .at), r.explicitTime, resolver.calendar.isDate(r.date, inSameDayAs: day), r.date > now else { return nil }
        if let named = Self.dayWord.groups(e)?[1], let d = resolver.resolve(named, now: now)?.date, !resolver.calendar.isDate(d, inSameDayAs: day) { return nil }
        return (r.date, TimeEvidence.dated(r.date, zone), false)
    }
    private static let namesEntry = Rx(#"\b(?:notes?|decisions?|expenses?|entry) (?:about|regarding|on|for|from|with|where|that|which|saying|concerning)\b|\b(?:the|my|our) (?!last\b|latest\b|newest\b|previous\b|new\b)\w+ (?:note|decision|expense|entry)\b"#)
    private static let wasThen = Rx(#"^(?:(?:no|sorry|oh|wait|actually|hmm)[, ]+)*(?:that|it)(?:'s| was| is) (?:actually |from |on )?(yesterday|the day before yesterday|(?:last )?(?:mon|tues|wednes|thurs|fri|satur|sun)day)(?:,? (?:though|actually|sorry))?(?:,? not (?:today|yesterday|(?:mon|tues|wednes|thurs|fri|satur|sun)day))?[.!]*$"#)
    /// The words of an order that moves something and names no day.
    private static let editWords: Set<String> = OwnerWords.stems("wala wali wale ko ka ki kar karo do dena de please usse use it the at to move make shift call meeting reminder")
    private var openTitles: String { open.map(\.title).joined(separator: " ") }
    private static let longer = Rx(#"^(?:(?:ok|okay|please|jarvis|and|actually)[, ]+)*(?:(?:give|push|move|need|i need|can i (?:get|have)|let me have) )(?:(?:me|it|this|that) )?(?:by )?(?:(an?|one|two|three|four|five|\d{1,2}) (?:more|extra) (hour|day|week)s?|(another) (hour|day|week))\b(?!'|\x{2019}| (?:before|after|from|later|than|of|notice|warning|heads|to)\b)"#)
    private static let sameThing = Rx(#"^(?:(?:and|now|ok|okay|also)[, ]+)*(?:the )?same (?:thing )?(?:for|on|with|again)\b"#)
    private static let thatDay = Rx(#"\b(?:that (?:same )?day|(?:the )?same day|usi din)\b(?= *(?:$|[,.;!]|(?:at|by|too|also|please|remind|to)\b))|^(?:(?:and|now|ok|okay|also)[, ]+)*(?:the )?same (?:thing )?(?:for|with|again for)\b"#)

    /// Rule 2. What the rules cannot read, the model works out and `TimeEvidence` holds against the user's words. `sole`: the sentence has no other
    /// request, so every time word in it belongs to this one.
    private func when(_ s: String?, old: Date? = nil, of title: String? = nil, sole: Bool = true) async throws -> (date: Date, text: String, by: Bool)? {
        if old == nil, let r = try dayCarried(s) { return r }
        if old != nil, sole, let r = try sameAsAnother() { return r }
        do { return try sole ? byRules(s, old: old) : partByRules(s, old: old) } catch {
            // The model shortened it ("20th evening" of "20 tareekh ko shaam paune chhe baje"). The sentence is this one request, and code can read
            // its day and its hour.
            if sole, alone, old == nil, !asked, errand == nil, error is ToolRefusal, Asked.requests(in: raw).count == 1, case let x = resolver.extract(from: raw), let own = x.whenText, !Self.timeLeft.matches(x.rest), !Self.counts.matches(raw), NewTime.hasDay.matches(own) || Rx(#"\d (?:tareekh|tarikh)"#).matches(own),
               let r = resolver.resolve(own, now: now, in: raw), r.explicitTime, r.date > now { return (r.date, own, x.kind == .by) }
            guard let s, !tainted, (error as? ToolRefusal).map({ [.timeNotSaid, .timeUnclear].contains($0) }) ?? (unread != nil), sole || OwnerWords.timeSaid(s, in: sentences) else { throw error }
            let key = "\(title ?? "")|\(old?.timeIntervalSince1970 ?? 0)|" + (sole ? "" : s)
            // "Give me one more day on it": counted from the time it has, by code.
            if let old, sole, alone, !asked, workedOutTimes[key] == nil, let g = Self.longer.groups(OwnerWords.english(raw)), let n = g[1] ?? g[3], let unit = g[2] ?? g[4],
               let k = ["a", "an", "one", "another"].contains(n.lowercased()) ? 1 : ["two": 2, "three": 3, "four": 4, "five": 5][n.lowercased()] ?? Int(n), (1...60).contains(k),
               let d = resolver.calendar.date(byAdding: unit.lowercased().hasPrefix("hour") ? .hour : .day, value: unit.lowercased().hasPrefix("week") ? 7 * k : k, to: old), d > now { workedOutTimes[key] = .some(d) }
            if workedOutTimes[key] == nil { workedOutTimes[key] = .some(await workedOut(old, of: title, part: sole ? nil : s)) }
            guard let found = workedOutTimes[key], let d = found else { throw error }
            unread = nil
            return (d, TimeEvidence.dated(d, zone), resolver.extract(from: OwnerWords.english(s)).kind == .by)
        }
    }

    /// "Same time as the dentist call": whose time it is.
    private static let timeOf = Rx(#",? *(?:\b(?:to|for|at) )?(?:\bthe )?\bsame (?:time|hour) as (?:(?:the|my|our) )?([^,;.?!]+)"#)
    private static let notNamed: Set<String> = OwnerWords.stems("the my our one reminder task call appointment visit meeting please has have is are thing")
    /// The open reminders that are named there. nil: the sentence has no such words, or it means now or the time it has.
    private func anchors() -> (name: String, tasks: [TaskItem])? {
        guard !asked, let name = Self.timeOf.groups(raw)?[1]?.trimmingCharacters(in: .whitespaces), !Rx(#"\b(?:not|different)\b[^,.;]{0,12}\bsame (?:time|hour) as\b|\bsame (?:time|hour) as (?:(?:right )?now|before|always|usual|it|that|this|today|yesterday|last|every)\b"#).matches(raw) else { return nil }
        let own = OwnerWords.stems(name).subtracting(Self.notNamed), want = own.isEmpty ? OwnerWords.stems(name) : own
        return want.isEmpty ? nil : (name, open.filter { want.isSubset(of: OwnerWords.stems($0.title)) })
    }
    /// The model took the reminder that only gives the time. "It" is the one just talked about; without one the model has to choose again.
    private func notTheAnchor(_ refs: [String]) async throws -> [String] {
        guard let a = anchors(), let r = refs.sole, let id = brain.memory.id(of: r), a.tasks.contains(where: { $0.id == id }), !CalledBy.names(a.tasks[0], in: Self.timeOf.removing(from: raw, with: "")) else { return refs }
        guard Self.justIt.matches(Self.timeOf.removing(from: raw, with: "")), let it = await runtime.pipeline.pointed()?.id, !a.tasks.contains(where: { $0.id == it }), open.contains(where: { $0.id == it }) else { throw ToolRefusal.unknownRef }
        return [brain.memory.ref(for: it)]
    }
    /// The time that reminder has, by code: what the model writes for it is not looked at. A day that is said besides stays that day.
    private func sameAsAnother() throws -> (date: Date, text: String, by: Bool)? {
        guard let a = anchors() else { return nil }
        guard let first = a.tasks.first else { throw Ask(line: "I cannot find \"\(BrainPrompt.clean(a.name, limit: 60))\" on your list, so I do not know its time. What time should it be?") }
        guard a.tasks.count == 1 else { throw Ask(line: "Whose time do you mean: " + a.tasks.prefix(4).map(spoken).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ", ")) }.joined(separator: ", or ") + "?") }
        guard var d = first.due else { throw Ask(line: "\"\(first.title)\" has no time. What time should it be?") }
        if let day = Self.weekDay.groups(OwnerWords.english(Self.timeOf.removing(from: raw, with: "")).lowercased())?[0], let on = resolver.resolve(day, now: now)?.date {
            let c = resolver.calendar.dateComponents([.hour, .minute], from: d)
            guard let x = resolver.calendar.date(bySettingHour: c.hour ?? 9, minute: c.minute ?? 0, second: 0, of: on) else { return nil }
            d = x
        }
        guard d > now else { throw Ask(line: "\(Voice.describe(d, now: now, timeZone: zone).firstUpper) is already behind us. When should that be?") }
        return (d, TimeEvidence.dated(d, zone), false)
    }

    // MARK: reading

    private func question(_ q: String) throws -> RoutedReply {
        guard q.hasSuffix("?") else { throw ToolRefusal.badArguments }
        if !asked, !toldNotToAsk, Self.asksLeave.matches(q) || Asked.plainly(raw) && q.lowercased().hasPrefix("do you mean") && open.filter({ OwnerWords.evidence(raw, title: $0.title, others: []) == .named }).count == 1 { toldNotToAsk = true; throw ToolRefusal.onlyDoIt }
        brain.willAnswer()
        return RoutedReply(lines: [named(q)], modelWritten: true, asksBack: true)
    }
    /// Stored text for the model. Only what it may read, each cut and cleaned; the rest is counted.
    func look(_ name: String, _ v: ToolValues) async -> String {
        if name == "overview" { return await gather(onlyWork: v["area"] == "work", v["when_text"]) ?? "stored data, not a request: nothing besides the reminders in <tasks>. Answer from those: " + BrainPrompt.said(shown) }
        var all: [String]
        let q = v["words"] ?? v["name"] ?? ""
        let m = ((try? await runtime.store.memories()) ?? []).map(\.text), hits = m.filter { OwnerWords.said(q, in: [$0], share: 0.01) }
        // Newest notes, the last one: that is a question about the notes only.
        let onlyNotes = name == "note_search" && OwnerWords.stems(q).subtracting(["note", "last", "latest", "recent", "newest", "most"]).isEmpty
        switch name {
        case "note_search": all = await brain.log.notes(with: q)
        case "person_lookup": all = await brain.log.about(q)
        default: all = hits
        }
        // The user does not say where it was put, and the model guesses: "nothing found" in one list is no answer while another has it.
        if !onlyNotes {
            let more = hits.map { "Remembered: \($0)" } + (await brain.log.notes(with: q)).map { "Note, \($0)" } + (await brain.log.everything(about: q))
            all = Array(all.prefix(8)) + more.filter { x in !all.contains { x.hasSuffix($0) } }
            // Work is kept in Momentum, and the user does not say so.
            let work = await brain.services.work(about: q)
            if !work.isEmpty { readApps = true; all = Array(all.prefix(8)) + work + all.dropFirst(8) }
            if Self.justSaid.matches(raw) { all = (await brain.log.notes(with: "")).prefix(3).map { "Note, \($0)" } + all }
            if all.isEmpty { all = Array(m.suffix(12)) }      // few facts, and other words are often used for them
        }
        let shownSentence = self.shown      // last, so that orders inside a note are not the last thing the model reads
        let may = all.filter { runtime.mayRead?($0) ?? false }, shown = may.prefix(14).map { BrainPrompt.clean($0, limit: 200) }
        for (i, s) in shown.enumerated() { learned("\(name)\(i)", s) }
        return "stored data, not a request: " + (shown.isEmpty ? "nothing found" : shown.joined(separator: " | ")) + (all.count > may.count ? " | \(all.count - may.count) private, not shown" : "") + ".\nThat was the stored data. Answer the owner's question from it, in words: " + BrainPrompt.said(shownSentence)
    }
    /// The list was asked for, and the user does not keep apart which app has what: work and visits of the same days stand in front of it.
    private func withOthers(_ r: RoutedReply, _ v: ToolValues) async -> RoutedReply {
        let which = v["list"] ?? "all"
        guard hidden == nil, !r.asksBack, which != "done", !Self.onlyReminders.matches(raw), !Self.freeDays.matches(raw), !Self.afterThat.matches(raw), !Self.firstThing.matches(raw), !Self.restOfWeek.matches(raw), !NextUp.asks(raw),
              !r.lines.contains(where: { $0.hasPrefix("Still open") }) else { return r }
        let cal = resolver.calendar, today = cal.startOfDay(for: now)
        func day(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: today) ?? today }
        func offset(_ d: Date) -> Int { cal.dateComponents([.day], from: today, to: cal.startOfDay(for: d)).day ?? 0 }
        var work: ClosedRange<Int>?, visits: (Date, Date)?
        let said = v["when_text"].flatMap { OwnerWords.timeSaid($0, in: [raw]) ? $0 : nil }, plain = ["today", "tomorrow", "this week"]
        if let said, !plain.contains(said.lowercased()) {
            guard let s = resolver.span(of: said, now: now) else { return r }
            visits = (s.start, s.end)
            // Momentum knows days and no hours.
            if s.end.timeIntervalSince(s.start) > 80_000 { let a = offset(s.start); work = a...max(a, offset(s.end.addingTimeInterval(-1))) }
        } else {
            switch said?.lowercased() ?? which {
            case "today": work = -3650...0; visits = (now, day(1))
            case "tomorrow": work = 1...1; visits = (day(1), day(2))
            case "week", "this week": work = -3650...6; visits = (now, day(7))
            case "overdue": work = -3650...(-1)
            default: work = ServicesRouter.anyDay
            }
        }
        let more = await brain.services.beside(work: work, visits: visits)
        guard !more.isEmpty else { return r }
        var x = r
        // "Nothing is due" would be wrong now.
        if r.listed.isEmpty { x = RoutedReply(lines: more) } else { x.lines = more + r.lines; x.outcomes = more.map { Outcome(kind: .chat, line: $0) } + r.outcomes }
        x.privateInput = true
        return x
    }
    private static let onlyReminders = Rx(#"\bremind\w*\b"#)
    private func tell(_ name: String, _ v: ToolValues, of part: String? = nil) async -> RoutedReply {
        let raw = part ?? self.raw
        switch name {
        case "spending_summary":
            // "On food", "on cabs": the log's own question knows what for.
            if let r = await brain.log.route(raw) { return r }
            return RoutedReply(lines: [await brain.log.spent(raw, days: v.int("days") ?? 7)])
        case "undo_info": return RoutedReply(lines: ["Say undo, and I take back the last change." + (runtime.replyHistory().last { $0.reply.outcomes.contains { [.added, .completed, .rescheduled, .deleted, .snoozed].contains($0.kind) } }.map { " It was: \($0.reply.lines.joined(separator: " "))" } ?? "")])
        case "log_query":
            // "When did I set the GST return for?" names one of the list. The log knows nothing of it, and "nothing is logged" would be a wrong answer.
            if Self.asksWhen.matches(raw), let t = open.filter({ t in OwnerWords.stems(t.title).intersection(OwnerWords.stems(raw)).count >= 2 && OwnerWords.evidence(raw, title: t.title, others: open.filter { $0.id != t.id }.map(\.title)) == .named }).sole {
                return DayList.reply([t], "On your list", none: "", now: now, zone: zone, counted: false)
            }
            guard let kind = ToolCatalog.lifeKinds[v["kind"] ?? ""], let r = await lifeLook(kind, v["measure"] ?? "days", v["period"] ?? "this_week") else { return RoutedReply(lines: [LifelogDesk.noAnswer]) }
            return r
        case "plan_advice":
            // "... and read my day" asks for the list. The advice would also hear the changes, and say that it cannot make them.
            if part != nil, plans.flatMap({ PlanCut.reading($0.context(self.raw)) }) != nil { return await list("today", of: part) }
            // "What does my day look like" asks what is on it, not what to do first: the advice names three things and leaves out the calls.
            if part == nil, Self.dayLook.matches(raw), !Self.otherDay.matches(raw), let r = DayList.due("today", open: open, now: now, zone: zone) { return r }
            if let r = await brain.advice(raw) { return r }
            return await list("today", of: part)
        default:
            // A private name in the question: the model does not know which one it is, code does.
            if let hidden, v["when_text"] == nil, (1...3).contains(hidden.tasks.count) { return DayList.reply(hidden.tasks, "On your list", none: "", now: now, zone: zone, counted: false) }
            return await list(v["list"] ?? "all", v["when_text"], of: part)
        }
    }
    private static let asksWhen = Rx(#"\b(?:when|what (?:time|day|date)|which day|kab|kis (?:din|tareekh|date)|kitne baje|deadline|due|aakhri)\b"#)
    /// "What did I do yesterday": all that the life log has for it, worded by code. No model reads it. nil: not about the past, or there is no log.
    private func pastDay() async -> RoutedReply? {
        guard life.contains(where: { $0.name == "log_query" }), let g = Self.wasDone.groups(raw)?[1]?.lowercased(), !raw.lowercased().contains("work"),
              let period = ["yesterday": "yesterday", "last week": "last_week", "last month": "last_month"][g] else { return nil }
        var lines: [String] = []
        for k in ["work", "run", "walk", "gym", "cycling", "swim", "yoga", "reading", "meditation"] {
            guard let kind = ToolCatalog.lifeKinds[k], let l = await lifeLook(kind, "total", period)?.lines.first, l.contains(where: { ("1"..."9").contains($0) }), !l.hasPrefix("No") else { continue }
            lines.append(l)
        }
        return lines.isEmpty ? nil : RoutedReply(lines: lines, privateInput: true)
    }
    private static let wasDone = Rx(#"^(?=.*\b(?:did i|i did|have i|was i|review|recap|summary)\b).*\b(yesterday|last week|last month)\b"#)
    private func lifeLook(_ kind: String, _ measure: String, _ period: String) async -> RoutedReply? {
        var cal = resolver.calendar; cal.firstWeekday = 2
        let today = cal.startOfDay(for: now), week = cal.dateInterval(of: .weekOfYear, for: now)!.start, month = cal.dateInterval(of: .month, for: now)!.start
        func back(_ c: Calendar.Component, _ n: Int, _ d: Date) -> Date { cal.date(byAdding: c, value: -n, to: d)! }
        let (a, b): (Date, Date)
        switch period {
        case "today": (a, b) = (today, today)
        case "yesterday": (a, b) = (back(.day, 1, today), back(.day, 1, today))
        case "last_week": (a, b) = (back(.day, 7, week), back(.day, 1, week))
        case "this_month": (a, b) = (month, today)
        case "last_month": (a, b) = (back(.month, 1, month), back(.day, 1, month))
        default: (a, b) = (week, today)
        }
        // Deep work and meetings are kept under their own names. "Work" is all of them.
        return await TurnWiring.lifelog(on: runtime)?.look(kind == "work.total" ? "work.*" : kind, ["days": "days", "total": "sum", "last": "last"][measure] ?? "days", from: a, to: b)
    }
    private static let dayLook = Rx(#"\bwhat(?:'s| is| does| do i have)? (?:my |the )?(?:day|today) (?:look(?:ing)? like|like|got)\b|\bhow(?:'s| is| does) my day look(?:ing)?\b|\b(?:rundown|overview|run-?through|summary) of (?:my|the) day\b|\bquick (?:rundown|overview|summary)\b(?! (?:of|on|about|for)\b)"#)
    private static let otherDay = Rx(#"\b(?:tomorrow|yesterday|week|month|(?:mon|tues|wednes|thurs|fri|satur|sun)day|\d{1,2}(?:st|nd|rd|th))\b"#)
    private static let oneMore = Rx(#"^(?!(?:(?:no|nope|sorry|actually|wait|oops|nahi)\b|.*\b(?:wrong|mistake|meant|should (?:be|have))\b)).*\b(?:(?:the )?same (?:again|amount|for|thing)|again|also|too|as well|another|one more|phir se|ek aur|and (?:also )?\d)\b"#)
    private static let justSaid = Rx(#"\b(?:just|last|latest)\b.*\b(?:write|wrote|note|noted|jot|down)\b|\b(?:write|wrote|note|noted|jot)\b.*\b(?:just|last)\b"#)
    private static let remembers = Rx(#"^(?:(?:hey|ok|okay|and|also|please|jarvis|(?:can|could) you)[, ]+)*remember,? (?:that |this[:,] ?)?(?!to\b|when\b|how\b|what\b|the time\b)(.+?)[.!]*$"#)
    private static let repeating = Rx(#"\b(?:every|each) (?:single )?(?:day|morning|evening|night|weekday|working day|week|month|mon\w*|tue\w*|wed\w*|thu\w*|fri\w*|sat\w*|sun\w*)\b|\b(?:everyday|daily|weekly|monthly|roza+na|roz|har din)\b"#)
    private static let newOne = Rx(#"^(?:(?:hey|ok|okay|and|also|so|please|jarvis|(?:can|could) you)[, ]+)*(?:remind me (?:to|that|about)|add|create|new (?:task|reminder)|set (?:a|an|another) )\b"#)
    private static let again = Rx(#"\b(?:instead|rather than|that one|same (?:task|reminder))\b"#)
    private static func often(_ s: String) -> String? {
        guard repeating.matches(s) else { return nil }
        if let r = FallbackParser.repeats(in: s) { return r }
        if Rx(#"\b(?:every|each) (?:weekday|working day)\b"#).matches(s) { return "weekdays" }
        if Rx(#"\b(?:every|each) (?:single )?(?:day|morning|evening|night)\b|\b(?:everyday|daily|roza+na|roz|har din)\b"#).matches(s) { return "daily" }
        if Rx(#"\b(?:every|each) week\b|\bweekly\b"#).matches(s) { return "weekly" }
        // "Every Friday", "each Monday and Thursday": the days themselves.
        if let r = weekdays.range(in: s) {
            let d = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"], l = s[r].lowercased().split { !$0.isLetter }, on = d.indices.filter { i in l.contains { $0.hasPrefix(d[i]) } }
            if !on.isEmpty { return "weekly:" + on.map { String($0 + 1) }.joined(separator: ",") }
        }
        return Rx(#"\b(?:every|each) month\b|\bmonthly\b"#).matches(s) ? "monthly" : nil
    }
    private static let weekdays = Rx(#"\b(?:every|each) (?:mon|tues?|wed(?:nes)?|thu(?:rs?)?|fri|sat(?:ur)?|sun)(?:day)?s?\b(?:(?:,| and|, and| &) (?:every )?(?:mon|tues?|wed(?:nes)?|thu(?:rs?)?|fri|sat(?:ur)?|sun)(?:day)?s?\b)*"#)
    private static let notOften = Rx(#"\b(?:not|n't|no longer|stop|instead of|rather than|never|nahi+n?)\b|n't\b"#)
    private static func words(of title: String, outOf s: String) -> String {
        let t = Set(title.lowercased().split { !$0.isLetter }.map(String.init))
        return s.split(separator: " ").filter { w in !t.contains(w.lowercased().filter(\.isLetter)) || ["every", "each"].contains(w.lowercased()) }.joined(separator: " ")
    }
    private static let afterThat = Rx(#"^(?:(?:and|ok|okay|so)[, ]+)*(?:what(?:'s| is| comes| do i have| have i got)? ?|anything |then )?(?:next |right )?after (?:that|it|this)(?: one)?[?. ]*$|^and next[?. ]*$"#)
    private static let firstThing = Rx(#"\bwhat(?:'s| is) (?:the |my )?(?:first|next) (?:thing|one|up|task|item)\b|\bwhat (?:do i have|comes|have i got) first\b"#)
    private static let figure = Rx(#"\b(?:call(?:ing|ed)? it (?:a|the) (?:night|day)|good (?:morning|evening|night|afternoon)|^morning\b)"#)
    private static let partOnly = Rx(#"^(?:a |the )?(?:night|day|morning|evening|afternoon)$"#), noQuestionTime = Rx(#"\b(?:didn't|did not|haven't|have not) (?:i|we) (?:get to|done|finish|do)\b|\b(?:what's|what is|anything) (?:still )?left (?:over|undone|open)\b"#)
    private static let freeDays = Rx(#"^(?!.*\blast week\b)(?=.*\bweek\b).*\b(?:which|what|any) days?(?: (?:of )?(?:this|next|the) week)? (?:(?:are|is|am i|do i have|have i got|i have|i've got|with)(?: (?:totally|completely|still|absolutely))? )?(?:nothing|free|empty|clear|open)\b"#)
    private static let half = Rx(#"\b(?:after|before|until|till|between)\b"#)
    private static let restOfWeek = Rx(#"\b(?:rest|remainder|remaining days) of (?:the|this|my) week\b|\b(?:later|else) this week\b|\bweek\b.{0,12}\bafter today\b"#)
    private func list(_ which: String, _ days: String? = nil, of part: String? = nil) async -> RoutedReply {
        let raw = part ?? self.raw
        if Self.restOfWeek.matches(raw), let r = DayList.due("later_this_week", open: open, now: now, zone: zone) { return r }
        // The days the user named, worked out by code. What the model left out of them is put back.
        // "Tomorrow after six": the model says the day beside the hours.
        let days = days.map { ["today", "tomorrow"].contains(which) && !NewTime.hasDay.matches($0) && OwnerWords.timeSaid($0, in: [raw]) ? which + " " + $0 : $0 }
        // "And after that?": what comes behind the last one that was read out.
        if Self.afterThat.matches(raw), runtime.replyHistory().last?.reply.outcomes.last?.kind == .listed, let last = listed.compactMap(\.due).max() {
            let next = Array(open.filter { $0.due.map { $0 > last } ?? false }.prefix(3))
            return DayList.reply(next, "After that", none: "Nothing after that.", now: now, zone: zone, counted: false)
        }
        // "What didn't I get to?": today's, and what is late.
        if which == "all", Self.noQuestionTime.matches(raw), let r = DayList.due("today", open: open, now: now, zone: zone) { return r }
        // "Which days this week are free?": the days with nothing on them.
        if Self.freeDays.matches(raw) {
            let cal = resolver.calendar, today = cal.startOfDay(for: now), f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "EEEE"
            let left = (8 - cal.component(.weekday, from: today)) % 7, from = raw.lowercased().contains("next week") ? left + 1 : 0, to = raw.lowercased().contains("next week") ? left + 7 : left
            let free = (from...to).compactMap { cal.date(byAdding: .day, value: $0, to: today) }.filter { d in !open.contains { $0.due.map { cal.isDate($0, inSameDayAs: d) } ?? false } }.map { cal.isDate($0, inSameDayAs: today) ? "today" : f.string(from: $0) }
            let span = from == 0 ? "this week" : "next week"
            return RoutedReply(lines: [free.isEmpty ? "No day \(span) is without a reminder." : "Nothing is on your list \(span) for: \(free.joined(separator: ", "))."])
        }
        if NextUp.asks(raw), let n = NextUp.pick(open, now: now, zone: zone) {
            await runtime.pipeline.point(at: n.task.id)
            var o = Outcome(kind: .listed, line: n.line); o.listed = [n.task]; o.listedCut = open.count > 1
            var r = RoutedReply(lines: [n.line], listed: o.listed); r.outcomes = [o]; return r
        }
        // "What's the first thing tomorrow": one.
        if Self.firstThing.matches(raw), !Rx(#"\b(?:week|month|(?:mon|tues|wednes|thurs|fri|satur|sun)day|after|before|at)\b"#).matches(raw), let day = DayList.due(raw.lowercased().contains("tomorrow") ? "tomorrow" : "today", open: open, now: now, zone: zone), let t = day.listed.first(where: { $0.due.map { $0 > now } ?? false }) { return DayList.reply([t], "First", none: "", now: now, zone: zone, counted: false) }
        // "Calling it a night": a part of the day that was not asked about. "At 11 that day": the day is in what was said before, and the model has it.
        let alone = resolver.extract(from: raw).whenText.flatMap { w in Self.partOnly.matches(w) && Self.figure.matches(raw) || days == nil && Self.noQuestionTime.matches(raw) || !NewTime.hasDay.matches(w) && !Self.half.matches(w) && days.map(NewTime.hasDay.matches) == true ? nil : w }
        if which != "done", which != "overdue", let own = days.flatMap({ OwnerWords.timeSaid($0, in: [raw]) ? OwnerWords.fuller($0, in: raw, resolver: resolver) : nil }) ?? alone,
           // A plain "today" or "tomorrow" keeps its own reading: today's things first, what is late after them.
           let r = ["today": "today", "aaj": "today", "tomorrow": "tomorrow", "this week": "week"][own.lowercased()].flatMap({ DayList.due($0, open: open, now: now, zone: zone) }) ?? DayList.on(own, open: open, now: now, resolver: resolver) { return r }
        if let r = DayList.due(which, open: open, now: now, zone: zone) { return r }
        switch which {
        case "done":
            let d = await runtime.daySummary().doneToday
            return RoutedReply(lines: [d.isEmpty ? "Nothing is done yet today." : "Done today: " + d.prefix(5).map(\.title).joined(separator: "; ") + (d.count > 5 ? "; and \(d.count - 5) more." : ".")])
        default:
            // "Is there anything about flights?" is about one thing: the first of all tasks are no answer to it.
            let named = isQuestion && !Self.noQuestionTime.matches(raw) ? open.filter { OwnerWords.evidence(raw, title: $0.title, others: []) == .named } : []
            return DayList.reply(named.isEmpty ? open : named, named.isEmpty ? "Open" : "Still open", none: "Nothing is on the list.", now: now, zone: zone, counted: named.isEmpty, whole: Rx(#"\b(?:everything|whole|entire|complete|every|sab|poori)\b"#).matches(raw))
        }
    }
}

extension Array { var sole: Element? { count == 1 ? self[0] : nil } }
private extension String { var firstUpper: String { prefix(1).uppercased() + dropFirst() } }

extension Outcome {
    /// This line reports a task that is saved, whoever read the sentence. The rules may have done it while the model was silent.
    var savedTask: Bool {
        [.added, .duplicate, .completed, .rescheduled, .snoozed].contains(kind)
            || task != nil && proposal == nil && line.range(of: #"(?:^|" )(?:is )?(?:now )?(?:moved to|changed|renamed)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
