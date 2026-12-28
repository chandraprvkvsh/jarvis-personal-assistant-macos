import Foundation
import JarvisCore
import JarvisAdvisor
import JarvisGuard
import JarvisScheduler
import KitAdvice
import KitProactive
import KitRituals

/// Builds the day's digest from Jarvis' own stores. All words come from code; no model.
struct DigestComposer {
    let runtime: Runtime
    let pipeline: @Sendable () async -> [String]
    static let privateTitle = "a private reminder"

    /// A title about health or a person close to the user is not read out unasked. Crisis wording goes through as it is: the kit then
    /// replaces the whole digest by the card.
    static func title(_ t: String, speakPrivate: Bool) -> String {
        if speakPrivate || TextGuard.crisisHit([t]) != nil { return t }
        return Sensitivity.category(of: t, default: "general") == "general" ? t : privateTitle
    }

    func build(now: Date, rituals: [RitualPrompt], carryOver: String?, speakPrivate: Bool) async throws -> KitProactive.Digest {
        let tz = runtime.options.timeZone
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let start = cal.startOfDay(for: now), yesterday = cal.date(byAdding: .day, value: -1, to: start) ?? start
        let all = try await runtime.store.allTasks(), open = all.filter { $0.status == .open }
        // What waits: first what is past its time, then what has no time. What is still to come today is listed with its time.
        let waiting = open.filter { ($0.due ?? .distantPast) <= now }.sorted {
            ($0.due == nil ? 1 : 0, -$0.priority, -$0.slipCount, $0.due ?? $0.createdAt) < ($1.due == nil ? 1 : 0, -$1.priority, -$1.slipCount, $1.due ?? $1.createdAt)
        }
        var s = DigestSources(tz: tz)
        s.tasks = waiting.enumerated().map { i, t in .object([("title", .string(Self.title(t.title, speakPrivate: speakPrivate))), ("priority", .int(i))]) }
        s.reminders = open.compactMap { t in
            guard let d = t.due, d > now else { return nil }
            return .object([("title", .string(Self.title(t.title, speakPrivate: speakPrivate))), ("due_utc", .double(d.timeIntervalSince1970))])
        }
        s.rituals = rituals.enumerated().map { i, p in RitualItem(text: p.text, priority: i, category: p.category, id: p.id) }
        s.finishedYesterday = all.filter { t in t.status == .done && (t.completedAt.map { $0 >= yesterday && $0 < start } ?? false) }.count
        s.carryOver = carryOver
        s.pipeline = await pipeline().filter { $0.hasPrefix("Pipeline: ") }.map { String($0.dropFirst("Pipeline: ".count)) }
        s.speakPrivate = speakPrivate
        return DigestBuilder.build(now: now.timeIntervalSince1970, s)
    }

    /// The lines of a digest. A crisis card is given whole; spoken unasked, its numbers are said digit by digit.
    static func lines(_ d: KitProactive.Digest, unasked: Bool) -> [String] {
        guard d.guardKind == "crisis" else { return [d.text] }
        return cardLines(unasked: unasked)
    }
    static func cardLines(unasked: Bool) -> [String] {
        let c = AdviceCrisis.card(region: AdviceCrisis.unsetRegion)
        return unasked ? CrisisSpeech.sentences(body: c.body, lines: c.lines) : SafetyRouter.cardLines(region: AdviceCrisis.unsetRegion)
    }
}
