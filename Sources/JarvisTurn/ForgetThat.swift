import Foundation
import JarvisCore
import JarvisScheduler

/// "Forget that" right after "remember that ..." or after the memories were read: the fact is read back and goes only with a yes, as with
/// "forget that my locker is 42". No model. Dates and evening answers have their own (`RitualDesk`), asked before this.
struct ForgetThat: UtteranceRouter {
    let runtime: Runtime
    static let words = Rx(#"^(?:(?:actually|no|oh|ok|okay|sorry|wait|hmm|please)[, ]+)*(?:forget|delete|remove) (?:that|it|that one|this|what i just (?:said|told you))(?: again)?(?:,? (?:please|actually))?$"#)

    func route(_ text: String) async -> RoutedReply? {
        guard Self.words.matches(SpokenForms.plain(text).text) else { return nil }
        // At most one other sentence in between. Whatever changed something since is what "that" means.
        for e in runtime.replyHistory().suffix(2).reversed() {
            guard runtime.clock.now().timeIntervalSince(e.at) < 600, !e.reply.privateInput else { return nil }
            guard let o = e.reply.outcomes.last(where: { ![.chat, .listed].contains($0.kind) }) else { continue }
            guard o.kind == .remembered else { return nil }
            // A note, an amount or a contact written down since has no outcome in its reply, and is what "that" means.
            if await LocalBackend.logRouter(of: runtime.routers)?.wrote(since: e.at) == true { return nil }
            guard let m = try? await runtime.store.memories().filter({ o.line.contains("\"\($0.text)\"") }).max(by: { $0.createdAt < $1.createdAt }) else { return nil }
            let r = await runtime.pipeline.askToForget(m.text, utterance: text)
            var x = RoutedReply(lines: r.lines, asksBack: r.outcomes.last?.kind == .askWhich); x.outcomes = r.outcomes; return x
        }
        return nil
    }
}
