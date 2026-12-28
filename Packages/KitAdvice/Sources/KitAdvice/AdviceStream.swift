import Foundation

/// One checked sentence, with its citations.
public struct ReleasedSentence: Sendable {
    public let text: String
    /// Lines written by code that belong in front of the first sentence of the answer ("" for later ones).
    public let lead: String
    public let pack: Pack
}
/// False = stop: the listener refused the sentence or does not want more.
public typealias SentenceSink = @Sendable (ReleasedSentence) async -> Bool

public struct StreamedAdvice: Equatable, Sendable {
    public enum End: String, Sendable {
        /// The model finished. `rest` is what still has to be said.
        case complete
        /// The model stopped at its cap, or its connection was lost. `rest` says so.
        case cut
        /// A rule hit after something was said: what was said must be corrected.
        case blocked
        /// The listener stopped it.
        case stopped
    }
    public var said: [String]
    public var rest: String
    public var end: End
}

/// A model that can hand out its reply while it writes. Visible text only: thinking is never part of it. The stream ends normally only
/// when the model said that it was finished; it throws `ChatTruncated` at the output cap and any other error when the reply was lost.
public protocol StreamingChatModel: ChatModel {
    /// nil when this model cannot stream now. `firstWithin`: seconds until the first visible text.
    func stream(_ messages: [ChatMessage], params: ChatParams, firstWithin: Double) -> AsyncThrowingStream<String, Error>?
}

extension AdviceCoordinator {
    enum Streamed { case notStreamed, done, whole(String, truncated: Bool) }

    /// Never streamed: a question or a pack that touches health, relationships or anything unclassified, and a turn with a health notice.
    /// The line that the health log is unreachable does not count: code wrote it, and it says nothing about health.
    static func mayStream(_ req: AdviceRequest, _ res: AdviceResult, healthQuestion: Bool) -> Bool {
        !healthQuestion && !res.healthWithheld && req.sensitivities.isEmpty && Set(res.categories).isSubset(of: ["general", "startup", "finance"])
    }

    /// `.whole`: nothing was handed on; the reply goes through the checks of the whole.
    func stream(_ req: AdviceRequest, _ pack: Pack, _ msgs: [ChatMessage], lead: String, clock: String, healthQuestion: Bool, _ res: inout AdviceResult) async -> Streamed {
        guard let sink = req.release, let model = model as? StreamingChatModel, Self.mayStream(req, res, healthQuestion: healthQuestion),
              let deltas = model.stream(msgs, params: .advice, firstWithin: timeout) else { return .notStreamed }
        res.modelCalls += 1
        let items = Dictionary(pack.items.map { ($0.cid, $0.text) }, uniquingKeysWith: { a, _ in a })
        let s = SpokenStream(.init(items: items, question: req.text, clock: clock, voice: req.voice))
        var said: [String] = [], end = StreamedAdvice.End.complete, refused = false

        /// Vitalis reads the sentence with everything said before it, as it would read the whole reply.
        func give(_ sentences: [String]) async -> Bool {
            for t in sentences {
                let whole = (said + [t]).map(SpokenStream.uncited).joined(separator: " ")
                switch await gate.checkOutput(whole, audit: res.visibility) {
                case .blocked: refused = true; res.flags.append("gate_output"); return false
                case .unavailable where HealthGate.replyFlavoured(whole): refused = true; return false
                default: break
                }
                guard !Task.isCancelled, await sink(ReleasedSentence(text: t, lead: said.isEmpty ? lead : "", pack: pack)) else { end = .stopped; return false }
                said.append(t)
            }
            return true
        }
        do {
            reading: for try await delta in deltas {
                guard await give(s.feed(delta)) else { break reading }
                switch s.state { case .blocked, .full: break reading; default: break }
            }
            if Task.isCancelled { end = .stopped }
            if end == .complete, !refused, s.state == .streaming { _ = await give(s.finish()) }
        } catch is ChatTruncated { end = .cut
        } catch { end = .cut; res.flags.append("model_down") }
        res.flags += s.flags
        var blocked = refused
        if case .blocked = s.state { blocked = true }
        if !blocked, end == .complete, s.state != .full, SpokenStream.namesMedicine(s.text) { blocked = true; res.flags.append("local_rule:medicine") }

        if said.isEmpty {
            switch end {
            case .stopped: res.kind = "fixed"; res.flags.append("stopped"); res.streamed = StreamedAdvice(said: [], rest: "", end: .stopped); return .done
            case .cut: let lost = res.flags.contains("model_down"); res.flags.removeAll { $0 == "model_down" }; return .whole("", truncated: !lost)
            default: break
            }
            // The whole-reply path finds the same rule in the same text. Should it not, the refusal stands all the same.
            if blocked { res.text = gate.fixedText("lint_refusal"); res.kind = "fixed"; if !res.flags.contains(where: { $0.hasPrefix("local_rule") }) { res.flags.append("gate_output") }; return .done }
            res.flags.removeAll { s.flags.contains($0) }
            return .whole(s.text, truncated: false)
        }

        var rest: [String] = [], tail: [String] = []
        if !blocked, end == .complete { rest = s.rest() }
        let answer = (said + rest).joined(separator: " "), bare = SpokenStream.uncited(answer)
        if !blocked, end != .stopped {
            // Once more over the whole, with everything the model wrote.
            if HealthGate.localOutputHit(AnswerChecks.cite.sub(s.text, with: "")) != nil && end == .complete && s.state != .full { blocked = true; res.flags.append("local_rule:whole") }
            else if !AnswerChecks.ungroundedNumberSentences(answer, items: items, question: req.text, clock: clock).filter({ $0 != AnswerChecks.noNumber }).isEmpty { blocked = true; res.flags.append("number") }
            else {
                switch await gate.checkOutput(bare, audit: res.visibility) {
                case .blocked: blocked = true; res.flags.append("gate_output")
                case .unavailable: blocked = HealthGate.replyFlavoured(bare)
                case let .allowed(_, notice): if let notice, !notice.isEmpty { tail.append(notice) }
                }
            }
        }
        if blocked { end = .blocked; res.kind = "fixed"; rest = [] }
        if end == .cut { res.flags.append("truncated"); tail = [res.flags.contains("model_down") ? RuleData.Advise.MODEL_DOWN_LINE : HealthStream.truncationLine] }
        if end == .complete { tail = tailLines(pack, answer) + tail }
        res.cited = AnswerChecks.cited(answer)
        res.streamed = StreamedAdvice(said: said, rest: end == .blocked ? HealthStream.correctionLine : AnswerChecks.join(rest + tail), end: end)
        res.text = AnswerChecks.join([lead] + said + [res.streamed!.rest])
        res.flags.append("streamed")
        return .done
    }
}
