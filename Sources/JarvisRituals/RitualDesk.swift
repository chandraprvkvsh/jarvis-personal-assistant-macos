import Foundation
import JarvisCore
import JarvisAdvisor
import JarvisJournal
import JarvisScheduler
import JarvisSuite
import KitAdvice
import KitProactive
import KitRituals

/// The daily digest, the evening review and the personal dates, by voice or typing, plus the one timed check that may speak unasked.
/// Rules only. It is asked after the crisis and health routers and before every other command, because an answer to an evening question
/// may sound like one.
public final class RitualDesk: UtteranceRouter, @unchecked Sendable {
    let runtime: Runtime
    /// Lines of the deals card, or nothing. Set at start-up.
    public var pipeline: @Sendable () async -> [String] = { [] }
    private let lock = NSLock()
    private var opened: RitualStore?

    /// Something that waits for the very next sentence. `turn` is the runtime's turn number when it began to wait.
    private struct Review { var talk: EveningConversation; var turn: Int }
    private struct Confirm { var action: Action; var turn: Int; var until: Date; var channel: TurnChannel }
    /// What the last deletion took, for the "undo" that comes right after it.
    private struct Deleted { var batch: RitualStore.Batch; var memories: [UUID]; var turn: Int }
    private struct Last { var saved: RitualStore.Saved; var turn: Int; var inReview: Bool }
    private enum Action { case dates([Int]), person(String), evenings(Int) }
    private var review: Review?
    private var confirm: Confirm?
    private var last: Last?
    private var deleted: Deleted?
    private var lastPurge = Date.distantPast
    /// The date the user has just saved or asked for by name, for a "forget that" that comes a little later.
    private var pointed: (id: Int, words: String, turn: Int)?

    /// Whether work of today is in the life log. nil: there is no log. Set at start-up.
    public var workLogged: @Sendable () async -> Bool? = { nil }
    // The remark Jarvis made by itself, and the turn in which it asked whether it may (CheckIns.swift).
    private var offer: Offer?, wished: Int?
    /// "Stop that" and "why did you say that" work for ten minutes.
    var currentOffer: Offer? { lock.withLock { offer.flatMap { now.timeIntervalSince($0.at) < 600 ? $0 : nil } } }
    func setOffer(_ o: Offer?) { lock.withLock { offer = o } }
    func closeOffer() { lock.withLock { offer?.open = false } }
    func wish(_ turn: Int) { lock.withLock { wished = turn } }
    func takeWish(_ turn: Int) -> Bool { lock.withLock { defer { wished = nil }; return wished.map { $0 + 1 == turn } ?? false } }
    var clockNow: Date { now }
    var todayISO: String { today.iso }
    func preferences() async throws -> Preferences { try await prefs() }

    public init(runtime: Runtime) { self.runtime = runtime }

    // MARK: store

    private var path: String { (runtime.options.dataDir as NSString).appendingPathComponent(RitualStore.fileName) }
    func store() throws -> RitualStore { try lock.withLock { if let opened { return opened }; let s = try RitualStore(path: path); try s.purgeTrash(before: runtime.clock.now().addingTimeInterval(-Trash.seconds)); lastPurge = runtime.clock.now(); opened = s; return s } }
    /// Nil until something was saved: asking never creates the file.
    public func existing() throws -> RitualStore? { FileManager.default.fileExists(atPath: path) ? try store() : nil }

    private var now: Date { runtime.clock.now() }
    private var zone: TimeZone { runtime.options.timeZone }
    private var today: CivilDate { CivilDate.local(now.timeIntervalSince1970, zone).date }

    // MARK: one sentence

    public func route(_ text: String) async -> RoutedReply? {
        do { return try await answer(text) } catch let e as RitualError { return Self.say("I could not do that: \(e.message).") } catch {
            NSLog("Rituals: \(type(of: error))")      // never the text
            return Self.say("I could not read or save that just now. Nothing was changed.")
        }
    }

    /// Everything said here is personal: the history keeps a stand-in, and no later model turn sees it.
    private static func say(_ lines: String..., asks: Bool = false) -> RoutedReply { RoutedReply(lines: lines, privateInput: true, asksBack: asks) }

    private func answer(_ text: String) async throws -> RoutedReply? {
        let turn = runtime.turns
        if let c = lock.withLock({ () -> Confirm? in defer { confirm = nil }; return confirm }), c.turn + 1 == turn, c.until > now {
            let word = RitualCommand.clean(text).lowercased()
            if c.channel != TurnChannel.current {
                // The question stays open for the channel it was asked in.
                lock.withLock { confirm = c; confirm?.turn = turn }
                if ["yes", "yeah", "yep", "yup", "sure", "confirm", "do it", "ok", "okay", "haan", "ha", "no", "nope"].contains(word) { return Self.say("That was asked \(c.channel == .typed ? "on screen" : "aloud"), so it is answered there.") }
            } else if ["yes", "yeah", "yep", "yup", "sure", "confirm", "do it", "yes do it", "yes, do it", "yes forget it", "ok", "okay", "haan", "ha"].contains(word) { return try await perform(c.action) }
            if ["no", "nope", "nah", "don't", "cancel", "keep it", "never mind", "nahi", "no that's okay", "no that's ok", "no that's fine"].contains(word.replacingOccurrences(of: ",", with: "")) { return Self.say("Kept.") }
        }
        if let r = try await answerCheckIn(text, turn) { return r }
        if let r = try await restore(RitualCommand.clean(text).lowercased(), turn) { return r }
        let command = RitualCommand.parse(text, today: today)
        if command == .forgetLast { return try forgetLast(turn) }
        // A question or an order for someone else is no answer. "I'm grateful for ..." is one.
        let answerLike: Bool = switch command { case nil, .appreciate?: !SuiteRouter.isOwnQuestion(text); default: false }
        if answerLike, let r = try reviewAnswer(text, turn) { return r }
        if !answerLike, command != .evening { lock.withLock { if let r = review, r.turn + 1 == turn { review = nil } } }
        guard let command else { return nil }
        return try await run(command, turn)
    }

    /// Saves the birthday or anniversary these words state. nil when they state none, or not on which day.
    public func date(in words: String) async -> RoutedReply? {
        guard case let .saveDate(name, kind, label, date)? = RitualCommand.parse(words, today: today) ?? RitualCommand.parse(String(words.prefix { $0 != "," }), today: today) else { return nil }
        return try? saveDate(name, kind, label, date, runtime.turns)
    }
    private func run(_ c: RitualCommand, _ turn: Int) async throws -> RoutedReply? {
        switch c {
        case .digest: return try await digestNow()
        case .skipDigest:
            guard let s = try existing(), try s.digestIsOn() else { return Self.say("The daily digest is off, so there is none to skip.") }
            // The same mark as when it has been read out: once a day, and tomorrow's is untouched.
            guard try s.claim(DigestDelivery.key(now: now.timeIntervalSince1970, tz: zone), day: today.iso) else { return Self.say("Today's digest is already done with. The next one comes tomorrow.") }
            return Self.say("No digest today. The next one comes tomorrow. You can still say good morning.")
        case .evening: return try await startReview(turn)
        case .eveningHistory:
            let days = try existing()?.evenings().history(days: 7).map(\.day) ?? []
            return Self.say(days.isEmpty ? "You have no evening answers saved yet. Say evening review to start one." : "You have evening answers for \(days.count) of the last evenings, the latest on \(Self.dayWords(days[0])). Say read my last evening review to hear it.")
        case .readLastEvening: return try readLast()
        case .badTime: return Self.say("I did not get the time. Say it like: at 8:30.")
        case let .digestSetting(on, time): return try await setDigest(on, time)
        case let .eveningSetting(on, time):
            try store().updateRituals(evening: on, time: time)
            guard on else { return Self.say("The evening prompt is off. You can still say evening review.") }
            let t = try store().rituals().eveningTime
            return Self.say("I will tell you every day at \(Self.clock(t)) that the evening review is ready." + (try await quiet(at: t) ? " That is inside your quiet hours, so I would stay silent. Pick an earlier time." : ""))
        case let .appreciationSetting(on):
            try store().updateRituals("appreciation_enabled", on)
            return Self.say(on ? "Once a week, in the digest, I will leave you a moment to say what you appreciated." : "The weekly appreciation is off.")
        case .names(on: false):
            try existing()?.updateRituals("speak_private", false)
            return Self.say("I will not say names of people close to you.")
        case .names(on: true): return Self.say("That is switched on at the keyboard only: jarvisctl rituals speak-names on.")
        case let .saveDate(name, kind, label, date): return try saveDate(name, kind, label, date, turn)
        case .dateUnclear: return Self.say("I need the day and the month. Say it like: our anniversary is June 3.")
        case .listDates: return try listDates()
        case let .whenIs(name, kind):
            guard let d = try existing()?.dates(named: name, kind: kind).first else { return Self.say("I have no such date.") }
            if try existing()?.dates(named: name, kind: kind).count == 1 { lock.withLock { pointed = (d.id, name == RitualStore.own ? "your \(kind)" : "\(name)'s \(kind)", turn) } }
            return Self.say("\(SpokenDate.words(month: d.month, day: d.day)), \(try inDays(d)).")
        case let .forgetDate(name, kind):
            guard let d = try existing()?.dates(named: name, kind: kind), let first = d.first else { return Self.say("I have no such date.") }
            return ask(.dates(d.map(\.id)), "the \(kind) on \(SpokenDate.words(month: first.month, day: first.day))", "forget it", turn)
        case .forgetAllDates:
            guard let d = try existing()?.dates(), !d.isEmpty else { return Self.say("I have no saved dates.") }
            return ask(.dates(d.map(\.id)), Self.n(d.count, "date"), "forget all of them", turn)
        case let .forgetPerson(name): return try await askPerson(name, turn)
        case let .purgeEvenings(days):
            let cutoff = days == 0 ? "9999-12-31" : today.adding(days: -days)?.iso ?? ""
            let n = try existing()?.evenings().allRows.filter { $0.day < cutoff }.count ?? 0
            return n == 0 ? Self.say("There is nothing to delete.") : ask(.evenings(days), Self.n(n, "answer"), "delete them", turn)
        case let .appreciate(what):
            if Self.isHealth(what) { return Self.say(Self.healthLine) }
            keep(try store().saveAppreciation(what, now: now, day: today.iso), turn)
            return Self.say("Kept. Say forget that if you did not mean to.")
        case .export:
            guard let s = try existing() else { return Self.say("There is nothing to export yet.") }
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "yyyyMMdd-HHmmss"
            try s.export(to: (runtime.options.dataDir as NSString).appendingPathComponent("exports/rituals-\(f.string(from: now)).json"))
            return Self.say("Exported to the exports folder next to my data. It holds everything in plain words, so delete it when you are done with it.")
        case .forgetLast: return nil
        }
    }

    // MARK: words

    static func n(_ n: Int, _ one: String, _ many: String? = nil) -> String { "\(n) \(n == 1 ? one : many ?? one + "s")" }
    static func dayWords(_ iso: String) -> String { CivilDate.fromISO(iso).map { SpokenDate.words(month: $0.month, day: $0.day) } ?? iso }
    static func clock(_ hhmm: String) -> String {
        let p = hhmm.split(separator: ":").compactMap { Int($0) }
        guard p.count == 2 else { return hhmm }
        return "\(p[0] % 12 == 0 ? 12 : p[0] % 12)\(p[1] == 0 ? "" : String(format: ":%02d", p[1])) \(p[0] < 12 ? "AM" : "PM")"
    }
    static let healthLine = "That sounds like health, and I keep no health notes. Tell Vitalis if you want it logged."
    static func isHealth(_ t: String) -> Bool { HealthClauses.matches(t) || Sensitivity.category(of: t, default: "general") == "health" }

    private func quiet(at hhmm: String) async throws -> Bool {
        let p = try await prefs(), h = Int(hhmm.prefix(2)) ?? 0, m = Int(hhmm.suffix(2)) ?? 0
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        return cal.date(bySettingHour: h, minute: m, second: 0, of: now).map { p.inQuietHours($0, calendar: cal) } ?? false
    }
    /// Throws rather than hand out defaults: nothing is said unasked while the quiet hours cannot be read.
    private func prefs() async throws -> Preferences { try await runtime.store.preferences() }

    // MARK: "forget that" and "say yes"

    private func keep(_ s: RitualStore.Saved, _ turn: Int, inReview: Bool = false) { lock.withLock { last = Last(saved: s, turn: turn, inReview: inReview) } }

    /// Only the sentence right after the save means that save. Anything else is for the undo of the reminders.
    private func forgetLast(_ turn: Int) throws -> RoutedReply? {
        guard let l = lock.withLock({ last }), l.turn + 1 == turn else { return try askPointed(turn) }
        lock.withLock { last = nil; pointed = nil }
        let b = RitualStore.Batch(at: now)
        try store().undo(l.saved, trash: b)
        lock.withLock { deleted = Deleted(batch: b, memories: [], turn: turn) }
        if l.inReview, case let .evening(_, key, _) = l.saved, let q = Evening.questions.first(where: { $0.key == key }) {
            let later = lock.withLock { review?.talk.pending ?? [] }.filter { $0.key != key }
            lock.withLock { review = Review(talk: EveningConversation(pending: [(key: key, question: q.text)] + later, askedAt: now.timeIntervalSince1970), turn: turn) }
            return Self.say("Forgotten. \(q.text)", asks: true)
        }
        return Self.say("Forgotten." + (try store().trash().contains { $0.batch == b.id } ? " Say \"restore that\" to get it back." : ""))
    }

    /// "When is Meera's birthday?", then "forget that". The name is said back only here: the user has just said it aloud.
    private func askPointed(_ turn: Int) throws -> RoutedReply? {
        guard let p = lock.withLock({ () -> (id: Int, words: String, turn: Int)? in defer { pointed = nil }; return pointed }), p.turn + 1 == turn, let d = try existing()?.dates().first(where: { $0.id == p.id }) else { return nil }
        return ask(.dates([d.id]), "\(p.words) on \(SpokenDate.words(month: d.month, day: d.day))", "forget it", turn)
    }

    /// Typed: a question for the keyboard. Spoken: read back, and a yes after that.
    private func ask(_ a: Action, _ what: String, _ verb: String, _ turn: Int) -> RoutedReply {
        if TurnChannel.current == .spoken {
            TurnApprovals.current?.add(RoutedApproval(preview: "Shall I \(verb == "delete them" ? "delete" : "forget") \(what)", digest: ["rituals", "\(a)"], recoverable: true) { [weak self] in try await self?.perform(a).lines.joined(separator: " ") ?? "" })
            return Self.say("Let me read it back.")
        }
        lock.withLock { confirm = Confirm(action: a, turn: turn, until: now.addingTimeInterval(120), channel: .typed) }
        return Self.say("That is \(what). Say yes to \(verb).", asks: true)
    }

    // MARK: trash

    private static let restoreRx = try! NSRegularExpression(pattern: #"^(?:restored?|undelete|on delete|recover|bring back) (.+?)(?: (?:from|out of) (?:the |my )?(?:trash|bin))?$"#)
    private static let filler: Set<String> = ["my", "our", "the", "all", "of", "every", "everything", "anything", "about", "on", "saved", "personal", "you", "know", "had", "and", "please"]
    private static let singular = ["birthdays": "birthday", "anniversaries": "anniversary", "dates": "date", "answers": "answer", "reviews": "review", "evenings": "evening", "appreciations": "appreciation"]
    private static func words(_ t: String) -> [String] {
        Relationships.fold(t).replacingOccurrences(of: #"['\x{2019}]s\b"#, with: "", options: .regularExpression).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.map { singular[$0] ?? $0 }
    }

    /// "undo" right after a deletion, or "restore our anniversary" within 30 days. nil: not about anything kept here.
    private func restore(_ said: String, _ turn: Int) async throws -> RoutedReply? {
        let just = lock.withLock { () -> Deleted? in defer { deleted = nil }; return deleted }
        if let just, just.turn + 1 == turn, ["undo", "undo that", "undo it", "restore that", "restore it", "restored it", "restored that", "bring it back", "bring that back"].contains(said) {
            return try await putBack(try store().trash().filter { $0.batch == just.batch.id }.map(\.id), just.memories)
        }
        guard let m = Self.restoreRx.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)), let s = try existing() else { return nil }
        let raw = (said as NSString).substring(with: m.range(at: 1)), want = Set(Self.words(raw)).subtracting(Self.filler)
        guard !want.isEmpty else { return nil }
        var hits = try s.trash().filter { t in
            let kind = t.source == "dates" ? "\(t.kind) date" : t.source == "evenings" ? "evening review answer" : "appreciation"
            return want.isSubset(of: Set(Self.words("\(t.name) \(t.text) \(kind)")))
        }
        // "our anniversary" is the user's own, not everybody's.
        let own = hits.filter { $0.name == RitualStore.own }
        if !own.isEmpty, raw.hasPrefix("our ") || raw.hasPrefix("my "), !raw.contains("dates") { hits = own }
        // A person comes back with the memories that went with them.
        let about = raw.contains("about ") ? try await runtime.store.trashedMemories().filter { want.isSubset(of: Set(Self.words($0.text))) }.map(\.id) : []
        return hits.isEmpty && about.isEmpty ? nil : try await putBack(hits.map(\.id), about)
    }
    private func putBack(_ ids: [Int], _ memories: [UUID]) async throws -> RoutedReply {
        var n = ids.isEmpty ? 0 : try store().restore(ids)
        let back = try await runtime.store.trashedMemories().filter { memories.contains($0.id) }
        if !back.isEmpty { try await runtime.store.commit(back.map { StoreChange(event: EventRecord(ts: now, kind: "restored", payload: "{\"id\":\"\($0.id.uuidString)\"}"), memory: $0) }); n += back.count }
        return Self.say(n == 0 ? "You have told me something newer since then, so I left that as it is." : "\(Self.n(n, "thing")) \(n == 1 ? "is" : "are") back.")
    }

    private func perform(_ a: Action) async throws -> RoutedReply {
        let batch = RitualStore.Batch(at: now); var taken: [UUID] = []
        defer { let d = Deleted(batch: batch, memories: taken, turn: runtime.turns); lock.withLock { deleted = d } }
        switch a {
        case .dates(let ids): try store().deleteDates(ids, trash: batch)
        case .evenings(let days): try store().purgeEvenings(days: days, today: today, trash: batch)
        case .person(let name):
            try existing()?.forget(person: name, trash: batch)
            let gone = try await memories(naming: name).map { StoreChange(event: EventRecord(ts: now, kind: "forgot", payload: "{\"id\":\"\($0.id.uuidString)\"}"), removeMemory: $0.id) }
            if !gone.isEmpty { try await runtime.store.commit(gone); taken = gone.compactMap(\.removeMemory) }
            return Self.say("Forgotten. \(Self.inTrash), say \"restore that\" now, or later \"restore everything about\" and the name. Reminders, contacts, journal notes, health notes in Vitalis, and older backups and exports are not touched.")
        }
        // Names are not said back, so another person's date gets the sentence without one.
        let gone = try store().trash().filter { $0.batch == batch.id }, one = gone.first
        let how = one?.source == "evenings" ? "\"restore my evening reviews\"" : gone.count > 1 ? "\"restore all my dates\"" : one?.name == RitualStore.own ? "\"restore our \(one?.kind ?? "date")\"" : "\"restore that\" now, or later \"restore\" and whose date it was"
        return Self.say("Forgotten. \(Self.inTrash), say \(how).")
    }
    private static let inTrash = "It stays in the trash for \(Int(Trash.days)) days: to get it back"

    private func memories(naming name: String) async throws -> [JarvisCore.MemoryItem] {
        let target = try Relationships.forgetTarget(.string(name))
        return try await runtime.store.memories().filter { Relationships.mentions(name: target, in: $0.text) }
    }

    private func askPerson(_ name: String, _ turn: Int) async throws -> RoutedReply {
        let c = try existing()?.count(naming: name) ?? PersonCount(), m = try await memories(naming: name).count
        guard c.total + m > 0 else { return Self.say("I have nothing under that name in dates, evening answers or memory.") }
        let parts = [(c.dates, "date", nil), (c.evenings, "evening answer", nil), (c.appreciations, "appreciation", nil), (m, "memory", "memories")].filter { $0.0 > 0 }.map { Self.n($0.0, $0.1, $0.2) }
        return ask(.person(name), parts.joined(separator: ", "), "forget it all", turn)
    }

    // MARK: personal dates

    private func inDays(_ d: RitualStore.PersonalDate) throws -> String {
        let n = try Relationships.nextOccurrence(month: d.month, day: d.day, today: today) - today
        return n == 0 ? "today" : n == 1 ? "tomorrow" : "in \(n) days"
    }

    private func saveDate(_ name: String, _ kind: String, _ label: String, _ date: SpokenDate, _ turn: Int) throws -> RoutedReply {
        if Self.isHealth(name) { return Self.say(Self.healthLine) }
        let s = try store(), saved = try s.saveDate(name: name, kind: kind, label: label, date: date, now: now)
        keep(saved, turn)
        guard case let .date(id, was) = saved, let d = try s.dates().first(where: { $0.id == id }) else { return Self.say("Saved.") }
        // The user has just said it: a reminder that would be due this minute is not needed.
        let lead = try s.rituals().dateLeadDays
        let rows = [DateRecord(id: id, name: d.name, kind: d.kind, label: d.label, month: d.month, day: d.day)]
        let dueNow = Relationships.dueDates(rows, today: today, lead: lead, sent: { _ in false })
        try s.mark(Dictionary(dueNow.map { ($0.key, today.iso) }, uniquingKeysWith: { a, _ in a }))
        let what = (name == RitualStore.own ? "your " : kind == "anniversary" ? "an " : "a ") + kind
        let line = "\(was == nil ? "Saved" : "Changed"): \(what), \(SpokenDate.words(month: d.month, day: d.day))."
        guard let near = dueNow.first else { return Self.say("\(line) I will remind you \(Self.n(lead, "day")) before and on the day.") }
        return Self.say("\(line) That is \(try inDays(d))." + (near.days == 0 ? "" : " I will remind you on the day."))
    }

    private func listDates() throws -> RoutedReply {
        let day = today
        let all = try (existing()?.dates() ?? []).map { ($0, (try? Relationships.nextOccurrence(month: $0.month, day: $0.day, today: day)) ?? day) }.sorted { $0.1 < $1.1 }
        guard !all.isEmpty else { return Self.say("No dates saved. Say: remember our anniversary is June 3.") }
        let names = try store().rituals().speakPrivate
        let shown = try all.prefix(4).map { d, _ in
            let who = d.name == RitualStore.own ? "your \(d.kind)" : names ? "\(d.name)'s \(d.kind)" : "\(d.kind == "anniversary" ? "an" : "a") \(d.kind)"
            return "\(who) on \(SpokenDate.words(month: d.month, day: d.day)), \(try inDays(d))"
        }
        return screened("\(Self.n(all.count, "date")): \(shown.joined(separator: "; "))\(all.count > 4 ? "; and \(all.count - 4) later" : "").")
    }

    /// Stored words are read back only after the crisis and dose rules have seen them.
    func screened(_ t: String) -> RoutedReply {
        guard let hit = TextGuard.screen([t]) else { return Self.say(t) }
        return hit.kind == "crisis" ? RoutedReply(lines: DigestComposer.cardLines(unasked: false), privateInput: true) : Self.say("I would rather not read that out. It is in the export: say export my rituals.")
    }

    // MARK: evening review

    /// True while a question of the review waits for its answer.
    /// A sentence that another part of Jarvis took ends the wait: only the next one can be an answer.
    public var isWaiting: Bool { let t = runtime.turns; return lock.withLock { review.map { $0.turn + 1 >= t && now.timeIntervalSince1970 - $0.talk.askedAt <= EveningConversation.waitSeconds } ?? false } }

    /// A health sentence was handed over in the middle of a review: the review goes on after it.
    func skipTurn() { let t = runtime.turns; lock.withLock { if let r = review, r.turn + 1 == t { review?.turn = t } } }

    func startReview(_ turn: Int) async throws -> RoutedReply {
        let day = today, answers = try existing()?.evenings().answers(day.iso) ?? [:]
        let summary = await runtime.daySummary()
        let journal = (runtime.options.dataDir as NSString).appendingPathComponent("journal.sqlite")
        let start = day.startEpoch(zone).map { Date(timeIntervalSince1970: Double($0)) } ?? now
        let counts = FileManager.default.fileExists(atPath: journal) ? try? JournalStore(path: journal).weekCounts(since: start) : nil
        let s = Evening.start(day: day, sources: [("momentum", .value(.object([("completed_count", .int(summary.doneToday.count)), ("open_count", .int(summary.openCount))])))],
                              decisionsLogged: counts?.decisions ?? 0, notesAdded: counts?.notes ?? 0, answers: answers)
        let pending = s.questions.filter { answers[$0.key] == nil }.map { (key: $0.key, question: $0.text) }
        lock.withLock { review = pending.isEmpty ? nil : Review(talk: EveningConversation(pending: pending, askedAt: now.timeIntervalSince1970), turn: turn); last = nil }
        guard let first = pending.first else { return Self.say("\(s.summary) \(EveningRoute.allDone)") }
        return Self.say("\(s.summary) \(first.question) \(EveningRoute.how)", asks: true)
    }

    private static let labels = ["well": "what went well", "open": "what is still open", "letgo": "what to let go of"]

    private func reviewAnswer(_ text: String, _ turn: Int) throws -> RoutedReply? {
        guard let r = lock.withLock({ review }), r.turn + 1 == turn else { return nil }
        if RitualCommand.isOtherOrder(text) { lock.withLock { review = nil }; return nil }
        let clean = RitualCommand.clean(text)
        // "No" to "what went well" means there is nothing to say about it.
        let said = ["no", "nope", "nah", "na", "nahi", "nahin", "nothing", "none"].contains(clean.lowercased()) ? "skip" : clean
        var talk: EveningConversation? = r.talk, proposal: EveningConversation.Proposal?
        guard let replies = EveningConversation.handle(&talk, text: said, now: now.timeIntervalSince1970, ttsRecent: false, propose: { proposal = $0; return (nil, false) }) else {
            lock.withLock { review = talk.map { Review(talk: $0, turn: turn) } }
            return nil
        }
        var lead = replies.map(\.text).joined(separator: " ")
        if let p = proposal {
            var category = Sensitivity.category(of: p.text, default: p.category)
            if p.category == "health" || category == "health" { lead = Self.healthLine } else {
                if !Ritual.defaultAllowed.contains(category) { category = "relationship" }      // unreadable to the rules: treated as private
                keep(try store().saveEvening(day: today.iso, question: p.question, text: p.text, category: category, now: now), turn, inReview: true)
                lead = "Saved under \(Self.labels[p.question] ?? p.question)."
            }
            lead += talk.map { " Next: \($0.pending[0].question)" } ?? " " + EveningConversation.savedLast
        }
        lock.withLock { review = talk.map { Review(talk: $0, turn: turn) } }
        return Self.say(lead, asks: talk != nil)
    }

    private func readLast() throws -> RoutedReply {
        guard let s = try existing(), let day = try s.evenings().last().day else { return Self.say("You have no evening answers saved yet. Say evening review to start one.") }
        let answers = try s.evenings().answers(day), names = try s.rituals().speakPrivate
        let shown = Evening.keys.compactMap { k in answers[k].flatMap { a in names || !Ritual.privateCategories.contains(a.category) ? "\(Self.labels[k] ?? k): \(a.text)" : nil } }
        let held = answers.count - shown.count
        return screened("On \(Self.dayWords(day)). " + shown.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ") + (held == 0 ? "" : " \(Self.n(held, "private answer")) I will not read out."))
    }

    // MARK: digest

    private func setDigest(_ on: Bool, _ time: String?) async throws -> RoutedReply {
        let s = try store()
        var p = ProactiveSettings.load(raw: try s.proactiveRaw())
        p.digestEnabled = on; if let time { p.digestTime = time }
        // A time between the start of quiet hours and midnight, when they run past it, never comes: the next day it is not due again.
        if on {
            let q = try await prefs(), at = KitProactive.Quiet.minutes(p.digestTime, minutesOptional: false) ?? 0
            let start = q.quietStartHour * 60 + q.quietStartMinute, end = q.quietEndHour * 60 + q.quietEndMinute
            if start > end, at >= start { return Self.say("I have not changed the daily digest. At \(Self.clock(p.digestTime)) it would never be said, because your quiet hours run from then past midnight. Pick an earlier time.") }
        }
        try s.set("proactive", KitProactive.JSON.object([("budget_per_day", .int(p.budgetPerDay)), ("digest_enabled", .bool(on)), ("digest_time", .string(p.digestTime))]).dumps())
        guard on else { return Self.say("The daily digest is off. You can still say good morning.") }
        // Turned on after today's time: a "good morning" in the evening would be odd, so it begins tomorrow.
        let late = DigestDelivery.isDue(now: now.timeIntervalSince1970, tz: zone, digestTime: p.digestTime) ?? false
        if late { _ = try s.claim(DigestDelivery.key(now: now.timeIntervalSince1970, tz: zone), day: today.iso) }
        return Self.say("One digest a day, at \(Self.clock(p.digestTime))\(late ? ", starting tomorrow" : ""). Never in your quiet hours: then it waits until they end.")
    }

    private func engine(_ s: RitualStore, _ p: Preferences, again: Bool) throws -> RitualsEngine {
        func time(_ h: Int, _ m: Int) -> String { String(format: "%02d:%02d", h, m) }
        var snap = try s.snapshot(quiet: (time(p.quietStartHour, p.quietStartMinute), time(p.quietEndHour, p.quietEndMinute)))
        if again { let day = today.iso; snap.sent = snap.sent.filter { $0.value != day } }       // asked for: what was said today is said again
        return RitualsEngine(snapshot: snap, tz: zone)
    }
    /// "Your's anniversary" is how the kit joins the stored name for "our".
    private static func natural(_ p: RitualPrompt) -> RitualPrompt { var q = p; q.text = p.text.replacingOccurrences(of: "\(RitualStore.own)'s ", with: "\(RitualStore.own) "); return q }

    private func compose(_ prompts: [RitualPrompt]) async throws -> KitProactive.Digest {
        let s = try existing()
        return try await DigestComposer(runtime: runtime, pipeline: pipeline).build(now: now, rituals: prompts.filter { $0.kind != "evening" }.map(Self.natural),
                                                                                 carryOver: try s?.evenings().carryOver(on: nil, today: today), speakPrivate: try s?.rituals().speakPrivate ?? false)
    }

    /// Records what was said, so it is not said again by itself.
    private func delivered(_ ids: [String], _ e: RitualsEngine, _ s: RitualStore) throws {
        var after = e; after.commitDelivered(ids: ids, epoch: now.timeIntervalSince1970)
        try s.mark(after.snapshot.sent.filter { e.snapshot.sent[$0.key] == nil })
    }

    /// "Good morning": the digest now, whatever the hour. It takes the place of the timed one of the same day.
    func digestNow() async throws -> RoutedReply {
        guard let s = try existing() else { return RoutedReply(lines: DigestComposer.lines(try await compose([]), unasked: false), privateInput: true) }
        var e = try engine(s, try await prefs(), again: true)
        let d = try await compose(e.dueToday(epoch: now.timeIntervalSince1970, respectQuiet: false, mark: false))
        try delivered(d.ritualIds, e, s)
        if CivilDate.local(now.timeIntervalSince1970, zone).hour >= 4 { _ = try s.claim(DigestDelivery.key(now: now.timeIntervalSince1970, tz: zone), day: today.iso) }
        return RoutedReply(lines: DigestComposer.lines(d, unasked: false), privateInput: true)
    }

    // MARK: speaking unasked

    public func tick() async -> [String] {
        do { return try await due() } catch { NSLog("Rituals check: \(type(of: error))"); return [] }
    }

    private func due() async throws -> [String] {
        guard let s = try existing() else { return [] }
        if lock.withLock({ now.timeIntervalSince(lastPurge) > 86400 }) { lock.withLock { lastPurge = now }; try s.purgeTrash(before: now.addingTimeInterval(-Trash.seconds)) }
        guard !isWaiting else { return [] }
        let t = now.timeIntervalSince1970, day = today.iso, p = try await prefs()
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let quiet = p.inQuietHours(now, calendar: cal)
        let settings = ProactiveSettings.load(raw: try s.proactiveRaw())
        var gate = BudgetGate(budgetPerDay: settings.budgetPerDay, tz: zone, state: ProactiveState(day: day, keys: try s.claimed(day: day)))
        func said(_ key: String) -> Bool { gate.state.keys.contains(key) }
        let digestTime = DigestDelivery.isDue(now: t, tz: zone, digestTime: settings.digestTime) ?? false
        let e = try engine(s, p, again: false)

        let key = DigestDelivery.key(now: t, tz: zone)
        if settings.digestEnabled, digestTime, !said(key), try s.checkIns().quietDay != day {
            guard gate.admit(Nudge(key: key, priority: Policy.priority(ofKind: DigestDelivery.kind), validUntil: DigestDelivery.endOfDay(now: t, tz: zone)), quiet: quiet, now: t) == .deliver else { return [] }
            let d = try await compose(e.selectToday(epoch: t))
            guard try s.claim(key, day: day) else { return [] }
            try delivered(d.ritualIds, e, s)
            return DigestComposer.lines(d, unasked: true)
        }
        // "Be quiet today" holds these back too. Nothing is claimed, so a date inside its lead days is still told on a later day.
        guard try s.checkIns().quietDay != day else { return [] }
        // On their own: a personal date (not before the digest's hour) and the evening prompt. Everything else waits for the digest.
        for prompt in e.selectToday(epoch: t) where prompt.kind == "evening" || (prompt.kind == "relationship.digest" && digestTime) {
            guard !said(prompt.id), gate.admit(Nudge(key: prompt.id, priority: Policy.priority(ofKind: prompt.kind), validUntil: DigestDelivery.endOfDay(now: t, tz: zone)), quiet: quiet, now: t) == .deliver,
                  try s.claim(prompt.id, day: day) else { continue }
            try delivered([prompt.id], e, s)
            let text = Self.natural(prompt).text
            return TextGuard.isCard(text) ? DigestComposer.cardLines(unasked: true) : [text]
        }
        return []
    }
}

/// Sits right behind the safety router and answers nothing. It notes that a health sentence is about to leave for Vitalis, so the evening
/// review can go on after it.
public struct ReviewKeeper: UtteranceRouter {
    public let desk: RitualDesk
    public init(desk: RitualDesk) { self.desk = desk }
    public func route(_ text: String) async -> RoutedReply? { if desk.isWaiting, let part = HealthClauses.split(text), part.rest == nil { desk.skipTurn() }; return nil }
}

extension RitualStore {
    func digestIsOn() throws -> Bool { ProactiveSettings.load(raw: try proactiveRaw()).digestEnabled }
}
