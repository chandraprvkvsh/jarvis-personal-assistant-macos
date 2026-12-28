import Foundation
import ConsoleCore
import JarvisCommands
import JarvisCore
import JarvisScheduler
import JarvisSuite
import KitVoice

/// Sentences that need no model because the rules are certain of them: "say that again", "what's overdue", "when is the deck due", "forget it.
/// What's left today?", "move the two overdue ones", "an hour before that". Asked first, so they are answered at once. One doubtful word and the
/// sentence goes on to the model whole. Nothing is deleted here.
final class FollowUps: UtteranceRouter, @unchecked Sendable {
    static let secret = "Something private. I did not keep the words.", nothing = "I have not said anything yet."
    static let cannotSend = "I cannot send messages, so nothing has gone out. Say \"remind me to do it at five\", or any other time, and I will."

    private let runtime: Runtime, door: PlanDoor, dialogue: Dialogue?
    /// The open question stays: it was only read again, or somebody after this has answered.
    private var keeps = false
    /// Everything that comes after this in the turn. For a sentence that was put in order here.
    var next: [any UtteranceRouter] = []
    private let lock = NSLock()
    private struct Which { let tasks: [TaskItem], count: Int?, verb: DialogueDesk.Verb, time: String?, turn: Int }
    private var which: Which?
    private var message: (title: String, turn: Int, at: Date)?

    init(runtime: Runtime, door: PlanDoor, dialogue: Dialogue? = nil) { self.runtime = runtime; self.door = door; self.dialogue = dialogue }
    private var now: Date { runtime.clock.now() }
    private var zone: TimeZone { runtime.options.timeZone }
    private var resolver: TimeResolver { TimeResolver(timeZone: zone) }

    // MARK: the words

    private static let again = Rx(#"^(?:(?:sorry|pardon|what)[,?. ]+)*(?:(?:say|repeat|tell me) (?:that|it)(?: (?:again|once more|one more time))?|say (?:that|it) (?:again|once more|one more time)|repeat|say again|once more|one more time|what was that|come again|pardon(?: me)?|what did you (?:just )?say|(?:phir se|dobara|fir se) (?:bolo|bolna|kaho|batao))$"#)
    private static let bareTell = Rx("^(?:say|tell me) (?:that|it)$")
    private static let heard = Rx(#"^(?:what (?:did you|have you) (?:just )?(?:hear|heard|understand|understood|get|catch)|did you (?:hear me|get that)|(?:tumne|aapne|tune) kya suna)$"#)
    private static let dropped = Rx(#"^(?:forget (?:it|that|about (?:it|that))|never ?mind(?: that)?|not now|leave (?:it|that)|drop it|rehne do|jaane do|chhodo)(?:[.!;:] ?|, )(?=\S+ \S)"#)
    private static let lead = Rx(#"^(?:(?:fine|yes|yeah|yep|sure|great|good(?! (?:morning|afternoon|evening|night)\b)|cool|alright|ok|okay|achha|accha|haan|aur|and|also)[,. ]+)+"#)
    private static let noun = "(?:list|tasks?|reminders?|to-?dos?|to-?do list)"
    private static let lists: [(String, Rx)] = [
        ("overdue", Rx("^(?:what(?:'s| is| are| all is|'s all)? (?:still )?(?:overdue|late)|(?:is )?anything overdue|which (?:ones|tasks|reminders) are overdue|(?:read|show|list)(?: me)? (?:the |my |what's )?overdue(?: " + noun + "| ones)?|kya(?: kya)? overdue hai)$")),
        ("today", Rx("^(?:(?:read|show|tell)(?: me)?(?: out)? (?:today's |my )?" + noun + " for today|(?:read|show|tell)(?: me)?(?: out)? today's " + noun + "|what(?:'s| is)(?: still)? (?:left|due|pending|open)(?: for)? today|what do i (?:still )?have (?:left |to do |on )?(?:for )?today|what(?:'s| is) on (?:(?:for |my list )?(?:for )?today|today's list)|(?:mujhe |main |mai )?aaj (?:ke liye )?(?:mujhe |main |mai )?kya(?: kya)? (?:hai|karna hai|baa?ki hai|pending hai|bacha hai))$")),
        ("tomorrow", Rx("^(?:(?:read|show|tell)(?: me)?(?: out)? tomorrow's " + noun + "|what(?:'s| is) (?:due|on|on my list|planned)(?: for)? tomorrow|what do i (?:have|have to do|need to do)(?: on)?(?: for)? tomorrow|kal kya(?: kya)? karna hai)$")),
        ("week", Rx("^what(?:'s| is) due (?:this week|in the next seven days)$")),
    ]
    /// "Don't delete the board minutes": the model once offered to delete it.
    private static let keep = Rx(#"^(?:please )?(?:don'?t|do not|never) (?:delete|remove|cancel|drop|erase|scrap|bin) (?!.*(?:[,;]|\b(?:and|but|just|until|unless|or)\b))(?:the |my )?(.+)$"#)
    private static let whenDue = Rx(#"^(?:when(?:'s| is) (?:the |my )?(.+?) due|(.+?) kab (?:tak )?(?:hai|karna hai|due hai))$"#)
    /// "How long until the pricing deck is due": the model gave the hour and said that it has no number.
    private static let timeUntil = Rx(#"^(?:how (?:long|much (?:longer|(?:more )?time)|many (?:minutes|hours|days))(?: (?:is (?:it|there|left)|do i have|have i got|is there left))?(?: left)?) (?:until|till|til|before) (.+?)(?: (?:is|are|gets) due| starts| begins| happens)?$"#)
    private static let overdue = Rx(#"^(move|push|shift|postpone|reschedule|mark) (?:all )?(?:of )?(?:the |my |those |these )?(?:(both|two|three|four|five|six|2|3|4|5|6) )?(?:of the )?(?:overdue|late)(?: (?:ones?|tasks?|reminders?|things|items))?(?: (?:to |till |until |for )?(.+))?$"#)
    private static let counts = ["both": 2, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "2": 2, "3": 3, "4": 4, "5": 5, "6": 6]
    private static let notThat = Rx(#"^(?:(?:no|nope|wait|sorry|oops|nahi|arre)[,. ]+)*not (?:that|this)(?: one)?[,. ]+(?:(?:but|i meant?|delete|remove) )*((?:the |my )?.+)$"#)
    private static let send = Rx(#"^(?:please )?(?:(?:email|e-mail|mail|text|message|whatsapp|dm) (\S+(?: \S+)?)(?:,)? (?:and (?:tell|let|ask|say)|to say|saying|telling|that|ki)\b.*|send (?:a |an )?(?:email|e-mail|mail|text|message|whatsapp|dm) to (\S+)\b.*)$"#)
    static let cannotCall = "I cannot place calls, so please ring them yourself. If you want it for later, say \"remind me to call\" with the name and a time."
    private static let callNow = Rx(#"^(?:(?:please|jarvis|can you|could you|just) )*(?:call|phone|ring|dial|facetime|video call) (?!me\b|us\b|it\b|off\b|out\b|for\b)(?:up )?(?:[\w.'-]+ ){1,4}(?:right now|now|right away|immediately|straight away|abhi)(?: please)?$"#)
    private static let doIt = Rx(#"^(?:then )?(?:remind me to (?:do|send) (?:it|that|this)|remind me (?:of|about) (?:it|that|this)) (.+?)(?: then)?$"#)
    private static let addThat = Rx(#"^(?:(?:add|put|note) (?:that|it|this)(?: down)?(?: (?:to|on) (?:my|the) (?:list|tasks))?|remind me (?:of|about) (?:that|it|this))(?: (?:for|on|at|by|to))? (.+)$"#)
    /// "Ha, fair. Brief me.": a word about the last answer, and then the request.
    private static let nod = Rx(#"^(?:(?:ha(?:ha)*|he(?:he)+|lol|fair(?: enough| point)?|true|nice(?: one)?|good(?! (?:morning|afternoon|evening|night)\b)(?: one| point)?|great|cool|perfect|lovely|got it|makes sense|thanks|thank you|cheers|okay|ok|alright|achha|accha|theek hai|shukriya|meanwhile|in the meantime|by the way|oh)[,.! ]+)+(?=\S+ \S)"#)
    /// "Lock Thursday seven thirty and don't let me move it", to an offer to move one reminder.
    private static let settle = Rx(#"^(?:(?:lock|fix|pin|make|set|keep|book|move|push|shift|put|confirm|go with|let's (?:do|say|go with|make)) (?:(?:it|that|this)(?: in| down)? )?(?:in )?)?(?:to |for |at |on )?(.+?)$"#)
    private static let noMore = Rx(#",? (?:and )?(?:don'?t|do not|never) let me (?:move|change|push|shift|skip|cancel|postpone|touch) (?:it|that|this)(?: again| any ?more)?$"#)
    static let cannotLock = "I cannot stop you from moving it, but I count every time you do."
    private static let before = [Rx(#"^(?:remind|nudge|ping|tell) me (?:again )?(.+?) (?:before|ahead of) (?:it|that|this|then)$"#), Rx(#"^(?:(?:us|is)(?:se|ke)|(?:us|is) se) (.+?) (?:pehle|pahle)(?: bhi)? (?:(?:mujhe )?(?:yaad|remind|bata|reminder)\b.*)$"#)]
    private static let gaveUp = Rx(#"^(?:(?:hey|ok|okay|jarvis|um|uh)[,. ]+)*(?:remind me|add|note|set|make|create)\b[^?]{0,90}?(?:[,.\x{2026} ]+never ?mind|[,.\x{2026}] *(?:(?:no|actually|oh|sorry|wait|and)[, ]+)*(?:forget (?:it|that|about it)|scratch that|cancel that|rehne do|jaane do))+[.! ]*$"#)
    private static let about = Rx(#"^(?:that|this|the) (.+?) (?:thing|one|task|reminder), (?:make|move|push|shift|change) (?:it|that) (?:to |for )?(.+)$"#)
    private static let nameThenRemove = Rx(#"^(?:(?:um+|uh+|ok|okay|so)[, ]+)*(?:that|this|the|my) ([^,]+?)(?: (?:thing|one|task|reminder))?, (?:just |please |you can )*(?:delete|remove|drop|scrap|erase|bin) (?:it|that)(?:,(?! (?:and|then|but|no|not|unless|if)\b) [^?]{3,60})?$"#)
    private static let request = Rx(#"^(?:add|remind|move|push|delete|remove|mark|note|log|call|email|text|send|make|set|show|read|play|open|tell|search|what|when|who|why|how|which|where|is|are|do|does|did|can|could|should|would|will)\b"#)

    /// The words ask for another deletion than the one that waits for a yes.
    static func another(_ text: String) -> Bool { let t = SpokenForms.plain(text).text; return Pipeline.asksToRemove(t) || notThat.matches(t) || meant.matches(t) }

    private static let meant = Rx(#"^(?:no|nope|wait|sorry|oops|nahi|arre)[,. ]+(?:(?:no|wait|sorry)[,. ]+)*i (?:meant?|was talking about|said) (?:the |my )?\w"#)
    private static let withPerson = Rx("^follow[- ]?up with ")
    static let numbers = ["two", "three", "four", "five", "six"]
    private static func count(_ n: Int) -> String { (2...6).contains(n) ? numbers[n - 2] : "\(n)" }

    // MARK: the turn

    /// Only what is a fixed phrase or points at the last answer. New requests are read by the model, when it may.
    func fixed(_ raw: String) async -> RoutedReply? { await Self.$fixedOnly.withValue(true) { await route(raw) } }
    @TaskLocal private static var fixedOnly = false
    func route(_ raw: String) async -> RoutedReply? {
        lock.withLock { keeps = false }
        guard let r = await turn(raw, again: true) else { return nil }
        if !lock.withLock({ keeps }) { await letGo() }
        return r
    }
    /// The answer was something else, so an older question is over: a "yes" or a time from now on is not for it.
    private func letGo() async {
        await runtime.pipeline.dropQuestion()
        dialogue?.with { c, at in _ = c.answer("", value: String?.none, named: true, at: at) as PendingAnswer<String> }
    }

    /// "3 days 1 hour", "2 hours 7 minutes": the two largest parts.
    static func length(_ s: TimeInterval) -> String {
        let m = Int((s / 60).rounded()), parts = [(m / 1440, "day"), (m % 1440 / 60, "hour"), (m % 60, "minute")]
        guard let first = parts.firstIndex(where: { $0.0 > 0 }) else { return "less than a minute" }
        return parts[first...].prefix(2).filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }.joined(separator: " ")
    }
    /// `again`: the sentence may still be put in order. Once, so that nothing goes round in circles.
    private func turn(_ raw: String, again: Bool) async -> RoutedReply? {
        let state = await door.state(), asked = lock.withLock { () -> Which? in defer { which = nil }; return which }
        guard !raw.isEmpty, raw.count <= 300, !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return nil }
        if again, let fixed = HeardHindi.repair(raw) { return await goOn(fixed) }
        if again, let whole = Self.reminded(raw) ?? Meant.person(in: raw, before: spokenBefore()) { return await goOn(whole) }
        // The recogniser writes "6 p.m.".
        let text = SpokenForms.plain(raw).text.replacingOccurrences(of: #"(?i)\b([ap])\.\s?m\b\.?"#, with: "$1m", options: .regularExpression)
        guard !text.isEmpty else { return nil }
        // "Remind me to, uh, never mind."
        if Self.gaveUp.matches(raw) { return RoutedReply(lines: [DialogueDesk.gone]) }
        if again, Self.dropped.matches(raw) {
            let rest = Self.dropped.removing(from: raw)
            await letGo()
            // The question is gone, so a "yes" behind it has nothing to say yes to.
            if let op = FallbackParser(resolver: resolver).parse(rest, now: now).first?.op, op == .confirm || op == .deny { return RoutedReply(lines: [DialogueDesk.gone]) }
            return await goOn(rest)
        }
        if let r = repeated(text) { return r }
        let open = ((try? await runtime.store.openTasks()) ?? []).sorted { ($0.due ?? .distantFuture, $0.createdAt) < ($1.due ?? .distantFuture, $1.createdAt) }
        if let asked, asked.turn + 1 == runtime.turns, let r = await answered(asked, text, raw) { return r }
        if let (which, _) = Self.lists.first(where: { $0.1.matches(text) }) { return DayList.due(which, open: open, now: now, zone: zone) }
        let sure = SureCommands(open: open, now: now, timeZone: zone)
        if NextUp.asks(text), let n = NextUp.pick(open, now: now, zone: zone) { await runtime.pipeline.point(at: n.task.id); return RoutedReply(lines: [n.line], about: [n.task]) }
        if let g = Self.keep.groups(text), let t = sure.named(g[1] ?? "") { await runtime.pipeline.point(at: t.id); return RoutedReply(lines: ["\"\(t.title)\" stays."], about: [t]) }
        if let g = Self.whenDue.groups(text), let t = sure.named(g[1] ?? g[2] ?? "") {
            await runtime.pipeline.point(at: t.id)
            return RoutedReply(lines: [t.due.map { "\"\(t.title)\" is due \(Voice.describe($0, now: now, timeZone: zone))." } ?? "\"\(t.title)\" has no deadline."], about: [t])
        }
        if let g = Self.timeUntil.groups(text), let t = sure.named(g[1] ?? "") {
            await runtime.pipeline.point(at: t.id)
            guard let due = t.due else { return RoutedReply(lines: ["\"\(t.title)\" has no deadline."], about: [t]) }
            let left = due.timeIntervalSince(now), length = Self.length(abs(left)), at = Voice.describe(due, now: now, timeZone: zone)
            return RoutedReply(lines: [left > 0 ? "\"\(t.title)\" is due in \(length), \(at)." : "\"\(t.title)\" was due \(length) ago, \(at)."], about: [t])
        }
        // "That GST thing, make it Saturday"
        if again, let g = Self.about.groups(text), let t = sure.named(g[1] ?? "") { await runtime.pipeline.point(at: t.id); if let r = await turn("move " + t.title + " to " + (g[2] ?? ""), again: false) { return r } }
        // "The plumber, just remove it, he came today": read back like any deletion.
        if again, let g = Self.nameThenRemove.groups(text), let t = sure.named(g[1] ?? "") { return await goOn("delete " + t.title) }
        if again, let l = runtime.replyHistory().last, Pipeline.asksToRemove(l.utterance), let g = Self.notThat.groups(text), let x = g[1] { await letGo(); return await goOn("delete " + x) }
        if again, let r = await nodded(raw) { return r }
        let bare = Self.lead.removing(from: text)
        if let r = await settled(bare, raw) { return r }
        if let time = sure.movesPointed(raw), let r = await movePointed(time, raw) { return r }
        if let r = await overdueOnes(bare, open, raw) { return r }
        if let r = await message(bare, raw) { return r }
        if let r = await addThat(bare, raw) { return r }
        if let r = await earlier(bare, raw) { return r }
        if Self.fixedOnly { return nil }
        if let a = sure.reminder(raw) {
            let r = await runtime.pipeline.addTask(a.title, due: a.due, dueText: a.dueText, by: a.by, repeats: nil, words: raw)
            var out = RoutedReply(lines: r.lines); out.outcomes = r.outcomes; return out
        }
        // A follow-up with a person is also written in that person's record: the deals log moves both.
        let step = sure.read(raw)
        if case .done(let t)? = step, Self.withPerson.matches(t.title) { return nil }
        if case .move(let t, _)? = step, Self.withPerson.matches(t.title) { return nil }
        switch step {
        case .done(let t)?: return await run([.complete(t.id)], raw)
        case .move(let t, let time)?:
            guard let d = NewTime.resolve(time, old: t.due, now: now, resolver: resolver), d > now, d != t.due else { return nil }
            return await run([.reschedule(t.id, to: d)], raw)
        case nil: return nil
        }
    }

    /// "Please intimate me at 6 about the GST" is the same order in Indian English. The model does not know it as one.
    private static let intimates = Rx(#"(?i)^((?:(?:kindly|please|jarvis|hey|ok|okay|and|also|so|(?:can|could|would) you)[, ]+)*)(?:intimate|notify) me(?=(?: (?:again|also))? (?:at|on|in|by|about|to|of|when it is|tomorrow|today|tonight|before|after|every|regarding)\b)"#)
    static func reminded(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        guard let g = intimates.groups(t), let whole = g[0] else { return nil }
        return (g[1] ?? "") + "remind me" + t.dropFirst(whole.count).replacingOccurrences(of: #"(?i)\b(?:regarding|concerning) "#, with: "about ", options: .regularExpression)
    }
    private func spokenBefore() -> String? {
        guard let l = runtime.replyHistory().last, now.timeIntervalSince(l.at) <= 300 else { return nil }
        if !l.reply.privateInput { return l.utterance }
        return TurnWiring.services(on: runtime)?.thread.recent(now: now, turn: runtime.turns).last?.question
    }

    /// The rest of the turn with other words than the ones that came in.
    private func goOn(_ words: String) async -> RoutedReply {
        if let x = await turn(words, again: false) { return x }
        lock.withLock { keeps = true }
        return await Self.$fixedOnly.withValue(false) { await onward(words) }
    }
    private func onward(_ words: String) async -> RoutedReply {
        for r in next { if let x = await r.route(words) { return x } }
        let r = await runtime.pipeline.handle(utterance: words)
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        var out = RoutedReply(lines: r.lines, modelWritten: r.source == .model); out.outcomes = r.outcomes; return out
    }
    private func run(_ changes: [TaskChange], _ raw: String) async -> RoutedReply {
        let r = await runtime.pipeline.run(changes.count == 1 ? changes[0] : .several(changes), words: raw)
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        // With what was done, so that the records know it (`OwnDeeds`).
        var out = RoutedReply(lines: r.lines, about: r.outcomes.compactMap(\.task)); out.outcomes = r.outcomes; return out
    }

    /// Only for what the rules answer by themselves: the model reads everything else as it was said.
    private func nodded(_ raw: String) async -> RoutedReply? {
        guard Self.nod.matches(raw) else { return nil }
        let rest = Self.nod.removing(from: raw)
        if let op = FallbackParser(resolver: resolver).parse(rest, now: now).first?.op, op == .confirm || op == .deny { return nil }
        if SuiteRouter.isOwnQuestion(rest) { for r in runtime.routers { if let x = await r.route(rest) { return x } } }
        return await turn(rest, again: false)
    }

    // MARK: the one just talked about

    private func pointed() async -> TaskItem? {
        guard let p = await runtime.pipeline.pointed(), let t = (try? await runtime.store.task(id: p.id)) ?? nil, t.status == .open, t.recurrence == nil, !Self.withPerson.matches(t.title) else { return nil }
        return t
    }
    private func movePointed(_ time: String, _ raw: String) async -> RoutedReply? {
        guard let last = await runtime.justPointed(), let t = await pointed(), t.id == last.id, let d = NewTime.resolve(time, old: t.due, now: now, resolver: resolver), d > now, d != t.due else { return nil }
        return await run([.reschedule(t.id, to: d)], raw)
    }
    /// The answer to "Tell me if I should move it". Only right after that, and only when all of it is a time.
    func settled(_ text: String, _ raw: String, last: String? = nil) async -> RoutedReply? {
        guard (last ?? runtime.replyHistory().last?.reply.lines.last)?.hasSuffix(BrainExcuse.offer) == true, let time = Self.settle.groups(Self.noMore.removing(from: text))?[1], let t = await pointed(),
              var d = NewTime.resolve(time, old: t.due, now: now, resolver: resolver) else { return nil }
        // "Dinner, Thursday seven thirty" is in the evening: the name of the reminder says so.
        if NewTime.hasDay.matches(time), let own = NewTime.resolve(time, old: t.due, now: now, resolver: resolver, in: t.title) { d = own }
        guard d > now, d != t.due else { return nil }
        var r = await run([.reschedule(t.id, to: d)], raw)
        if Self.noMore.matches(text) { r.lines.append(Self.cannotLock) }
        return r
    }

    // MARK: what was said

    private func repeated(_ text: String) -> RoutedReply? {
        let hears = Self.heard.matches(text)
        guard hears || Self.again.matches(text) && !Self.bareTell.matches(text) else { return nil }
        guard let l = runtime.replyHistory().last(where: { e in let t = SpokenForms.plain(e.utterance).text; return !hears || !Self.heard.matches(t) && !Self.again.matches(t) }) else { return RoutedReply(lines: [Self.nothing]) }
        // Health and crisis are never said twice.
        guard !l.reply.privateInput else { return RoutedReply(lines: [Self.secret]) }
        if hears { return RoutedReply(lines: ["I heard: \"\(l.utterance)\"."]) }
        lock.withLock { keeps = true }
        // A list that is read again can be pointed at again. A question is only repeated: its answer goes to whoever asked it.
        var r = RoutedReply(lines: l.reply.lines, modelWritten: l.reply.source == .model, asksBack: l.reply.outcomes.last?.kind == .askWhich)
        if !l.reply.outcomes.isEmpty, l.reply.outcomes.allSatisfy({ $0.kind == .listed }) { r.outcomes = l.reply.outcomes }
        return r
    }

    // MARK: the overdue ones

    private func overdueOnes(_ text: String, _ open: [TaskItem], _ raw: String) async -> RoutedReply? {
        guard let g = Self.overdue.groups(text), let word = g[1]?.lowercased() else { return nil }
        let late = open.filter { $0.effectiveDue.map { $0 < now } ?? false && $0.recurrence == nil }, n = g[2].flatMap { Self.counts[$0.lowercased()] }
        let verb: DialogueDesk.Verb = word == "mark" ? .done : .move
        var time = g[3]
        if verb == .done { guard let t = time, Rx("^(?:as )?(?:done|complete|completed|finished)$").matches(t) else { return nil }; time = nil }
        else { guard let t = time, NewTime.resolve(t, old: nil, now: now, resolver: resolver) != nil else { return nil } }
        guard !late.isEmpty else { return RoutedReply(lines: ["Nothing is overdue, so nothing was changed."]) }
        if n == nil || n == late.count { return await change(late, verb, time, raw) }
        let names = late.map(\.title).joined(separator: "; ")
        guard let n, n < late.count else { return RoutedReply(lines: ["Only \(late.count == 1 ? "one is" : Self.count(late.count) + " are") overdue: \(names). Nothing was changed. Say it again without the number if you mean \(late.count == 1 ? "that one" : "those")."]) }
        lock.withLock { which = Which(tasks: late, count: n, verb: verb, time: time, turn: runtime.turns) }
        return RoutedReply(lines: ["\(Self.count(late.count).capitalized) are overdue: \(names). Which \(Self.count(n)) do you mean?"], asksBack: true)
    }
    private func answered(_ w: Which, _ text: String, _ raw: String) async -> RoutedReply? {
        guard let some = await runtime.pipeline.choose(text, from: w.tasks), w.count == nil || some.count == w.count else { return nil }
        return await change(some, w.verb, w.time, raw)
    }
    private func change(_ tasks: [TaskItem], _ verb: DialogueDesk.Verb, _ time: String?, _ raw: String) async -> RoutedReply? {
        if verb == .done { return await run(tasks.map { .complete($0.id) }, raw) }
        var out: [TaskChange] = []
        for t in tasks {
            guard let time, let d = NewTime.resolve(time, old: t.due, now: now, resolver: resolver) else { return nil }
            guard d > now else { return RoutedReply(lines: ["That time is already behind us, so nothing was changed."]) }
            out.append(.reschedule(t.id, to: d))
        }
        return await run(out, raw)
    }

    // MARK: "that"

    private func message(_ text: String, _ raw: String) async -> RoutedReply? {
        if Self.callNow.matches(text) { return RoutedReply(lines: [Self.cannotCall]) }
        if Self.send.matches(text) {
            lock.withLock { message = (String((text.prefix(1).uppercased() + text.dropFirst()).prefix(120)), runtime.turns, now) }
            return RoutedReply(lines: [Self.cannotSend])
        }
        guard let m = lock.withLock({ message }), m.turn + 1 == runtime.turns, now.timeIntervalSince(m.at) <= 300, let g = Self.doIt.groups(text), let time = g[1] else { return nil }
        return await add(m.title, time, raw)
    }
    private func addThat(_ text: String, _ raw: String) async -> RoutedReply? {
        guard let g = Self.addThat.groups(text), let time = g[1], let l = runtime.replyHistory().last, now.timeIntervalSince(l.at) <= 300, !l.reply.privateInput, l.reply.outcomes.allSatisfy({ $0.task == nil && $0.listed.isEmpty }),
              runtime.modelRests || !(runtime.mayRead?(l.utterance) ?? false) else { return nil }
        let said = SpokenForms.plain(l.utterance)
        guard !said.question, !Self.request.matches(said.text) else { return nil }
        let first = Rx(#"(?:[,.;!?] |,? (?:and|but|so|because) ).*$"#).removing(from: said.text), ex = resolver.extract(from: first)
        let title = ex.whenText == nil ? first : Rx(#" (?:by|on|at|before|for|until)$"#).removing(from: ex.rest)
        guard TaskMatcher.tokens(title).count >= 2 else { return nil }
        return await add(String((title.prefix(1).uppercased() + title.dropFirst()).prefix(120)), time, raw)
    }
    private func add(_ title: String, _ time: String, _ raw: String) async -> RoutedReply? {
        guard let d = NewTime.resolve(time, old: nil, now: now, resolver: resolver) else { return nil }
        let r = await runtime.pipeline.addTask(title, due: d, dueText: time, by: false, repeats: nil, words: raw)
        var out = RoutedReply(lines: r.lines); out.outcomes = r.outcomes; return out
    }

    /// "Remind me an hour before that": one more reminder, ahead of the one just talked about, which stays as it is.
    private func earlier(_ text: String, _ raw: String) async -> RoutedReply? {
        guard let g = Self.before[0].groups(text) ?? Self.before[1].groups(text), let s = TimeResolver.seconds(ofLength: g[1] ?? ""), s > 0,
              let t = await runtime.justPointed(), t.status == .open, let due = t.due else { return nil }
        let d = due.addingTimeInterval(-s)
        guard d > now else { return RoutedReply(lines: ["That would be \(Voice.describe(d, now: now, timeZone: zone)), which is already behind us. Nothing was changed."]) }
        let r = await runtime.pipeline.addTask(t.title, due: d, dueText: nil, by: false, repeats: nil, words: raw)
        var out = RoutedReply(lines: r.lines); out.outcomes = r.outcomes; return out
    }
}

extension Runtime {
    /// The one reminder that the last answer was about, or that rang since. "It" after an answer about something else is not an older reminder.
    func justPointed() async -> TaskItem? {
        guard let p = await pipeline.pointed(), let t = (try? await store.task(id: p.id)) ?? nil else { return nil }
        guard let last = replyHistory().last else { return t }
        if let n = nagHistory().last, n.taskId == t.id, n.firedAt >= last.at { return t }
        let named = last.reply.outcomes.contains { o in o.task?.id == t.id || o.listed.contains { $0.id == t.id } }
        return named || last.reply.lines.contains { $0.localizedCaseInsensitiveContains(t.title) } ? t : nil
    }
}
