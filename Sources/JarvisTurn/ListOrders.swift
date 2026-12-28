import Foundation
import JarvisCommands
import JarvisCore
import JarvisScheduler

/// Orders about the whole list that the rules read for certain, so no model is asked: "clear my done tasks", "delete the bank and the domain
/// reminders", "no reminders for two hours". Deletions are read back and need their yes, as always.
final class ListOrders: UtteranceRouter, @unchecked Sendable {
    static let onlyAllDone = "I can clear everything that is done, but not a part of it. Say \"clear my done tasks\" for all of them. Nothing was deleted."
    /// Longer than this it is no pause but a list nobody reads any more.
    static let longest: TimeInterval = 7 * 86400

    private let runtime: Runtime, lock = NSLock()
    private var asked: (turn: Int, channel: TurnChannel)?
    /// The pause this process set last, what was before it, and what the stores looked like right after.
    private var set: (before: Date?, mark: WriteMark)?
    private var hours: (before: QuietSpan, mark: WriteMark)?, usual: QuietSpan?
    init(runtime: Runtime) { self.runtime = runtime }
    private var now: Date { runtime.clock.now() }
    private var resolver: TimeResolver { TimeResolver(timeZone: runtime.options.timeZone) }
    private var mark: WriteMark { WriteMark(dataDir: runtime.options.dataDir) }

    private static let bringBack = Rx(#"^(?:(?:ah|oh|no|wait|actually|hmm|sorry|ok|okay)[, ]+)*(?:please )?(?:bring|put) (?:it|that|that one|them|both) back[,.;] |(?:^|[.,!;] *|\b(?:you|please|kindly|and|so|to) )(?:bring|put|get|add|take) (?:it|that|that one|them|both)(?: right)? back(?: (?:on|to|onto|in) (?:the|my) list)?(?:,? please)?[ .!?]*$|\bwapas (?:la|le aa|daal|laga|rakh)(?:o| ?(?:do|dena|dijiye))\b[ .!?]*$"#)
    private static let asBefore = Rx(#"^(?:(?:no|nah|nope|mm+|hm+|um+|uh+|oh|wait|sorry|actually|ok|okay|please|jarvis)[, ]+)*(?:(?:(?:the|my) )?(?:old|earlier|previous|original|first) (?:time|timing|slot|date|day|one|hour) (?:was|is) (?:better|fine|right|good|ok|okay)(?:[, ]+(?:so |and |please )*(?:put|move|change|set|bring|switch) (?:it|that) back)?|(?:put|move|change|set|switch) (?:it|that) back(?: (?:to )?(?:how|where|when|the way|as) it was| to the (?:old|earlier|previous|original) (?:time|timing|slot|date|day))?|(?:keep|go back to|back to|stay with|leave it at) the (?:old|earlier|previous|original) (?:time|timing|slot|date|day|one))(?:[, ]+please)?$"#)
    func route(_ raw: String) async -> RoutedReply? {
        guard raw.count <= 300, TurnWiring.rituals(on: runtime)?.isWaiting != true else { return nil }
        let waiting = lock.withLock { () -> Bool in defer { asked = nil }; return asked.map { $0.turn == runtime.turns - 1 && $0.channel == TurnChannel.current } ?? false }
        if raw == SafeWords.undo { return await takeBack() }
        // "No, the old timing was better, put it back", straight after a reminder was moved. Said about nothing else, and nothing older.
        if Self.asBefore.matches(SpokenForms.plain(raw).text), let l = runtime.replyHistory().last, runtime.clock.now().timeIntervalSince(l.at) < 120,
           l.reply.outcomes.count == 1, l.reply.outcomes[0].kind == .rescheduled, let r = await TurnWiring.brain(on: runtime)?.undoLast() { return r }
        // "My colleague can't after all, please bring it back", straight after a deletion: that one, with its time, and no new reminder.
        if Self.bringBack.matches(raw), let e = try? await runtime.store.events(limit: 1).first, e.kind == "deleted", runtime.clock.now().timeIntervalSince(e.ts) < 120,
           let r = await TurnWiring.brain(on: runtime)?.undoLast() { return r }
        let t = Self.plain(raw)
        if let r = await quietHours(raw) { return r }
        if let r = await reopen(raw) { return r }
        if waiting, let e = end(of: t) { return await pause(until: e) }
        if Self.resume.matches(t) { return await goOn() }
        if let rest = pauseWords(t) {
            if rest.isEmpty { return askHowLong() }
            if let e = end(of: rest) { return await pause(until: e) }
        }
        if Self.someDone.matches(t), await !names(t) { return RoutedReply(lines: [Self.onlyAllDone]) }
        guard await runtime.pipeline.removesForCertain(raw) else { return nil }
        let r = await runtime.pipeline.handle(utterance: raw)
        var x = RoutedReply(lines: r.lines, asksBack: r.outcomes.last?.kind == .askWhich); x.outcomes = r.outcomes; return x
    }

    /// "The tasks I finished yesterday": a part of what is done, which only the whole of can be cleared.
    private static let someDone = Rx(#"^(?:delete|remove|clear|erase|get rid of|wipe|purge|clean up)\b.*\b(?:finished|completed|done|did|ticked off)\b.*\b(?:yesterday|today|last|this (?:week|month|morning)|on \w+day|before|since|older)\b"#)
    /// One open title stands in it word for word.
    private func names(_ t: String) async -> Bool {
        let said = Set(TaskMatcher.tokens(t))
        return ((try? await runtime.store.openTasks()) ?? []).contains { let w = Set(TaskMatcher.tokens($0.title)); return !w.isEmpty && w.isSubset(of: said) }
    }

    // MARK: not done after all

    private static let again = Rx(#"\b(?:re-?open|un-?tick|un-?check|un-?mark) (?:it|that|this|(?:the |my )?(.+?))(?: (?:again|please|for now))*$|\bput (?:it|that|this) back (?:on|onto|in) (?:the|my) list$"#)
    /// "One slide is still missing, reopen it", right after it was ticked off. The model never sees what is done.
    private func reopen(_ raw: String) async -> RoutedReply? {
        guard let g = Self.again.groups(SpokenForms.plain(raw).text), !SpokenForms.plain(raw).question,
              let last = runtime.replyHistory().last, now.timeIntervalSince(last.at) < 600,
              let done = last.reply.outcomes.last(where: { $0.task != nil }), done.kind == .completed, let t = done.task else { return nil }
        if let name = g[1], OwnerWords.stems(name).isDisjoint(with: OwnerWords.stems(t.title)) { return nil }
        return await TurnWiring.brain(on: runtime)?.undoLast()
    }

    // MARK: quiet for a while

    private static func plain(_ raw: String) -> String {
        let t = SpokenForms.plain(raw).text.replacingOccurrences(of: "do not", with: "don't")
        return Rx(#"^(?:(?:please|jarvis|hey|ok|okay|and|so|just|now|(?:can|could|would) you|i want you to)[, ]+)+|[, ]+(?:please|thanks|thank you|jarvis|for now)$"#).removing(from: t).trimmingCharacters(in: .whitespaces)
    }
    private static let all = #"(?:(?:any|all|all of|my|the|more|your|other) )*(?:reminders|nudges|notifications|alerts|pings|nags|nagging|reminding)"#
    private static let ofAll = Rx("^(?:no|mute|pause|silence|stop|hold|hold back|hold off|hold off on|hush|suspend|snooze|skip|switch off|turn off|disable)(?: with)? " + all + #"(?: off| back)?(?: (.+))?$|^(?:mute|pause|silence|hold|snooze|turn|switch) (?:off )?"# + all + "(?: off)(?: (.+))?$")
    private static let ofMe = Rx(#"^(?:don't|no|stop) (?:remind(?:ing)?|nag(?:ging)?|nudg(?:e|ing)|ping(?:ing)?|bother(?:ing)?|disturb(?:ing)?|bug(?:ging)?|notify(?:ing)?|interrupt(?:ing)?) me (?:(?:of|about|with) (?:anything|everything|any reminders|reminders|any of it) |at all )?((?:for|until|till|in|during|before) .+)$"#)
    private static let hush = Rx(#"^(?:(?:be|stay|keep|go) (?:quiet|silent)|quiet|silence|i (?:need|want|would like|'d like) (?:some |a bit of |a little )?(?:quiet|silence|peace(?: and quiet)?)|leave me alone|(?:do|don't) not disturb|don't disturb|dnd|hold everything(?: back)?) ((?:for|until|till) .+)$"#)
    static let resume = Rx("^(?:(?:unmute|un-mute|resume|unpause|un-pause|restart|reactivate|enable|turn on|switch on|start|bring back) " + all + "(?: again| back on| now)?|" + all + #" (?:back )?on(?: again)?|(?:turn|switch) "# + all + #" (?:back )?on(?: again)?|(?:you can |you may )?(?:start )?remind(?:ing)? me again|(?:end|stop|cancel|lift) the (?:pause|quiet|silence)|you can (?:remind|nudge|disturb|ping) me (?:again|now))$"#)

    /// What stands behind the request for quiet: the time words, or nothing. nil: it is no such request.
    private func pauseWords(_ t: String) -> String? {
        if let g = Self.ofAll.groups(t) { return (g[1] ?? "") + (g[2] ?? "") }
        if let g = Self.hush.groups(t) { return g[1] }
        // Right after a reminder went off, "don't remind me until three" is about that one.
        if let g = Self.ofMe.groups(t), let time = g[1] {
            let one = !Rx(#"\b(?:anything|everything|reminders|disturb|bother|interrupt)"#).matches(t)
            if one, let last = runtime.nagHistory().last, now.timeIntervalSince(last.firedAt) < 3600 { return nil }
            return time
        }
        return nil
    }
    /// "Two hours", "for the next half an hour", "until six", "for the rest of the day". nil: that is no time, or one that is over.
    func end(of words: String) -> Date? {
        let t = Rx(#"^(?:for|in|during|over) (?:about |around )?(?:the )?(?:next |coming )?|^(?:the )?next |^(?:about|around|roughly) "#).removing(from: words.lowercased()).trimmingCharacters(in: .whitespaces)
        let cal = resolver.calendar
        if Rx(#"^(?:(?:the )?rest of (?:the |to)day|today|the day|all day|tonight)$"#).matches(t) { return cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) }
        if let s = TimeResolver.seconds(ofLength: Rx(#"^(?:a )?couple(?: of)? "#).removing(from: t, with: "two ")), s >= 60, s <= Self.longest { return now.addingTimeInterval(s) }
        guard let g = Rx(#"^(?:until|till|before|up to) (?:it's |it is )?(.+)$"#).groups(words.lowercased()), let u = g[1] else { return nil }
        let ex = resolver.extract(from: "at " + u), when = resolver.extract(from: u).whenText ?? ex.whenText
        guard let when, resolver.extract(from: u).rest.isEmpty || ex.rest.isEmpty, let d = resolver.resolve(when, now: now)?.date, d > now, d.timeIntervalSince(now) <= Self.longest else { return nil }
        return d
    }
    private func clock(_ d: Date) -> String { Voice.describe(d, now: now, timeZone: runtime.options.timeZone).replacingOccurrences(of: "today at ", with: "") }
    func askHowLong() -> RoutedReply {
        lock.withLock { asked = (runtime.turns, TurnChannel.current) }
        return RoutedReply(lines: ["For how long?"], asksBack: true)
    }
    func pause(until d: Date) async -> RoutedReply {
        guard let was = try? await runtime.store.preferences(), await keep(d) else { return RoutedReply(lines: ["I could not save that, so reminders go on as before."]) }
        lock.withLock { set = (was.pausedUntil, mark) }
        return RoutedReply(lines: ["No reminders until \(clock(d)). Timers and alarms still ring, and what comes due waits. Say \"reminders back on\" to end it sooner."])
    }
    private func goOn() async -> RoutedReply? {
        guard let p = try? await runtime.store.preferences().pausedUntil, p > now else { return RoutedReply(lines: ["Reminders are on. Nothing was paused."]) }
        guard await keep(nil) else { return RoutedReply(lines: ["I could not save that. The pause goes on until \(clock(p))."]) }
        lock.withLock { set = (p, mark) }
        return RoutedReply(lines: ["Reminders are back on."])
    }
    /// "Undo", when this was the newest change.
    private func takeBack() async -> RoutedReply? {
        if let h = lock.withLock({ () -> (before: QuietSpan, mark: WriteMark)? in defer { hours = nil }; return hours }), h.mark == mark, await HouseSettings(runtime: runtime).setQuietHours(h.before) {
            return RoutedReply(lines: [h.before.isOff ? "Undone. Quiet hours are off, as before." : "Undone. Quiet hours are \(Self.span(h.before)) again."])
        }
        guard let s = lock.withLock({ () -> (before: Date?, mark: WriteMark)? in defer { set = nil }; return set }), s.mark == mark, await keep(s.before) else { return nil }
        guard let p = s.before, p > now else { return RoutedReply(lines: ["Undone. Reminders are on as before."]) }
        return RoutedReply(lines: ["Undone. Reminders are paused until \(clock(p)) again."])
    }
    // MARK: the quiet hours of every day

    /// "Turn quiet hours off", "quiet hours on". The times themselves are set by the settings.
    private func quietHours(_ raw: String) async -> RoutedReply? {
        let p = FallbackParser(resolver: resolver).parse(raw, now: now).compactMap(\.pref)
        guard p.count == 2, p[0].key == "quiet_start", p[1].key == "quiet_end", let a = Int(p[0].value), let b = Int(p[1].value) else { return nil }
        let house = HouseSettings(runtime: runtime), off = a == b
        guard let was = await house.quietHours() else { return nil }
        let to = off ? QuietSpan(start: 0, end: 0) : lock.withLock { usual } ?? (was.isOff ? QuietSpan(start: a, end: b) : was)
        if to == was || off && was.isOff { return RoutedReply(lines: [off ? "Quiet hours are off already." : "Quiet hours are on already, \(Self.span(was))."]) }
        guard await house.setQuietHours(to) else { return RoutedReply(lines: ["I could not save that, so quiet hours stay as they were."]) }
        lock.withLock { hours = (was, mark); usual = off ? was : nil }
        return RoutedReply(lines: [off ? "Quiet hours are off. Reminders may come at any hour. Say \"undo\" or \"quiet hours on\" to have \(Self.span(was)) again." : "Quiet hours are on, \(Self.span(to))."])
    }
    private static func span(_ q: QuietSpan) -> String { "\(clock(q.start, q.startMinute)) to \(clock(q.end, q.endMinute))" }
    private static func clock(_ h: Int, _ m: Int) -> String { "\(h % 12 == 0 ? 12 : h % 12)" + (m == 0 ? "" : String(format: ":%02d", m)) + (h < 12 ? " AM" : " PM") }
    private func keep(_ d: Date?) async -> Bool { (try? await runtime.store.setPreference(key: "paused_until", value: d.map { String($0.timeIntervalSince1970) } ?? "0")) != nil }
}
