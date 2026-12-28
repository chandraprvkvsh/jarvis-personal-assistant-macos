import Foundation
import JarvisCore
import KitIPC
import enum KitCore.SuiteApp

/// Answers a health question besides Vitalis (Project Wellbeing). Asked only for a sentence that is about health as a whole.
public protocol HealthCoach: Sendable {
    func wants(_ text: String) async -> Bool
    /// `handOver` gives the words to Vitalis. `ready`: Vitalis runs, so that takes no time; otherwise it has to be opened first.
    func answer(_ text: String, ready: Bool, handOver: @escaping @Sendable () async -> RoutedReply) async -> RoutedReply
    /// The part that is not health only tells what happened: the whole sentence gets one answer.
    func wantsAll(_ text: String, rest: String) async -> Bool
    /// A short answer to the health part of a sentence that asks for something else as well. nil: none.
    func word(_ text: String) async -> String?
}
/// The tasks another app keeps (Momentum), for the briefing, the week and the weekly review.
public struct OtherWork: Equatable, Sendable {
    /// `days` from today until it is due, nil without a date.
    public struct Task: Equatable, Sendable { public let line: String, days: Int?; public init(line: String, days: Int?) { self.line = line; self.days = days } }
    /// Finished in the last seven days. nil: the app does not say.
    public var done: Int?, doneTitles: [String], open: Int, overdue: Int, tasks: [Task]
    /// Why nothing of it is in the answer.
    public var note: String?
    public init(done: Int? = nil, doneTitles: [String] = [], open: Int = 0, overdue: Int = 0, tasks: [Task] = [], note: String? = nil) {
        self.done = done; self.doneTitles = doneTitles; self.open = open; self.overdue = overdue; self.tasks = tasks; self.note = note
    }
    func due(within days: Int) -> [String] { tasks.filter { $0.days.map { $0 <= days } ?? false }.map(\.line) }
    static func some(_ l: [String]) -> String { l.prefix(3).joined(separator: "; ") + (l.count > 3 ? "; and \(l.count - 3) more" : "") }
}
public extension HealthCoach {
    func wantsAll(_ text: String, rest: String) async -> Bool { false }
    func word(_ text: String) async -> String? { nil }
}

/// Runs before the model. Order: crisis wording, health sentences, suite questions. Anything it answers never reaches the model,
/// the reminder store or the reply history.
public final class SuiteRouter: UtteranceRouter, @unchecked Sendable {
    public static let handedOver = "Passed to Vitalis. It waits for your OK there. I do not keep health notes."
    public static let unreachable = "That sounds like health, so it belongs in Vitalis, and I could not reach it. Open Vitalis and say it there. I do not keep health notes."
    public static let cannotLook = "That is a question about your health log, and I cannot look into it here. I passed nothing on."
    public static let linksOff = "That sounds like health, and the link to Vitalis is switched off, so I have left it alone. I do not keep health notes."

    // For the health part of a sentence that said something else as well.
    public static let partHanded = "One part is waiting in Vitalis for your OK."
    public static let partUnreachable = "One part belongs in Vitalis, and I could not reach it. Open Vitalis and say that part there."
    public static let partLinksOff = "One part belongs in Vitalis, and the link to it is switched off, so I left that part alone."
    /// Behind the hand-over of a sentence that also asked for a reminder: what health words touch is not stored here, and that must not pass in silence.
    public static let noReminder = "I set no reminder. If you wanted one, say it in other words."
    private static let wantsReminder = HealthCue.rx(#"\b(?:remind (?:me|us)|reminder|alarm|timer|wake (?:me|us)|nudge me|yaad dil\w*)\b"#)
    public static let partLeft = "I did nothing with the rest of the sentence. Say it again on its own."

    public let access: SiblingAccess
    let switches: @Sendable () -> SuiteSwitches
    let upcoming: @Sendable (Int) async -> [String]
    let overdue: @Sendable () async -> Int
    let showDay: @Sendable () async -> Void
    let now: @Sendable () -> Date
    let region: @Sendable () -> String
    let ahead: [UtteranceRouter]
    public let extra: [UtteranceRouter]
    let reviewFacts: @Sendable (OtherWork?) async -> [String]
    /// nil: no such app, or it may not be asked now. Set by the turn wiring.
    public var otherWork: @Sendable () async -> OtherWork? = { nil }
    let briefFacts: @Sendable () async -> [String]

    /// The sentence is about the user's list and only the name of a reminder sounds like health: it is not handed over. Set by the turn wiring.
    public var isListTalk: @Sendable (String) async -> Bool = { _ in false }
    /// nil: health goes to Vitalis alone.
    public var coach: (any HealthCoach)?

    /// `region`: whose helplines the crisis text names (`SuiteWiring.helplineRegion`). Asked for every such sentence.
    public init(ahead: [UtteranceRouter] = [], access: SiblingAccess, switches: @escaping @Sendable () -> SuiteSwitches = { SuiteSwitches() },
                upcoming: @escaping @Sendable (Int) async -> [String] = { _ in [] }, overdue: @escaping @Sendable () async -> Int = { 0 }, showDay: @escaping @Sendable () async -> Void = {},
                now: @escaping @Sendable () -> Date = { Date() }, extra: [UtteranceRouter] = [],
                reviewFacts: @escaping @Sendable (OtherWork?) async -> [String] = { _ in [] }, briefFacts: @escaping @Sendable () async -> [String] = { [] },
                region: @escaping @Sendable () -> String = { "OTHER" }) {
        self.reviewFacts = reviewFacts; self.briefFacts = briefFacts; self.region = region
        self.ahead = ahead; self.access = access; self.switches = switches; self.upcoming = upcoming; self.overdue = overdue; self.showDay = showDay; self.now = now; self.extra = extra
    }

    public func route(_ text: String) async -> RoutedReply? {
        if CrisisCue.matches(text) { return RoutedReply(lines: CrisisCue.lines(region: region()), privateInput: true) }
        if Self.asksIfUp(text) { return RoutedReply(lines: [access.isRunning(.vitalis) ? "Vitalis is running." : "Vitalis is not running."]) }
        for r in ahead { if let x = await r.route(text) { return x } }
        let sw = switches()
        if sw.healthRouting, let part = HealthClauses.split(text), !(await isListTalk(text)) {
            // A question about the log tells nothing new. Whoever could look it up came before this and may not, or is not there.
            if part.rest == nil, HealthAsk.parse(text) != nil { return RoutedReply(lines: [sw.siblingsEnabled ? Self.cannotLook : Self.linksOff], privateInput: true) }
            return await handOver(part, of: text, switches: sw)
        }
        for r in extra { if let x = await r.route(text) { return x } }
        if let q = Self.question(text) { return await answer(q, switches: sw) }
        return nil
    }

    // MARK: health
    private func handOver(_ part: HealthClauses.Split, of text: String, switches sw: SuiteSwitches) async -> RoutedReply {
        if part.rest == nil, sw.siblingsEnabled, let coach, await coach.wants(part.health) {
            return await coach.answer(part.health, ready: access.isRunning(.vitalis)) { await self.handOverToVitalis(part.health, switches: sw) }
        }
        if let rest = part.rest, sw.siblingsEnabled, let coach, await coach.wantsAll(text, rest: rest) {
            return await coach.answer(text, ready: access.isRunning(.vitalis)) { await self.handOverToVitalis(part.health, switches: sw) }
        }
        var r = await handOverToVitalis(part.health, switches: sw)
        guard let rest = part.rest else {
            let t = CueText.normalise(part.health)
            if [Self.handedOver, Self.unreachable, Self.linksOff].contains(r.lines.first), Self.wantsReminder.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil { r.lines.append(Self.noReminder) }
            return r
        }
        switch r.lines.first {
        // How much waits there is no part of an answer to the rest of the sentence.
        case Self.handedOver: r.lines = [Self.partHanded]
        case Self.unreachable: r.lines = [Self.partUnreachable]
        case Self.linksOff: r.lines = [Self.partLinksOff]
        default: r.lines.append(Self.partLeft); return r      // Vitalis answered with its safety text: nothing else counts now
        }
        if sw.siblingsEnabled, let word = await coach?.word(part.health) { r.lines.insert(word, at: 0); r.modelWritten = true }
        r.rest = rest
        return r
    }
    /// The words Vitalis got last, for "is that normal?" right behind them. In memory, for five minutes, and for the health step alone.
    private let lock = NSLock()
    private var _handed: (words: String, at: Date)?
    public func justHanded(now: Date) -> String? { lock.withLock { _handed.flatMap { now.timeIntervalSince($0.at) <= 300 ? $0.words : nil } } }
    func handOverToVitalis(_ text: String, switches sw: SuiteSwitches) async -> RoutedReply {
        lock.withLock { _handed = nil }
        guard sw.siblingsEnabled else { return RoutedReply(lines: [Self.linksOff], privateInput: true) }
        let words = UserUtterance(verbatim: text)
        let rid = UUID().uuidString
        if !access.isRunning(.vitalis) {
            guard await access.launch(.vitalis) else { return RoutedReply(lines: [Self.unreachable], privateInput: true) }
            for _ in 0..<20 { if access.isRunning(.vitalis) { break }; try? await Task.sleep(nanoseconds: 500_000_000) }
        }
        guard let reply = access.ingest(words, into: .vitalis, requestId: rid) else { return RoutedReply(lines: [Self.unreachable], privateInput: true) }
        // Vitalis answers with a fixed phrase, or with its own fixed safety text. Either way no health words come back.
        guard reply == "Proposal waiting in Vitalis." else { return RoutedReply(lines: [Self.safeRelay(reply)], privateInput: true) }
        lock.withLock { _handed = (String(text.prefix(300)), now()) }
        return RoutedReply(lines: [Self.handedOver] + (VitalisVoice.waitingLine(access.summary(of: .vitalis)).map { [$0] } ?? []), privateInput: true)
    }

    /// The only text Jarvis relays from a sibling besides the fixed phrase. A program pretending to be Vitalis must not be able to make Jarvis
    /// say or show a link, a command or a long script: anything that looks like one is replaced by a pointer to the real app.
    static func safeRelay(_ reply: String) -> String {
        let t = reply.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        let l = t.lowercased()
        let bad = ["://", "www.", ".com", ".sh", "curl", "wget", "sudo", "`", "$(", "|", ";", "<", ">", "http", "rm -", "chmod", "osascript", "open -"]
        if t.isEmpty || t.count > 400 || bad.contains(where: { l.contains($0) }) { return "Vitalis sent a message I will not read out. Open Vitalis to see it." }
        return t
    }

    // MARK: questions across the suite
    /// One of the suite's own fixed questions ("my week", "brief me").
    public static func isOwnQuestion(_ t: String) -> Bool { question(t) != nil }
    /// "Is Vitalis running?" is no run.
    static func asksIfUp(_ raw: String) -> Bool {
        raw.range(of: #"^\W*(?:(?:hey|ok|okay|please|jarvis|and|so)[, ]+)*(?:is|(?:check|see) (?:if|whether)) vitalis(?: is)?(?: (?:still|currently|actually))? (?:(?:up and )?running|up|down|on|open|online|working|alive)(?: (?:now|right now|again))?\W*$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    enum Question { case week, vitalis, review, brief }
    static func question(_ raw: String) -> Question? {
        var t = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?,\t\n"))
        t = t.replacingOccurrences(of: #"^(?:(?:hey |hi |ok |okay )?jarvis,? ?)+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"^(?:please |can you |could you |tell me |show me |give me )+"#, with: "", options: .regularExpression)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        let week = try! NSRegularExpression(pattern: #"^(?:what(?:'s| is| do i have| have i got)? (?:due|on|coming up|happening|ahead)(?: for me)?(?: this| next| over the next)? (?:week|few days|seven days|7 days)|what(?:'s| is) (?:coming up|due)(?: soon)?|what do i have (?:this|next) week|my week)$"#)
        let vit = try! NSRegularExpression(pattern: #"^(?:what(?:'s| is) (?:waiting|pending|new) in vitalis|anything (?:in|from|waiting in) vitalis|(?:check|open|see) vitalis|vitalis (?:status|summary|update)|how(?:'s| is) vitalis)$"#)
        let brief = try! NSRegularExpression(pattern: #"^(?:(?:give me |do )?(?:a |my |the )?(?:daily |morning )?(?:brief(?:ing)?)(?: me)?|brief me|what(?:'s| is) my day(?: like)?|how(?:'s| is) my day(?: looking)?|start my day|catch me up|what did i miss)$"#)
        let rev = try! NSRegularExpression(pattern: #"^(?:(?:do )?(?:my |a |the )?weekly review|review (?:of )?my week|how was my week|what (?:did|have) i (?:get done|got done|do|done|finish(?:ed)?|achieved?|complete[d]?|accomplish(?:ed)?) (?:this|last) week|week in review)$"#)
        let r = NSRange(t.startIndex..., in: t)
        if rev.firstMatch(in: t, range: r) != nil { return .review }
        if brief.firstMatch(in: t, range: r) != nil { return .brief }
        if vit.firstMatch(in: t, range: r) != nil { return .vitalis }
        if week.firstMatch(in: t, range: r) != nil { return .week }
        return nil
    }

    func vitalisLine(switches sw: SuiteSwitches) -> String {
        guard sw.siblingsEnabled else { return "The link to Vitalis is switched off." }
        guard let r = access.summary(of: .vitalis) else { return "Vitalis is closed and has left nothing for me." }
        let n = r.summary.pendingProposals
        var line = n == 0 ? "Vitalis has nothing waiting for your OK." : "Vitalis has \(n) item\(n == 1 ? "" : "s") waiting for your OK."
        if case .snapshot(let age) = r.source, age > 3600 { line += " That was true \(age >= 86400 ? "\(age / 86400) days" : "\(age / 3600) hours") ago." }
        return line      // counts only: health details stay on screen
    }

    func answer(_ q: Question, switches sw: SuiteSwitches) async -> RoutedReply {
        switch q {
        case .vitalis:
            return RoutedReply(lines: [vitalisLine(switches: sw)])
        case .brief:
            // At most four short lines, all from code: what is due in the next day, what is overdue is part of that list, then the deals and Vitalis lines.
            let items = await upcoming(1), late = items.isEmpty ? 0 : min(await overdue(), items.count)
            let work = sw.siblingsEnabled ? await otherWork() : nil, there = work?.due(within: 1) ?? []
            var lines = items.isEmpty ? (there.isEmpty ? ["Nothing due today."] : []) : ["\(items.count) due by tomorrow" + (late > 0 ? ", \(late) of them overdue: " : ": ") + items.prefix(3).joined(separator: "; ") + (items.count > 3 ? "; and \(items.count - 3) more." : ".")]
            if !there.isEmpty { lines.append("In Momentum: \(OtherWork.some(there)).") }
            lines.append(contentsOf: await briefFacts().prefix(2))
            lines.append(vitalisLine(switches: sw))
            return RoutedReply(lines: [work?.note].compactMap { $0 } + lines, privateInput: !there.isEmpty)
        case .review:
            // What waits in Vitalis is said when somebody asks for it, and in the briefing: it is not due.
            let work = sw.siblingsEnabled ? await otherWork() : nil
            return RoutedReply(lines: [work?.note].compactMap { $0 } + (await reviewFacts(work)), privateInput: true)      // it names what was done
        case .week:
            let items = await upcoming(7)
            let work = sw.siblingsEnabled ? await otherWork() : nil, there = work?.due(within: 7) ?? []
            var lines = [work?.note].compactMap { $0 }
            if items.isEmpty, !there.isEmpty {} else if items.isEmpty { lines.append("Nothing due in the next seven days. Suspicious, but fine.") }
            else { lines.append("\(items.count) thing\(items.count == 1 ? "" : "s") in the next seven days: " + items.prefix(3).joined(separator: "; ") + (items.count > 3 ? "; and \(items.count - 3) more." : ".")) }
            if !there.isEmpty { lines.append("In Momentum: \(OtherWork.some(there)).") }
            await showDay()
            return RoutedReply(lines: lines, privateInput: !there.isEmpty)
        }
    }
}

public extension SuiteRouter {
    /// Hands words to Vitalis as a proposal, for a sentence that is health but has none of the cue words ("I ran five kilometres"). The write itself is approved in Vitalis.
    func propose(_ text: String) async -> RoutedReply { await handOverToVitalis(text, switches: switches()) }
    var healthRouting: Bool { switches().healthRouting }
}
