import Foundation
import JarvisBrain
import JarvisCore
import JarvisLLM
import JarvisScheduler
import JarvisSuite
import JarvisServices
import JarvisWeb

public struct TurnTime: Sendable {
    /// Nanoseconds.
    public var now: @Sendable () -> UInt64
    public var sleep: @Sendable (TimeInterval) async throws -> Void
    public init(now: @escaping @Sendable () -> UInt64, sleep: @escaping @Sendable (TimeInterval) async throws -> Void) { self.now = now; self.sleep = sleep }
    public static let real = TurnTime(now: { DispatchTime.now().uptimeNanoseconds }, sleep: { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1e9)) })
    /// Time stands still, so no limit passes. For scripted models, which answer or fail by themselves.
    public static let frozen = TurnTime(now: { 0 }, sleep: { _ in try await Task.sleep(nanoseconds: .max / 2) })
}

/// What a door brings for the model-led understanding. nil model: the configured one of this Mac, or none.
public struct BrainDoor: Sendable {
    public var model: (any ToolModel)?
    /// "brain" in suite.json. Asked for every sentence.
    public var enabled: @Sendable () -> Bool
    /// Seconds for understanding one sentence. Then the rules answer.
    public var limit: TimeInterval = 6, longLimit: TimeInterval = 20
    public var time = TurnTime.real
    /// nil: the search tool of this Mac; none in test and offline runs.
    public var web: (any WebSearching)?
    public var services: (any PersonalServices)?
    /// nil: the configured model of this Mac; none in test and offline runs.
    public var picker: (any ServicePicking)?
    public init(model: (any ToolModel)? = nil, limit: TimeInterval = 6, longLimit: TimeInterval = 20, web: (any WebSearching)? = nil, services: (any PersonalServices)? = nil, enabled: @escaping @Sendable () -> Bool = { SuiteSwitches.load(path: SuiteWiring.switchesPath()).brain }) { self.model = model; self.enabled = enabled; self.limit = limit; self.longLimit = longLimit; self.web = web; self.services = services }
}

/// Why the model did not answer. The kind only: the text of an error may hold the host or the key, so it is dropped here.
enum ModelDown: Equatable {
    case slow, unreachable, refused, serverError, silent
    init(_ e: Error) {
        switch e as? LLMError {
        case .timeout?: self = .slow
        case .transport?: self = .unreachable
        case .http(401)?, .http(403)?: self = .refused
        case .http?: self = .serverError
        case .badResponse?, .emptyContent?, nil: self = .silent
        }
    }
    /// What the user hears. When a first part of the sentence was dealt with before (`SplitTurn`), only the rest was not done.
    var line: String {
        let (what, then): (String, String)
        switch self {
        case .slow: (what, then) = ("My model took too long to answer", "Please say it again.")
        case .unreachable: (what, then) = ("The connection to my model failed", "Check that the model server is running.")
        case .refused: (what, then) = ("The model server refused my request", "Check the key for the model.")
        case .serverError: (what, then) = ("The model server answered with an error", "Please try again in a minute.")
        case .silent: (what, then) = ("My model did not answer just now", "Please say it again.")
        }
        return "\(what), and on my own I did not get that, so \(SplitTurn.isRest ? "that part was not done" : "nothing was done"). \(then)"
    }
}

/// Last of all routers. When the model was not asked and the rules understood nothing either, the user hears why.
struct BrainExcuse: UtteranceRouter {
    static let personal = "That sounds personal, so I kept it from the model, and on my own I did not get it. Nothing was done."
    static let noConsent = "I did not get that. I understand far more once you let the model read what you say. You can allow it in the setup sheet."
    static let quiet = "I leave the model out for a few minutes now, so I understand less. A reminder, your list or your day still work."
    static let offer = "Tell me if I should move it. Nothing was changed."
    let lead: BrainRouter
    /// The open reminders the sentence is about, by its own words. Never one that is about health: this may be read out.
    private func about(_ text: String) async -> String? {
        let said = Set(TaskMatcher.tokens(text)), now = lead.runtime.clock.now()
        let hits = ((try? await lead.runtime.store.openTasks()) ?? []).filter { t in Set(TaskMatcher.tokens(t.title)).intersection(said).count >= 2 && !HealthClauses.matches(t.title) }.prefix(2)
        return hits.isEmpty ? nil : hits.map { "\"\($0.title)\"" + ($0.due.map { ", " + Voice.describe($0, now: now, timeZone: lead.runtime.options.timeZone) } ?? "") }.joined(separator: "; ")
    }
    func route(_ text: String) async -> RoutedReply? {
        guard let why = lead.why else { return nil }
        let ops = FallbackParser(resolver: TimeResolver(timeZone: lead.runtime.options.timeZone)).parse(text, now: lead.runtime.clock.now()).map(\.op)
        // "Take the plumber off my list" is read by the rules for deletions, which ask for a yes.
        guard ops.allSatisfy({ $0 == .chat }), !Pipeline.asksToRemove(text), await lead.runtime.pipeline.answersTime(text) == nil else { return nil }
        // The rules look for it on their own, name what they read, and wait for a yes. Nothing goes to the model.
        if why != .quiet, let r = await lead.ownReading(text, timed: why == .unsure) { return r }
        lead.runtime.turnWasLost()
        switch why { case .unsure: return RoutedReply(lines: [BrainRouter.unsure])
        case .quiet: return RoutedReply(lines: [Self.quiet])
        case .personal, .secret:
            let known = await about(text), mine = why == .personal && lead.services.talksPrivately()
            if mine, known == nil, let r = await lead.services.personal(text) { return r }
            guard let t = known else { return RoutedReply(lines: [Self.personal]) }
            return RoutedReply(lines: [(mine ? "" : "That sounds personal, so I kept it from the model. ") + "What I have on it: \(t). \(Self.offer)"])
        case .noConsent: return RoutedReply(lines: [Self.noConsent]); case .down(let d): return RoutedReply(lines: [d.line]) }
    }
}
