import Foundation
import JarvisCore
import JarvisScheduler

struct RecallDesk: UtteranceRouter {
    let runtime: Runtime
    private static let lead = Rx(#"^(?:(?:hey|ok|okay|so|and|jarvis|please|(?:can|could) you|(?:do you )?(?:know|remember|recall)|tell me|remind me)[, ]+)+(?=(?:where|when|who|what|which)\b)"#)
    /// All of it.
    private static let me = Rx(#"^(?:what|which things) (?:do you|did you|have you|all do you) (?:know|remember(?:ed)?|have|got|store[d]?|recall)(?: (?:about|on|of) (?:me|myself))?(?: so far| now)?$|^what (?:have i|did i) (?:told|tell|ask(?:ed)?) you (?:to remember|about me|about myself)(?: so far)?$|^(?:show|read|list|tell)(?: me)? (?:(?:all|everything) (?:you (?:know|remember)(?: about me)?)|(?:my|your|all|the) (?:memories|memory|remembered facts))$|^what(?:'s| is) in your memory$"#)
    private static let about = Rx(#"^(?:what (?:do|did|have|can) (?:you|i) (?:know|remember(?:ed)?|recall|tell you|told you|say|said|ask you to remember|asked you to remember|note|noted|decide|decided|jot down|jotted down|write down|wrote down|written down)(?: to remember)? (?:about|on|of|regarding) (.+)|(?:do|did) (?:you|i) (?:remember|recall|know|tell you)(?: anything| something)? (?:about )?(.+)|what about (.+) (?:did i tell you|do you remember))$"#)
    private static let noted = Rx(#"^what (?:do|did|have|can) (?:you|i) (?:note|decide|jot|write|wrote|written)"#)
    private static let said = Rx(#"\b(?:say|said|told|note|noted|decide|decided|jot|jotted|write|wrote|written)\b"#)
    private static let thing = Rx(#"^(?:where|when|who|what|which \w+)(?:'s|'re| is| are| was| were| did| do| does| have| has) (?!you\b|we\b|they\b)(.+)$"#)
    /// "Tell me where my bag is."
    private static let told = Rx(#"^(?:where|when|who|what) (.+?) (?:is|are|was|were)$"#)
    private static let whereMine = Rx(#"^where\b.*\bmy\b"#)
    private static let empty: Set<String> = ["you", "your", "where", "what", "when", "who", "which", "put", "kept", "keep", "leave", "left", "tell", "told", "know", "remember", "rememb", "again", "now", "today", "our", "we", "us", "does", "do", "am", "be", "from", "s", "currently", "right"]

    func route(_ raw: String) async -> RoutedReply? {
        guard raw.count <= 200, TurnWiring.rituals(on: runtime)?.isWaiting != true else { return nil }
        let t = Self.lead.removing(from: SpokenForms.plain(raw).text)
        // "How many days away is that?", right after a date was read out: counted here. The model put the date of a birthday into a web search.
        if Meant.asksHowFar(raw), let l = runtime.replyHistory().last, runtime.clock.now().timeIntervalSince(l.at) <= 300, let line = await howFar(l.reply.lines.joined(separator: " ")) { return RoutedReply(lines: [line], privateInput: l.reply.privateInput) }
        if Self.me.matches(t) { return shown(raw, [await runtime.pipeline.everythingRemembered()]) }
        let asked = Self.about.groups(t).flatMap { g in g.dropFirst().compactMap { $0 }.first }
        guard let words = asked ?? Self.thing.groups(t)?[1] ?? Self.told.groups(t)?[1] else { return nil }
        let want = Set(TaskMatcher.tokens(words)).subtracting(Self.empty)
        // "And what's after that" points at what was just said, and names nothing that could be remembered.
        guard !want.subtracting(["after", "before", "next", "then", "later", "that", "this", "it", "those", "them"]).isEmpty, let all = try? await runtime.store.memories() else { return nil }
        let told = all.map(\.text).filter { want.isSubset(of: TaskMatcher.tokens($0)) }
        var wrote: [String] = []
        // "What did I say about it": notes, decisions and what was said on a call are the user's words too.
        if asked != nil || Self.whereMine.matches(t), let log = LocalBackend.logRouter(of: runtime.routers) { wrote = await log.written(holding: want) }
        // A reminder or a contact by that name has more to say than one remembered line.
        let elsewhere = ((try? await runtime.store.openTasks()) ?? []).contains { want.isSubset(of: TaskMatcher.tokens($0.title)) }
        var hits = wrote + told
        var passed = elsewhere
        if !passed { passed = await known(want) }
        if passed, asked == nil || !Self.said.matches(t) { return nil }
        // A question that was passed on before reads out no private fact.
        if passed || Self.noted.matches(t) { hits = wrote + told.filter { !LocalBackend.holdsPrivate($0) } }
        if passed, hits.isEmpty { return nil }
        guard !hits.isEmpty else {
            // Nobody else may read the question, so nobody else can answer it.
            // They may have told Wellbeing.
            if let r = await TurnWiring.services(on: runtime)?.stored(raw) { return r }
            guard runtime.mayRead?(raw) != true, asked != nil || Self.whereMine.matches(t) else { return nil }
            return shown(raw, [asked != nil ? "I remember nothing about that." : "You have not told me. Say \"remember that it is in the car\", or wherever it is, and I will know."])
        }
        return shown(raw, ["You told me: " + hits.suffix(3).map { "\"\($0)\"" }.joined(separator: "; ") + "."] )
    }
    private func howFar(_ said: String) async -> String? {
        let now = runtime.clock.now(), zone = runtime.options.timeZone
        if let x = Meant.daysTo(theDateIn: said, now: now, zone: zone) { return x }
        guard let t = await runtime.justPointed(), let due = t.due else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let n = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: due)).day ?? 0
        return "\"\(t.title)\" " + (n == 0 ? "is due today." : n == 1 ? "is due tomorrow." : n > 0 ? "is \(n) days away." : "was due \(-n) day\(n == -1 ? "" : "s") ago.")
    }
    private func known(_ want: Set<String>) async -> Bool {
        guard let log = LocalBackend.logRouter(of: runtime.routers) else { return false }
        return await log.contacts().contains { !want.isDisjoint(with: TaskMatcher.tokens($0.name)) }
    }
    private func shown(_ raw: String, _ lines: [String]) -> RoutedReply {
        RoutedReply(lines: lines, privateInput: !(runtime.mayRead?(raw) ?? false) || lines.contains { !(runtime.mayRead?($0) ?? false) })
    }
}
