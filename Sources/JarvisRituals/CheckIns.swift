import Foundation
import JarvisCore
import KitRituals

/// What Jarvis may say by itself, besides reminders and the digest. Off until the user asks for it. Rules only: no model decides to speak.
public enum CheckInKind: String, Codable, CaseIterable, Sendable { case morning, late, evening }

/// What the app knows about the user right now. nil means unknown, and then nothing is said.
public struct Presence: Sendable {
    public var screenLocked: Bool?, inCall: Bool?
    /// Jarvis or the user is speaking, or something waits for an answer.
    public var busy: Bool
    /// Seconds since the last key or mouse movement.
    public var idle: TimeInterval?
    /// When the last safety card was shown.
    public var cardAt: Date?
    public init(screenLocked: Bool?, inCall: Bool?, busy: Bool, idle: TimeInterval?, cardAt: Date? = nil) { self.screenLocked = screenLocked; self.inCall = inCall; self.busy = busy; self.idle = idle; self.cardAt = cardAt }
}

/// Kept in `rituals.sqlite`. Times, kinds and ids only.
struct CheckInState: Codable, Equatable {
    struct Asked: Codable, Equatable { var at: Date, day: String, kind: CheckInKind, about: [String], accepted: Bool? }
    var on = false
    var muted: Set<CheckInKind> = []
    var quietDay: String?
    var asked: [Asked] = []
}

/// Every limit on speaking first, as one pure function. All of them must allow it.
enum OfferJudge {
    static let perDay = 3, apart: TimeInterval = 90 * 60, away: TimeInterval = 600, afterCard: TimeInterval = 600, subject: TimeInterval = 7 * 86400
    enum Refusal: String { case off, muted, quietDay, quietHours, locked, call, busy, away, card, dayFull, tooSoon, repeated, unwanted, disliked }

    /// `others`: how many other things were said unasked today (digest, dates).
    static func refusal(_ kind: CheckInKind, about: [String], state s: CheckInState, presence p: Presence, now: Date, day: String, quiet: Bool, others: Int) -> Refusal? {
        guard s.on else { return .off }
        if s.muted.contains(kind) { return .muted }
        if s.quietDay == day { return .quietDay }
        if quiet { return .quietHours }
        if p.screenLocked != false { return .locked }
        if p.inCall != false { return .call }
        if p.busy { return .busy }
        guard let idle = p.idle, idle <= away else { return .away }
        if let c = p.cardAt, now.timeIntervalSince(c) < afterCard { return .card }
        let today = s.asked.filter { $0.day == day }
        if today.count + others >= perDay { return .dayFull }
        // A clock that was set back counts as too soon.
        if let last = s.asked.map(\.at).max(), now.timeIntervalSince(last) < apart { return .tooSoon }
        if today.contains(where: { $0.kind == kind }) { return .repeated }
        if !about.isEmpty, about.allSatisfy({ id in s.asked.contains { $0.about.contains(id) && now.timeIntervalSince($0.at) < subject } || s.asked.filter { $0.about.contains(id) }.count >= 2 }) { return .repeated }
        // No answer is an answer.
        if today.count >= 2, today.suffix(2).allSatisfy({ $0.accepted != true }) { return .unwanted }
        let recent = s.asked.filter { $0.kind == kind && now.timeIntervalSince($0.at) < 14 * 86400 }
        if recent.count >= 10, Double(recent.filter { $0.accepted == true }.count) < 0.3 * Double(recent.count) { return .disliked }
        return nil
    }
}

/// What the user says about it. Whole sentences.
enum CheckInCommand: Equatable {
    case on, off, quietToday, stopThat, why

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: "^(?:\(p))$", options: [.caseInsensitive]) }
    private static let table: [(CheckInCommand, NSRegularExpression)] = [
        (.on, rx(#"(?:you (?:can|may) )?(?:speak|talk|chime) (?:up|in|first)(?: (?:when|if) (?:it|something) (?:matters|is important|comes up))?|(?:turn|switch) on (?:the |your )?check[- ]?ins|(?:turn|switch) (?:the |your )?check[- ]?ins (?:back )?on|(?:(?:start|you (?:can|may)) )?check(?:ing)? in (?:on|with) me"#)),
        (.off, rx(#"(?:stop|quit|no more) (?:speaking up|chiming in|check(?:ing)?[- ]?ins?(?: (?:on|with) me)?)|(?:do not|don't) (?:speak up|chime in|check in (?:on|with) me)(?: any ?more)?|(?:turn|switch) off (?:the |your )?check[- ]?ins|(?:turn|switch) (?:the |your )?check[- ]?ins off|only speak when (?:i ask|spoken to)"#)),
        (.quietToday, rx(#"(?:be|stay|keep) quiet (?:for )?(?:today|the rest of the day)|no (?:more )?check[- ]?ins today|(?:do not|don't) (?:disturb|bother) me today|leave me alone today"#)),
        (.stopThat, rx(#"(?:please )?(?:stop|quit) (?:that|this|it|doing that|(?:telling|asking|reminding) me (?:that|this|about (?:that|this|it)))(?: please)?|(?:do not|don't) (?:tell|ask|remind) me (?:that|this|about (?:that|this|it))(?: again| any ?more)?|(?:do not|don't) ask(?: me)? again"#)),
        (.why, rx(#"why (?:did|do|are) you (?:say(?:ing)? that|ask(?:ing)?(?: me)?(?: that)?|tell(?:ing)? me that|speak(?:ing)? up)"#)),
    ]
    static func parse(_ raw: String) -> CheckInCommand? {
        let t = RitualCommand.clean(raw)
        guard t.count <= 80 else { return nil }
        return table.first { $0.1.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil }?.0
    }
}

extension RitualDesk {
    /// The last remark, while an answer to it is possible.
    struct Offer { var kind: CheckInKind, at: Date, turn: Int, open = true }

    private func say(_ s: String, asks: Bool = false, listed: [TaskItem] = []) -> RoutedReply { RoutedReply(lines: [s], privateInput: true, asksBack: asks, listed: listed) }

    // MARK: speaking first

    /// Asked on every timed check when nothing else was to be said. The facts are read now, so nothing finished or moved is mentioned.
    /// The line holds counts only: whoever is in the room may hear it.
    public func checkIn(_ p: Presence) async -> String? {
        do {
            guard let s = try existing(), !isWaiting else { return nil }
            let state = try s.checkIns()
            guard state.on else { return nil }
            let now = clockNow, day = todayISO, prefs = try await preferences(), others = try s.claimed(day: day).filter { !$0.hasPrefix("checkin:") }.count
            var cal = Calendar(identifier: .gregorian); cal.timeZone = runtime.options.timeZone
            let quiet = prefs.inQuietHours(now, calendar: cal)
            // The cheap limits first; the facts are only read when something might be said.
            guard CheckInKind.allCases.contains(where: { OfferJudge.refusal($0, about: [], state: state, presence: p, now: now, day: day, quiet: quiet, others: others) == nil }) else { return nil }
            for kind in CheckInKind.allCases {
                guard let (line, about) = try await remark(kind, s, state, cal),
                      OfferJudge.refusal(kind, about: about, state: state, presence: p, now: now, day: day, quiet: quiet, others: others) == nil,
                      try s.changeCheckIns({ st in
                          guard OfferJudge.refusal(kind, about: about, state: st, presence: p, now: now, day: day, quiet: quiet, others: others) == nil, try s.claimOnce("checkin:\(kind.rawValue)", day: day) else { return false }
                          st.asked = st.asked.suffix(80) + [.init(at: now, day: day, kind: kind, about: about, accepted: nil)]
                          return true
                      }) else { continue }
                setOffer(Offer(kind: kind, at: now, turn: runtime.turns))
                return line
            }
        } catch { NSLog("Check-in: \(type(of: error))") }
        return nil
    }

    static func count(_ n: Int) -> String { n < 11 ? ["no", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"][n] : "\(n)" }
    private func late(_ now: Date) async throws -> [TaskItem] { try await open().filter { $0.effectiveDue.map { $0 < now } ?? false }.sorted { ($0.due ?? now) < ($1.due ?? now) } }
    private func open() async throws -> [TaskItem] { try await runtime.store.allTasks().filter { $0.status == .open } }

    private func remark(_ k: CheckInKind, _ s: RitualStore, _ state: CheckInState, _ cal: Calendar) async throws -> (String, [String])? {
        let now = clockNow, hour = cal.component(.hour, from: now), settings = try s.rituals()
        switch k {
        case .morning:
            // The timed digest says the same and more.
            guard (4..<12).contains(hour), try !s.digestIsOn(), try !s.claimed(day: todayISO).contains(where: { $0.hasPrefix("digest") }) else { return nil }
            let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now
            let over = try await late(now).count, today = try await open().filter { $0.effectiveDue.map { $0 >= now && $0 < end } ?? false }.count
            guard over + today > 0 else { return nil }
            let what = today == 0 ? "\(Self.count(over).capitalized) \(over == 1 ? "thing is" : "things are") late."
                : "\(Self.count(today).capitalized) \(today == 1 ? "thing" : "things") today" + (over == 0 ? "." : ", and \(Self.count(over)) \(over == 1 ? "is" : "are") late.")
            return ("Good morning. \(what) Want to hear \(over + today == 1 ? "it" : "them")?", [])
        case .late:
            // Its own reminder has just been given; two hours later it was passed over.
            let old = try await late(now.addingTimeInterval(-7200))
            guard (12..<21).contains(hour), !old.isEmpty else { return nil }
            return ("\(Self.count(old.count).capitalized) \(old.count == 1 ? "thing is" : "things are") late. Shall we look at \(old.count == 1 ? "it" : "them")?", old.map(\.id.uuidString))
        case .evening:
            guard !settings.eveningEnabled, String(format: "%02d:%02d", hour, cal.component(.minute, from: now)) >= settings.eveningTime, hour >= 12 else { return nil }
            if let done = await workLogged() { return done ? nil : ("Nothing about work is in today's log yet. Want to tell me?", []) }
            return try s.evenings().answers(todayISO).isEmpty ? ("The day is nearly done. Shall we do the evening review?", []) : nil
        }
    }

    // MARK: answers

    /// True for a sentence that must reach this desk before anything that might take it for something else.
    public func takes(_ raw: String) -> Bool {
        if let c = CheckInCommand.parse(raw) { return ![.stopThat, .why].contains(c) || currentOffer != nil }
        return false
    }

    func answerCheckIn(_ raw: String, _ turn: Int) async throws -> RoutedReply? {
        if takeWish(turn) {
            if let yes = SpokenAnswer.read(raw, to: "May I?") {
                guard yes else { return say("Then I speak only when you ask.") }
                try store().changeCheckIns { $0.on = true; $0.muted = []; $0.quietDay = nil }
                return say("All right. Say \"stop that\" when something is not useful, or \"be quiet today\".")
            }
        }
        let offer = currentOffer
        if let c = CheckInCommand.parse(raw) {
            switch c {
            case .on:
                if try existing()?.checkIns().on == true, try existing()?.checkIns().muted.isEmpty == true { return say("I already do, three times a day at most.") }
                wish(turn)
                return say("I would speak first three times a day at most: in the morning, when things are late, and in the evening. Never in your quiet hours or in a call, and with counts only. Shall I?", asks: true)
            case .off:
                guard let s = try existing() else { return say("I only speak when you ask, and when a reminder is due.") }
                try s.changeCheckIns { $0.on = false }; setOffer(nil)
                return say("I will only speak when you ask, and when a reminder is due.")
            case .quietToday:
                let day = todayISO; try store().changeCheckIns { $0.quietDay = day }; try note(false); setOffer(nil)
                return say("Quiet for today. Reminders you set still come.")
            case .stopThat:
                guard let offer else { return nil }
                _ = try store().changeCheckIns { $0.muted.insert(offer.kind) }; try note(false); setOffer(nil)
                return say("I will not bring that up again. Say \"speak up\" if you want it back.")
            case .why:
                guard let offer else { return nil }
                switch offer.kind {
                case .morning: return say("Because it was morning and something is due today or late.")
                case .late: return say("Because something has been late for more than two hours.")
                case .evening: return say("Because it is evening and nothing was written down for today.")
                }
            }
        }
        guard let offer, offer.open, offer.turn + 1 == turn, clockNow.timeIntervalSince(offer.at) < 90 else { return nil }
        closeOffer()
        let word = RitualCommand.clean(raw).lowercased()
        guard let yes = ["ok", "okay", "please", "tell me", "go on", "let's do it"].contains(word) ? true : ["later", "not today"].contains(word) ? false : SpokenAnswer.read(raw, to: "Shall I?") else { return nil }
        try note(yes)
        guard yes else { return say("All right.") }
        switch offer.kind {
        case .morning: return try await digestNow()
        case .late:
            let all = try await late(clockNow), names = try existing()?.rituals().speakPrivate ?? false
            guard !all.isEmpty else { return say("Nothing is late any more.") }
            let some = Array(all.prefix(3)), titles = some.map { DigestComposer.title($0.title, speakPrivate: names) }
            var r = screened(titles.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ") + (all.count > 3 ? " And \(Self.count(all.count - 3)) more." : "") + " Done, or move \(all.count == 1 ? "it" : "one")?")
            if r.lines.count == 1 { r.listed = some; r.asksBack = true }
            return r
        case .evening:
            if await workLogged() != nil { return say("What did today go into? Say it like: log 2 hours on the deck.", asks: true) }
            return try await startReview(turn)
        }
    }

    /// Keeps whether the last remark was welcome.
    private func note(_ yes: Bool) throws {
        guard let offer = currentOffer, let s = try existing() else { return }
        try s.changeCheckIns { st in if let i = st.asked.lastIndex(where: { $0.kind == offer.kind }), st.asked[i].accepted == nil { st.asked[i].accepted = yes } }
    }
}

extension RitualStore {
    /// An unreadable row means off.
    func checkIns() throws -> CheckInState { try setting("checkins").flatMap { try? JSONDecoder().decode(CheckInState.self, from: Data($0.utf8)) } ?? CheckInState() }
    /// Read, changed and written as one step: the timed check, a sentence and another program may all do it at the same moment.
    func changeCheckIns<T>(_ change: (inout CheckInState) throws -> T) throws -> T {
        try db.transaction { let was = try checkIns(); var s = was; let r = try change(&s); if s != was { try set(s) }; return r }
    }
    private func set(_ s: CheckInState) throws { try set("checkins", String(decoding: JSONEncoder().encode(s), as: UTF8.self)) }
}
