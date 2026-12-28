import Foundation
import KitAdvice

/// The lines of one answer that were already handed to the user.
final class HandedOver: @unchecked Sendable {
    private let lock = NSLock(); private var _lines: [String] = []
    var lines: [String] { lock.withLock { _lines } }
    func add(_ s: String) { lock.withLock { _lines.append(s) } }
}

/// Takes the model's sentences for the day plan one by one. Each must be about the next item of the engine's order; the first that is not
/// ends the model's part, and code words the items that are left.
private final class DaySentences: @unchecked Sendable {
    private let lock = NSLock()
    private let items: [Insight], room: Int, release: @Sendable (String) async -> Bool
    private var _lines: [String] = [], _cids: [String] = []
    /// `room`: how many words longer than the code's wording the answer may get.
    init(items: [Insight], template: [String], room: Int, release: @escaping @Sendable (String) async -> Bool) {
        self.items = items; self.template = template; self.room = room; self.release = release
    }
    private let template: [String]
    var lines: [String] { lock.withLock { _lines } }
    var cids: [String] { lock.withLock { _cids } }

    func take(_ s: ReleasedSentence) async -> Bool {
        let cited = AnswerChecks.cited(s.text)
        guard !cited.isEmpty else { return true }       // not about an item: left out, as in the whole answer
        let said = lines
        guard said.count < items.count, DayPack.accepted(s, as: items[said.count]) else { return false }
        let plain = AdvisorService.plain(s.text)
        let longer = DaySpeech.wordCount(said + [plain]) - DaySpeech.wordCount(Array(template.prefix(said.count + 1)))
        guard longer <= room, await release(plain) else { return false }
        lock.withLock { _lines.append(plain); _cids += cited }
        return said.count + 1 < items.count             // the last item was said: the model may stop
    }
}

extension AdvisorService {
    /// Longest wait for the model's first word before code says the day itself.
    static let firstWordLimit = 8.0

    /// "What should I do today", sentence by sentence. nil when the model has no part in this answer or cannot stream.
    func streamedDay(_ q: AdviceQuestion, _ got: [Gathered], _ plan: DayPlan, _ release: @escaping @Sendable (String) async -> Bool) async -> AdviceAnswer? {
        let cons = consent.effective(), speech = self.speech, reports = got.map(\.report)
        guard model is StreamingChatModel, mayAsk(q.text), let n = DayPack.phraseable(plan.top, consent: cons) else { return nil }
        let down = reports.filter { $0.status == .down }.map(\.id), template = plan.top.enumerated().map { speech.sentence($0.element, place: $0.offset) }
        let question = speech.question(plan)

        func closing(_ items: Int, _ cited: [String], _ r: AdviceResult?, healthHeld: Bool) -> [DaySpeech.Line] {
            var out = down.filter { DaySpeech.engineSources.contains($0) || $0 == "vitalis" }.prefix(2).map { DaySpeech.Line(text: DaySpeech.downLine($0), category: "general") }
            out += reports.filter { $0.id == "rituals" }.flatMap(\.facts).filter { $0.kind == .personalDate }.prefix(1).map { DaySpeech.Line(text: $0.text, category: $0.category, isPrivate: true) }
            out += DaySpeech.ordersLine(plan)
            let sources = Set(plan.top.prefix(items).flatMap(\.components) + (plan.overload == nil ? [] : ["momentum"]) + (r?.pack?.items.filter { cited.contains($0.cid) }.map(\.source) ?? []))
            let used = DaySpeech.usedLine(Array(q.remindersNamed ? sources.subtracting(["momentum"]) : sources), healthHeld: healthHeld)
            if !used.isEmpty { out.append(.init(text: used, category: "general")) }
            if let question { out.append(.init(text: question, category: "general", isPrivate: plan.top.first?.privateTitle ?? false)) }
            return out
        }
        // How many items and whether the frame fits is settled before the first word, with the code's wording.
        var shown = plan.top.count, frame = plan.overload.map(speech.frame)
        func words() -> Int { DaySpeech.wordCount(([frame].compactMap { $0 } + template.prefix(shown) + closing(shown, [], nil, healthHeld: true)).map(\.text)) }
        if words() > AdviceTuning.maxWords, shown == AdviceTuning.maxItems { shown = 2 }
        if words() > AdviceTuning.maxWords { frame = nil }
        let items = Array(plan.top.prefix(min(n, shown)))

        var replacing: [String: JSON] = [:]
        func facts(_ id: String) -> [Fact] { reports.first { $0.id == id && $0.status == .ready }?.facts ?? [] }
        if !facts("momentum").isEmpty { replacing["momentum"] = DayPack.tasks(facts("momentum"), top: items, consent: cons, words: self.words, now: now()) }
        if !facts("crm_hub").isEmpty { replacing["crm_hub"] = DayPack.deadlines(facts("crm_hub"), top: items, words: self.words, now: now()) }

        // The frame is the code's own sentence and needs no model.
        let framed = if let frame { await release(SpokenTextScrub.scrub(frame.text)) } else { false }
        let day = DaySentences(items: items, template: template.map(\.text), room: AdviceTuning.maxWords - words(), release: release)
        var r = await coordinator(got, replacing: replacing, timeout: min(dayModelTimeout, Self.firstWordLimit), note: ModelNote.day(items.count), question: q.text, wordingOnly: true)
            .advise(AdviceRequest(text: q.text, domains: ["planning"], voice: q.voice, history: q.history.map { ($0.role, $0.content) }, turnID: q.turnID, release: { await day.take($0) }))
        let said = day.lines
        if r.streamed?.end == .blocked, !said.isEmpty { return blocked((framed ? [SpokenTextScrub.scrub(frame!.text)] : []) + said, r) }

        // A turn that may not be streamed comes back whole and is judged whole.
        var own = said
        if said.isEmpty, r.streamed == nil, let p = DayPack.accepted(r, items: items), DaySpeech.wordCount(p) - DaySpeech.wordCount(template.prefix(items.count).map(\.text)) <= AdviceTuning.maxWords - words() { own = p }
        let usedModel = !own.isEmpty, whole = own.count > said.count
        if !said.isEmpty { r.cited = day.cids; r.kind = "answer" }
        let withheld = heldBack(r, reports, cons), done = whole ? items.count : own.count
        var lines = [frame].compactMap { $0 } + own.map { DaySpeech.Line(text: $0, category: "startup") } + template[done...].prefix(max(0, shown - done))
        lines += closing(shown, usedModel ? r.cited : [], r, healthHeld: withheld.contains { $0.category == "health" })
        openSession(plan, shown: Array(plan.top.prefix(shown)), question: question)
        let extra = details(Array(plan.top.prefix(shown)), speech)
        var a = finish(lines, kind: usedModel ? .model : .rulesOnly, consent: cons, uses: used(plan, r, withheld, usedModel: usedModel, spoken: shown), modelCalls: r.modelCalls,
                       flags: r.flags.filter { $0 != "stopped" } + (usedModel ? [] : ["code_wording"]), citations: usedModel ? citations(r) : [], extra: extra, usedLine: ownerView(r, plan, reports, withheld))
        let count = (framed ? 1 : 0) + said.count
        guard count > 0 else { return a }
        let left = a.spoken.dropFirst(count)
        a.streamed = .init(count: count, rest: q.voice ? left.joined(separator: " ") : (left + extra.filter { !$0.isEmpty }).map { "\n" + $0 }.joined())
        return a
    }
}
