import Foundation
import JarvisBrain
import JarvisCore
import JarvisGuard
import JarvisLifelog
import JarvisScheduler
import JarvisServices
import JarvisSuite

/// What the user's own records say that may bear on a question for advice. An answer names what it rests on, or says that there is nothing.
/// `facts` may be read by the model on a private host. What stands in the health log of Vitalis never is: code words it, and it is added to the answer.
struct Grounds: Sendable {
    var facts: [String] = []
    /// From Vitalis, for the user alone.
    var body: [String] = []
    /// Sources that could not be used, and why.
    var blocked: [String] = []

    static let nothing = "I have nothing on record about that."
    static let unseen = "I find nothing about that in the records I can reach."
    /// What is said when no record bears on the question. True to what could be read.
    var none: String { !body.isEmpty ? Self.onlyBody : blocked.isEmpty ? Self.nothing : Self.unseen }
    static func isNone(_ s: String) -> Bool { [nothing, unseen, onlyBody].contains(where: s.hasPrefix) }
    /// It asks for something, so a friendly remark is no answer to it.
    static func isAsked(_ q: String) -> Bool { asks.firstMatch(in: q, range: NSRange(q.startIndex..., in: q)) != nil }
    private static let asks = try! NSRegularExpression(pattern: #"\?|^\W*(?:how|what|should|shall|can|could|why|when|where|who|which|is|are|am|do|does|did|would|will|help|advise|tell me)\b|\b(?:should i|what to do|i (?:want|need|would like|'d like) to|my advice)\b"#, options: [.caseInsensitive])
    static let onlyBody = "Besides your health log I have nothing on record about that."
    static let whatHappened = "What would you like to be different?"
    static let step = "The step is missing. Write all of it again: the fact, and then in a sentence of its own what to do today because of it. No question."
    static let doctor = "If it lasts or gets worse, see a doctor."
    static let again = "That names nothing from <known>, or it holds a name that is not there. Write it again: the fact from <known> that it rests on, by its name, and one step for today that is tied to it. When no line of <known> bears on it: NOTHING: and one short question."

    /// Whether the words rest on one of the facts: two words of the same line are in them.
    func isNamed(in answer: String) -> Bool { let a = OwnerWords.stems(answer); return facts.contains { OwnerWords.stems($0).intersection(a).count >= 2 } }
    /// A name in the middle of a sentence that stands nowhere in the source.
    static func invents(_ answer: String, source: String) -> Bool {
        let known = source.lowercased(), text = NSRange(answer.startIndex..., in: answer)
        return inside.matches(in: answer, range: text).contains { m in Range(m.range(at: 1), in: answer).map { !known.contains(answer[$0].lowercased()) && !plain.contains(answer[$0].lowercased()) } ?? false }
    }
    private static let inside = try! NSRegularExpression(pattern: #"(?<=[a-z,] )(\p{Lu}\p{Ll}{2,})"#)
    private static let plain: Set<String> = ["momentum", "wellbeing", "vitalis", "jarvis", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "english", "hindi"]
}

extension ServicesRouter {
    /// Gathers from every source that is open. Only for a model on a private host with the consent for all of it (`talksPrivately`).
    /// The switches, consents and `mayRead` hold as everywhere; whatever they shut is named.
    func grounds(_ question: String, health isHealth: Bool) async -> Grounds {
        var g = Grounds()
        guard talksPrivately() else { return g }
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return g }
        let now = runtime.clock.now(), zone = runtime.options.timeZone, want = OwnerWords.stems(question)
        func fits(_ s: String) -> Bool { !MemoryPolicy.looksSecret(s) && !MemoryPolicy.readsAsOrder(s) && !CrisisCue.matches(s) }
        /// The lines with words of the question first; the model judges the others.
        func add(_ name: String, _ all: [String], most: Int, limit: Int = 160) {
            let ranked = all.filter(fits).enumerated().sorted { a, b in
                let x = OwnerWords.stems(a.element).intersection(want).count, y = OwnerWords.stems(b.element).intersection(want).count
                return x == y ? a.offset < b.offset : x > y
            }
            g.facts += ranked.prefix(most).map { "\(name): \(BrainPrompt.clean($0.element, limit: limit))" }
        }
        func may(_ s: String) -> Bool { runtime.mayRead?(s) ?? false }
        // What is about the body goes along only while Wellbeing may be asked about it, and in an answer that may be read out or is about health,
        // where the same switch keeps it on the screen.
        let open = coachesHealth && (isHealth || switches().speaksHealth)
        /// A goal like "run a half marathon" counts as health by its words. It follows the rule for what Wellbeing knows about the body.
        func mayGoal(_ s: String) -> Bool { may(s) || open && TurnWiring.safety(on: runtime)?.keepsFromModel != true && (HealthCue.matches(s) || Self.medical(s)) }

        if switches().siblingsEnabled, allowed, let services {
            async let life = Self.within(3) { try await services.recordsWellbeing() }
            async let day = Self.within(3) { try await services.dayMomentum() }
            async let kept = Self.within(3) { try await services.recordsMomentum() }
            if let r = await life {
                // The words count as well: a line about a medicine may have no part of life.
                let body: Set<String> = ["health", "fitness"]
                func isOpen(_ s: String, _ part: String) -> Bool { open || !body.contains(part) && !HealthCue.matches(s) && !Self.medical(s) && !HealthClauses.matches(s) && HealthClauses.split(s) == nil }
                add("Told to Wellbeing", r.memories.filter { isOpen($0.text, $0.domain) }.map(\.text), most: 14)
                add("My own pages in Wellbeing", r.pages.flatMap { p in p.text.components(separatedBy: "\n").filter { isOpen($0, p.slug) }.map { "\(p.title): \($0)" } }, most: 8)
                add("Talked about with Wellbeing before", r.talks.filter { isOpen($0, "") }, most: 4, limit: 80)
            } else if await isAway(.wellbeing) { g.blocked.append("Wellbeing is not running") }
            if let m = await day {
                let words = WorkWords(m: m, now: now, zone: zone), r = await kept
                if let r, !r.goals.isEmpty { add("Goal in Momentum", r.goals.filter { mayGoal($0.title) }.map { $0.title + ($0.why.isEmpty || !may($0.why) ? "" : ", because \($0.why)") + (words.when($0.target).isEmpty ? "" : ", " + words.when($0.target)) }, most: 6) } else { add("Goal in Momentum", m.goals.filter(mayGoal), most: 6) }
                add("Open work task", (m.allOpen.isEmpty ? m.items.map(\.title) : m.allOpen.map(words.line)).filter(may), most: 10)
                add("Habit this week", (r?.habits ?? []).filter { mayGoal($0.title) }.map { "\($0.title), \($0.done) of \($0.planned) times" }, most: 5)
                add("Put off this week", (r?.slipped ?? []).filter(may), most: 4)
            } else if await isAway(.momentum) { g.blocked.append("Momentum is not running") }
        } else if services != nil { g.blocked.append("the link to Momentum and Wellbeing is switched off") }
        let tasks = ((try? await runtime.store.openTasks()) ?? []).sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        add("Reminder", tasks.filter { may($0.title) }.map { t in t.title + (t.due.map { ($0 < now ? ", overdue since " : ", ") + Voice.describe($0, now: now, timeZone: zone) } ?? "") }, most: 8)

        // What Jarvis keeps himself, line by line under the rule for everything a model reads. Notes and people only when they share a word with the question.
        add("Remembered", ((try? await runtime.store.memories()) ?? []).map(\.text).filter(may), most: 8)
        if let log = TurnWiring.brain(on: runtime)?.log {
            add("Note", await log.notes(with: question).filter(may), most: 5, limit: 200)
            add("From my log", await log.everything(about: question).filter(may), most: 6, limit: 200)
        }
        if switches().lifelog, let life = TurnWiring.lifelog(on: runtime)?.log {
            let rules = ((await Self.within(2) { try await life.rules() }) ?? []).filter { $0["status"].string == "active" && !LogWords.isHealth($0) }.compactMap { $0["text"].string }
            add("My own habit", rules.filter(may), most: 6)
            // Nothing of sleep, mood or the body: that part of the life log is for code.
            let words = LogWords(zone: zone, now: now), done = ((await Self.within(2) { try await life.entries(days: 14) }) ?? []).filter { $0.isLive && $0.isGeneral && !$0.isHealth && !LifelogDesk.isBody($0.json) }
            add("Logged", done.map(words.entry).filter(may), most: 8)
        }

        let asks = Self.bodyAsks.filter { $0.0.firstMatch(in: question, range: NSRange(question.startIndex..., in: question)) != nil }.map(\.1)
        guard !asks.isEmpty, Self.isOwn(question) else { return g }
        guard switches().siblingsEnabled else { g.blocked.append("the link to Vitalis is switched off"); return g }
        switch VitalisLog(path: VitalisLog.path(on: runtime)).read() {
        case .records(let r):
            for a in asks { if let q = HealthAsk.parse(a) { let x = HealthAnswer.make(q, r, now: now, zone: zone); if x.said.contains(where: \.isNumber) { g.body.append(x.said) } } }
        case .shut: g.blocked.append("Vitalis does not let me look into your health log")
        case .unreadable: g.blocked.append("your health log in Vitalis cannot be read just now")
        case .none: break
        }
        return g
    }
    private func isAway(_ k: ServiceKind) async -> Bool { guard let services else { return false }; return await Self.within(2) { try await services.health(k) } == nil }
    /// Which questions to the health log bear on the sentence. They are the ones the user could ask, answered by the same code.
    private static let bodyAsks: [(NSRegularExpression, String)] = [
        (#"\b(?:sleep\w*|slept|tired|exhaust\w*|energy|drained|fatigue\w*|insomnia|focus|concentrat\w*|overwhelm\w*|burn\w* ?out)\b"#, "how much did I sleep this week"),
        (#"\b(?:headaches?|migraines?)\b"#, "how often did I have a headache this week"),
        (#"\b(?:exercis\w*|fit(?:ter|ness)?|run(?:ning)?|marathon|gym|weight|workouts?)\b"#, "how much did I exercise this week"),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: [.caseInsensitive]), $0.1) }
}
