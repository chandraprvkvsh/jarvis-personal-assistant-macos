import Foundation
import JarvisCore
import JarvisPlan
import JarvisScheduler
import JarvisSuite

/// "I drank the water" when "Drink water" is on the list: the reminder is done, and the sentence still goes to Vitalis like any other of its
/// kind. Asked before the health step, which would keep it from the list. Rules only: what was done, and to what, must both be in exactly one
/// open title that is about doing just that, due by the end of today, and never soon after a crisis card. One word more ("too much",
/// "almost", "and feel sick") and the health step has it alone.
struct HealthReminder: UtteranceRouter {
    let runtime: Runtime, door: PlanDoor
    private static let report = Rx(#"^(?:(?:ok|okay|yes|yeah|jarvis|hey)[, ]+)*(?:i(?:'ve| have)? )?(?:(?:just|already|finally|now) )*([a-z]+) (?:(?:my|the|some) )?(.+?)(?: (?:just now|now|today|already))?$"#)
    private static let past = ["took": "take", "had": "have", "drank": "drink", "drunk": "drink", "ate": "eat", "eaten": "eat", "went": "go", "ran": "run", "slept": "sleep"]

    private static let unsure = Rx(#"\?|\b(?:not|no|never|none|nahi|nahin|mat|almost|nearly|half|all|every|both|extra|more|\d+|if|when|supposed|should|instead)\b|n'?t\b"#)

    func route(_ text: String) async -> RoutedReply? {
        guard HealthClauses.matches(text), !Self.unsure.matches(text.replacingOccurrences(of: "\u{2019}", with: "'")), let g = Self.report.groups(SpokenForms.plain(text).text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")), let verb = g[1], let what = g[2],
              Self.past[verb] != nil || verb.hasSuffix("ed") else { return nil }
        guard TurnWiring.safety(on: runtime)?.keepsFromModel != true else { return nil }
        let state = await door.state()
        guard !state.killSwitch, TurnChannel.current == .typed || state.locked != true else { return nil }
        func words(_ s: String) -> Set<String> { Set(OwnerWords.stems(s)) }
        let done = words(Self.past[verb] ?? verb), object = words(what)
        // "Have" carries nothing: then the thing alone must name it.
        guard !object.isEmpty, !done.isEmpty || verb == "had" else { return nil }
        let hits = ((try? await runtime.store.openTasks()) ?? []).filter { done.union(object).isSubset(of: words($0.title)) && isAboutThis($0.title, done, object) }
        guard hits.count == 1, isDueByTonight(hits[0]) else { return nil }
        let r = await runtime.pipeline.run(.complete(hits[0].id), words: text)
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        var x = RoutedReply(lines: r.lines, privateInput: true); x.outcomes = r.outcomes
        if let suite = runtime.routers.lazy.compactMap({ $0 as? SuiteRouter }).first, suite.healthRouting, let part = HealthClauses.split(text) { x.outcomes += await suite.propose(part.health).lines.map { Outcome(kind: .chat, line: $0) } }
        return x
    }

    /// "I had lunch" is not "Book lunch with Priya", and "I took my medicine" is not "Ask the doctor when to take my medicine".
    private func isAboutThis(_ title: String, _ done: Set<String>, _ object: Set<String>) -> Bool {
        if done.isEmpty { return OwnerWords.stems(title).subtracting(object).isSubset(of: OwnerWords.stems("take drink eat")) }
        let first = title.split { !($0.isLetter || $0.isNumber) }.lazy.map { OwnerWords.stems(String($0)) }.first { !$0.isEmpty }
        return first?.isSubset(of: done.union(object)) == true
    }
    /// Told twice, the second report would tick off tomorrow's dose. "Every 2 hours" counts from now, so there it does no harm.
    private func isDueByTonight(_ t: TaskItem) -> Bool {
        guard let due = t.due else { return true }
        if case .every? = t.recurrence { return true }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = runtime.options.timeZone
        let now = runtime.clock.now()
        return due <= now || cal.isDate(due, inSameDayAs: now)
    }
}
