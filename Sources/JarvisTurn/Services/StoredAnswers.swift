import Foundation
import JarvisCore
import JarvisScheduler
import JarvisServices
import JarvisSuite

/// Questions about what Momentum, Wellbeing and Vitalis have stored, answered from the records themselves: a sentence or two are said, the rest is
/// shown. Code words every answer, so nothing in it can be made up, and nothing of it leaves this Mac. Reads only.
extension ServicesRouter {
    static func old(_ k: ServiceKind) -> String { "\(k.name) is running, but its connection to me is an older one that cannot show me that. It needs its update." }
    static let noLog = "I find no health log from Vitalis on this Mac, so I cannot look that up."
    /// Stands for an answer from the log wherever a model reads what was said before.
    static let readOut = "I read out what is in the health log."
    static let logShut = "Vitalis does not let me look into your log. You can allow it there."
    static let logUnreadable = "I could not read your log in Vitalis just now."

    static let healthStays = "Wellbeing is not to be asked about your health, so I leave it at what is in your records."

    /// For a question to which Jarvis himself has no answer.
    func stored(_ raw: String) async -> RoutedReply? { if let services { await stored(raw, services, last: true) } else { nil } }
    /// nil: no such question, or somebody else has the better answer.
    func stored(_ raw: String, _ services: any PersonalServices, last: Bool = false) async -> RoutedReply? {
        guard !SplitTurn.isRest, isCalm(raw) else { return nil }
        let before = thread.recent(now: runtime.clock.now(), turn: runtime.turns).last.flatMap { $0.isHealth ? $0.question : nil }
        let body = HealthAsk.parse(raw) ?? before.flatMap { HealthAsk.next(raw, after: $0) }, ask = body == nil ? RecordAsk.parse(raw) : nil
        guard body != nil || ask != nil else { return nil }
        let state = await door.state()
        guard switches().siblingsEnabled, !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return nil }
        if let body { return await fromLog(body, raw) }
        guard allowed, let ask else { return nil }
        // A reminder of that name has its own answer.
        if case .thing(let x) = ask {
            let want = OwnerWords.stems(x)
            guard !want.isEmpty, !((try? await runtime.store.openTasks()) ?? []).contains(where: { want.isSubset(of: OwnerWords.stems($0.title)) }) else { return nil }
        }
        switch ask {
        case .life, .talks:
            do {
                let r = try await services.recordsWellbeing()
                if case .life(let slugs, let about) = ask { return life(slugs, about, r, raw) }
                return r.talks.isEmpty ? told(["You have not talked with Wellbeing yet."]) : told(["Your last talk with Wellbeing was \"\(r.talks[0])\"." + (r.talks.count > 1 ? " Before that, \"\(r.talks[1])\"." : "")], r.talks.count > 2 ? r.talks : [])
            } catch {
                // What Jarvis was told itself has its own place; only a question that needs Wellbeing hears that it is away.
                if case .life(let slugs, let about) = ask, !last, slugs.isEmpty, !about.isEmpty, !raw.lowercased().contains("being") { _ = onDown(.wellbeing); return nil }
                return away(.wellbeing, error)
            }
        default:
            do { return work(ask, try await services.recordsMomentum(), raw) } catch {
                switch ask {
                case .thing, .planned: if error as? ServiceFailure == .notRunning { _ = onDown(.momentum); await tellDown() }; return nil
                default: return away(.momentum, error)
                }
            }
        }
    }
    private func away(_ k: ServiceKind, _ e: Error) -> RoutedReply {
        switch e as? ServiceFailure {
        case .notRunning?, .notOurs?: down(k)
        case .tooOld?: told([Self.old(k)])
        default: told([Self.silent(k)])
        }
    }
    /// `more`: for the screen only. A door that has no screen form gets all of it.
    /// `health`: a spoken turn hears it only while health may be read out.
    private func told(_ said: [String], _ more: [String] = [], health: Bool = false) -> RoutedReply {
        if health, !switches().speaksHealth {
            if let report = TurnReport.current { if !report.typed { report.whole = (said + more).joined(separator: "\n"); report.only = Self.onScreen; return RoutedReply(lines: said, privateInput: true) } }
            // No screen to show it on: it is not said either.
            else if TurnChannel.current != .typed { return RoutedReply(lines: [Self.onScreen], privateInput: true) }
        }
        guard !more.isEmpty else { return RoutedReply(lines: said, privateInput: true) }
        guard let report = TurnReport.current else { return RoutedReply(lines: said + more, privateInput: true) }
        report.whole = (said + more).joined(separator: "\n")
        return RoutedReply(lines: said, privateInput: true)
    }

    // MARK: Vitalis

    private func fromLog(_ q: HealthAsk, _ raw: String) async -> RoutedReply? {
        let now = runtime.clock.now(), a: HealthAnswer
        switch VitalisLog(path: VitalisLog.path(on: runtime)).read() {
        case .none: return told([Self.noLog])
        case .shut: return told([Self.logShut])
        case .unreadable: return told([Self.logUnreadable])
        case .records(let r):
            // "When is my dentist appointment" may be a reminder here.
            if q.subject == .visits, !r.visits.contains(where: { $0.at >= now }), ListTalk.about(raw, (try? await runtime.store.openTasks()) ?? []) != nil { return nil }
            a = HealthAnswer.make(q, r, now: now, zone: runtime.options.timeZone)
        }
        // "And the night before" goes on with the question that named the thing.
        let asked = HealthAsk.parse(raw) == nil ? thread.recent(now: now, turn: runtime.turns).last?.question ?? raw : raw
        thread.note(.init(about: .life, question: asked, answer: Self.readOut, isHealth: true, at: now))
        return told([a.said] + (await besidesHealth(raw, now)), a.shown, health: true)
    }

    /// "Summarise my health, work and life": one sentence for each of the others, from the list here and from what Wellbeing was told. No model.
    private func besidesHealth(_ raw: String, _ now: Date) async -> [String] {
        let also = HealthAsk.alsoSums(raw)
        var out: [String] = []
        if also.work {
            let own = await runtime.daySummary(), next = own.today.first
            out.append("On your list, \(own.overdue.isEmpty ? "nothing is" : own.overdue.count == 1 ? "one thing is" : "\(own.overdue.count) things are") overdue"
                + (next.flatMap { t in t.due.map { ", and next is \(t.title), \(Voice.describe($0, now: now, timeZone: runtime.options.timeZone))." } } ?? ", and nothing more is due today."))
        }
        if also.life {
            let r = allowed ? try? await services?.recordsWellbeing() : nil
            let one = r?.memories.first { !["health", "fitness", "career", "work"].contains($0.domain) && !HealthCue.matches($0.text) && !Self.medical($0.text) }
            out.append(one.map { "For your life, you told Wellbeing: \"\($0.text.trimmingCharacters(in: CharacterSet(charactersIn: " .")))\"." } ?? "I have nothing on your life to add.")
        }
        return out
    }

    // MARK: Wellbeing

    private func life(_ slugs: [String], _ about: String, _ r: WellbeingRecords, _ raw: String) -> RoutedReply? {
        func quoted(_ l: [String]) -> String { l.map { "\"\($0.trimmingCharacters(in: CharacterSet(charactersIn: " .")))\"" }.joined(separator: ", and ") }
        /// By where it is kept and by its words: a memory about a medicine may have no part of life at all.
        let body: Set<String> = ["health", "fitness"]
        let kept = Set(r.memories.filter { body.contains($0.domain) }.map(\.text) + r.pages.filter { body.contains($0.slug) }.flatMap { [$0.text] + $0.text.components(separatedBy: "\n") })
        func isHealth(_ l: [String]) -> Bool { !body.isDisjoint(with: slugs) || l.contains { kept.contains($0) || HealthCue.matches($0) || Self.medical($0) } }
        let lines: [String], head: String
        if slugs.isEmpty, about.isEmpty {
            lines = r.pages.map { "\($0.title): \($0.text.replacingOccurrences(of: "\n", with: " "))" } + r.memories.map(\.text)
            guard !lines.isEmpty else { return told(["Wellbeing knows nothing about you yet."]) }
            let n = r.memories.count
            head = "Wellbeing knows \(n) thing\(n == 1 ? "" : "s") you told it" + (r.pages.isEmpty ? "." : ", and has your pages on \(WorkWords.some(r.pages.map { $0.title.lowercased() }, ", ")).")
                + (r.memories.isEmpty ? "" : " For example: \(quoted(r.memories.prefix(2).map(\.text))).")
            let touches = isHealth(r.memories.prefix(2).map(\.text)) || r.pages.contains { body.contains($0.slug) }
            thread.note(.init(about: .life, question: raw, answer: head, isHealth: touches, at: runtime.clock.now()))
            return told([head], lines, health: touches)
        }
        if slugs.isEmpty {
            let want = OwnerWords.stems(about).subtracting(OwnerWords.stems("where what when who which old name live lives know"))
            guard !want.isEmpty else { return nil }
            func hits(_ s: String) -> Int { OwnerWords.stems(s).intersection(want).count }
            // The page has whole paragraphs; only the lines about it count.
            let all = r.memories.map(\.text) + r.pages.flatMap { $0.text.components(separatedBy: "\n") }
            let most = all.map(hits).max() ?? 0
            lines = most == 0 ? [] : all.filter { hits($0) == most }
            guard !lines.isEmpty else {
                // Jarvis may know it by himself, from what he was asked to remember.
                return raw.range(of: "being", options: .caseInsensitive) == nil ? nil : told(["Wellbeing has nothing about that."])
            }
        } else {
            let domains = Set(slugs.map { ["finances": "finance", "aspirations": "goals", "current-challenges": "goals", "values": "identity"][$0] ?? $0 })
            let pages = r.pages.filter { slugs.contains($0.slug) }.flatMap { $0.text.components(separatedBy: "\n") }
            // "goals" and "identity" hold more than one page, so memories fill in only where the page is empty.
            lines = pages.isEmpty ? r.memories.filter { domains.contains($0.domain) }.map(\.text) : pages
            guard !lines.isEmpty else { return told(["Wellbeing has nothing yet on \(about). Say \"tell Wellbeing that\", and it will keep it."]) }
        }
        let some = lines.prefix(2).map { SpokenText.words($0) > 35 ? SpokenText.sentences($0).first ?? $0 : $0 }
        thread.note(.init(about: .life, question: raw, answer: some.joined(separator: " "), isHealth: isHealth(lines) || HealthCue.matches(raw), at: runtime.clock.now()))
        return told(["You told Wellbeing: \(quoted(Array(some)))."], lines.count > 2 || some != Array(lines.prefix(2)) ? lines : [], health: isHealth(lines) || HealthCue.matches(raw))
    }

    // MARK: Momentum

    private func work(_ ask: RecordAsk, _ r: MomentumRecords, _ raw: String) -> RoutedReply? {
        let now = runtime.clock.now(), zone = runtime.options.timeZone, words = WorkWords(m: MomentumDay(), now: now, zone: zone)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        func date(_ s: String) -> String {
            guard let n = words.days(s), let d = cal.date(byAdding: .day, value: n, to: now) else { return "" }
            if abs(n) < 7 { return n < -1 ? "\(-n) days ago" : n == -1 ? "yesterday" : words.dayName(n) }
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = cal.component(.year, from: d) == cal.component(.year, from: now) ? "d MMMM" : "d MMMM yyyy"; return f.string(from: d)
        }
        func goal(_ g: MomentumRecords.Goal) -> String {
            "\"\(g.title)\"" + (g.target.isEmpty ? "" : (words.days(g.target) ?? 0) < 0 ? ", which was due \(date(g.target))" : ", due \(date(g.target))") + ": \(g.done) done, \(g.open) to do" + (g.next.isEmpty ? "" : ", next is \(g.next)") + "."
        }
        func project(_ p: MomentumRecords.Project) -> String { "\(p.title), \(p.done) done and \(p.open) to do" }
        func habit(_ h: MomentumRecords.Habit) -> String { "\(h.title), \(h.done) of \(h.planned)" }
        func say(_ s: [String], _ more: [String] = []) -> RoutedReply {
            thread.note(.init(about: .day, question: raw, answer: s.joined(separator: " "), facts: (s + more).joined(separator: "\n"), at: now)); return told(s, more)
        }
        switch ask {
        case .goals:
            guard !r.goals.isEmpty else { return nil }
            // One that was just added comes first, or it would only be on the screen.
            let added = newGoals, goals = r.goals.filter { added.contains($0.title) } + r.goals.filter { !added.contains($0.title) }
            var s = goals.prefix(2).map(goal)
            if let idle = r.goals.filter({ ($0.idle_days ?? 0) >= 7 }).max(by: { $0.idle_days! < $1.idle_days! }) { s.append("Nothing moved on \"\(idle.title)\" for \(idle.idle_days!) days.") }
            return say(s, goals.count > 2 ? goals.map(goal) : [])
        case .projects:
            return r.projects.isEmpty ? say(["Momentum has no active project."]) : say(["You have \(r.projects.count) active project\(r.projects.count == 1 ? "" : "s"): \(WorkWords.some(r.projects.map(project)))."], r.projects.count > 3 ? r.projects.map(project) : [])
        case .habits:
            guard !r.habits.isEmpty else { return say(["Momentum is not tracking any habit of yours yet."]) }
            return say(["This week so far: \(WorkWords.some(r.habits.map(habit)))."], r.habits.map { "\($0.title), \($0.cadence): \($0.done) of \($0.planned) this week, \($0.last_done) of \($0.last_planned) last week" })
        case .slipped(let last):
            let l = last ? r.slipped_last : r.slipped, when = last ? "last week" : "this week"
            return l.isEmpty ? say(["Nothing slipped in Momentum \(when)."]) : say(["\(l.count) thing\(l.count == 1 ? "" : "s") slipped \(when): \(WorkWords.some(l))."], l.count > 3 ? l : [])
        case .someday: return r.someday.isEmpty ? say(["Your someday list in Momentum is empty."]) : say(["On your someday list: \(WorkWords.some(r.someday))."], r.someday.count > 3 ? r.someday : [])
        case .waiting: return say([r.waiting == 0 ? "Nothing waits for your answer in Momentum." : "\(r.waiting) suggestion\(r.waiting == 1 ? " waits" : "s wait") for your answer in Momentum."])
        case .about(let part):
            guard let t = r.about[part], !t.isEmpty else { return say(["Momentum has no note about your \(part) yet."]) }
            let short = SpokenText.isLong(t) ? SpokenText.lead(t) : t.replacingOccurrences(of: "\n", with: " ")
            return say(["You wrote in Momentum: \(short)"], SpokenText.isLong(t) ? [t] : [])
        case .planned(let day):
            if day == .week {
                let l = r.days.filter { !$0.blocks.isEmpty }
                return l.isEmpty ? nil : say(["You have blocks on \(l.count) day\(l.count == 1 ? "" : "s") this week. " + l.prefix(3).map { "\(words.dayName(words.days($0.date) ?? 0).capitalized): \(WorkWords.some($0.blocks.map(\.title), most: 2, ", "))." }.joined(separator: " ")], l.map { d in "\(d.date): " + d.blocks.map { "\($0.start) to \($0.end) \($0.title)" }.joined(separator: "; ") })
            }
            let today = cal.component(.weekday, from: now)
            let n = switch day { case .offset(let n): n; case .weekday(let w): (w - today + 7) % 7; default: 0 }
            // No block: the reminders of that day are the answer, as before.
            guard let d = r.days.first(where: { words.days($0.date) == n }), !d.blocks.isEmpty else { return nil }
            func clock(_ s: String) -> String { let p = s.split(separator: ":").compactMap { Int($0) }; guard p.count == 2 else { return s }; return "\((p[0] + 11) % 12 + 1)" + (p[1] == 0 ? "" : String(format: ":%02d", p[1])) + (p[0] < 12 ? " AM" : " PM") }
            func block(_ b: MomentumRecords.Block) -> String { "\(b.title) from \(clock(b.start)) to \(clock(b.end))" }
            if day == .now {
                let t = String(format: "%02d:%02d", cal.component(.hour, from: now), cal.component(.minute, from: now))
                if let b = d.blocks.first(where: { $0.start <= t && t < $0.end }) { return say(["Right now it is \(b.title), until \(clock(b.end))."]) }
                return say([d.blocks.first { $0.start > t }.map { "Nothing right now. Next is \(block($0))." } ?? "Nothing more is planned for today."])
            }
            let name = words.dayName(n)
            let own = "Reminders are not in this. Ask me what is due \(n < 2 ? name : "on " + name) for those."
            return say(["\(name.prefix(1).uppercased() + name.dropFirst()) you have \(WorkWords.some(d.blocks.map(block)))."], d.blocks.map(block) + [own])
        case .thing(let x):
            let want = OwnerWords.stems(x).subtracting(["goal", "project", "habit"])
            guard !want.isEmpty else { return nil }
            func fits(_ t: String) -> Bool { want.isSubset(of: OwnerWords.stems(t)) }
            let g = r.goals.filter { fits($0.title) }, p = r.projects.filter { fits($0.title) }, h = r.habits.filter { fits($0.title) }
            if let f = g.first { return say(["Your goal " + goal(f)] + (f.why.isEmpty || !raw.lowercased().contains("why") ? [] : ["You set it because: \(f.why)"]), g.dropFirst().map(goal) + p.map(project)) }
            if let f = p.first { return say(["Your project \(project(f))" + (f.goal.isEmpty ? "." : ", for your goal \"\(f.goal)\".")], p.dropFirst().map(project)) }
            if let f = h.first { return say(["\(f.title): \(f.done) of \(f.planned) this week, and \(f.last_done) of \(f.last_planned) last week."]) }
            return nil
        case .life, .talks: return nil
        }
    }
}
