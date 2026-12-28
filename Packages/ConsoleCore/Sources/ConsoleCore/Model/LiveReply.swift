import Foundation
import KitAdvice

/// Hands one finished sentence to the user. False = refused or stopped: send no more. Waits while enough is queued for the voice.
public struct ReplyRelease: Sendable {
    let take: @MainActor @Sendable (String) async -> Bool
    public init(_ take: @escaping @MainActor @Sendable (String) async -> Bool) { self.take = take }
    @discardableResult public func callAsFunction(_ sentence: String) async -> Bool { await take(sentence) }
}

/// What the door may want to show or say at once.
public enum LiveReplyEvent: Equatable, Sendable {
    case released(String)
    /// A rule hit after something was said. Stop speaking and say this line.
    case blocked(String)
    /// The user stopped the reply. What was shown stays.
    case stopped
}

@MainActor
final class LiveReply {
    enum State { case open, blocked, stopped, over }
    let source: TurnSource
    var state = State.open
    var turnID: UUID?
    /// As shown, with citation marks, and as the rules read it.
    var shown = "", bare = ""
    /// Sentences handed to the voice and not finished yet.
    var tokens: Set<Int> = []
    var waiters: [CheckedContinuation<Void, Never>] = []
    init(source: TurnSource) { self.source = source }
    func wake() { let w = waiters; waiters = []; w.forEach { $0.resume() } }
}

extension AppModel {
    /// So that "stop" throws away little.
    static let mostQueued = 3

    /// Citation marks can hide a dose from the rules ("400 [c1] mg"), so they read the text without them.
    static func uncited(_ s: String) -> String { AnswerChecks.stripCites(s, valid: []).0 }

    /// The text itself when the output gate lets it out unchanged.
    private func passes(_ bare: String) async -> Bool {
        let first = ReplyGate.local(bare, serverGated: false)
        guard first.text == bare else { return false }
        return first.needsVitalis ? await ReplyGate.gate(bare, serverGated: false, vitalis: vitalis) == bare : true
    }

    func release(_ sentence: String, _ r: LiveReply) async -> Bool {
        let s = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        while r.state == .open, r.tokens.count >= Self.mostQueued { await withCheckedContinuation { r.waiters.append($0) } }
        guard r.state == .open, live === r else { return false }
        guard !s.isEmpty else { return true }
        let bare = Self.uncited(s), whole = r.bare.isEmpty ? bare : r.bare + " " + bare
        // Alone, because much harmless text before it can hide it, and together, because a dose can lie across two sentences.
        let alone = await passes(bare)
        let ok = whole == bare ? alone : alone ? await passes(whole) : false
        guard r.state == .open, live === r else { return false }
        guard ok else { block(r); return false }
        put(s, bare, r)
        onLiveReply?(.released(s))
        return true
    }

    private func put(_ s: String, _ bare: String, _ r: LiveReply) {
        r.shown += (r.shown.isEmpty || s.hasPrefix("\n") ? "" : " ") + s
        r.bare += (r.bare.isEmpty ? "" : " ") + bare
        if let i = conversation.firstIndex(where: { $0.id == r.turnID }) { conversation[i].text = r.shown } else {
            let t = ConversationTurn(role: .jarvis, text: r.shown, at: now())
            r.turnID = t.id; conversation.append(t)
        }
        if r.source == .voice { speaking = r; say(bare); speaking = nil }
    }

    /// Something of this reply must not be said. What was said is corrected, and the reply is never given to a model again.
    private func block(_ r: LiveReply) {
        guard r.state == .open else { return }
        r.state = .blocked
        if r.source == .voice { synthesizer?.stop() }
        // With nothing said yet there is nothing to take back: the plain refusal, as for a whole reply.
        let line = r.turnID == nil ? ReplyGate.lintRefusal : HealthStream.correctionLine
        r.shown += (r.shown.isEmpty ? "" : " ") + line
        if let i = conversation.firstIndex(where: { $0.id == r.turnID }) { conversation[i].text = r.shown; conversation[i].excludedFromModel = true } else {
            let t = ConversationTurn(role: .jarvis, text: r.shown, at: now(), excludedFromModel: true)
            r.turnID = t.id; conversation.append(t)
        }
        r.wake()
        onLiveReply?(.blocked(line))
        if r.source == .voice { say(line) }
    }

    /// The backend is done. `reply.text` is what has not been handed over yet.
    func finish(_ r: LiveReply, _ reply: AssistantReply) async {
        if reply.blocked { block(r) }
        let rest = reply.text
        if r.state == .open, !rest.isEmpty {
            let bare = Self.uncited(rest)
            // The whole-reply check. Every sentence passed it before, so it should not be the first to fail.
            let ok = await passes(r.bare + " " + bare)
            if r.state == .open { ok ? put(rest, bare, r) : block(r) }
        }
        if let i = conversation.firstIndex(where: { $0.id == r.turnID }) { conversation[i].messageID = reply.messageID }
        if r.state == .open { r.state = .over }
    }

    /// The user stopped Jarvis (the word, the key, a new request). A reply that has not begun goes on, as it always did.
    public func stopLiveReply() {
        guard let r = live, r.state == .open, r.turnID != nil else { return }
        r.state = .stopped
        r.wake()
        onLiveReply?(.stopped)
    }

    func voiceDone(_ token: Int) {
        guard let r = live, r.tokens.remove(token) != nil else { return }
        r.wake()
    }
}
