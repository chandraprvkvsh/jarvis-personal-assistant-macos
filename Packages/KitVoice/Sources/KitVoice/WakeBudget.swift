import Foundation

/// Backs off by itself in a noisy room.
public struct WakeBudget: Sendable {
    public var config: WakeConfig
    private var candidates: [TimeInterval] = []
    private var bareWakes: [TimeInterval] = []
    private var pausedUntil: TimeInterval?
    private var prefixUntil: TimeInterval?
    private var nameUntil: TimeInterval?

    public init(config: WakeConfig = WakeConfig()) { self.config = config }

    public func isPaused(at now: TimeInterval) -> Bool { pausedUntil.map { now < $0 } ?? false }
    public func prefixRequired(at now: TimeInterval) -> Bool { prefixUntil.map { now < $0 } ?? false }

    /// The room is noisy: an answer to a question counts only with the name in front.
    public func answersNeedName(at now: TimeInterval) -> Bool { nameUntil.map { now < $0 } ?? false }

    /// A volatile wake the final text did not confirm. True when this one starts a pause.
    public mutating func recordUnconfirmed(at now: TimeInterval) -> Bool {
        candidates.removeAll { now - $0 > config.candidateWindow }
        candidates.append(now)
        if candidates.count >= config.noisyCandidates { nameUntil = now + config.nameRequiredFor }
        guard candidates.count > config.maxCandidates else { return false }
        candidates = []
        pausedUntil = now + config.noisePause
        return true
    }

    /// The name with nothing after it. True when this one starts requiring "hey".
    public mutating func recordBareWake(at now: TimeInterval) -> Bool {
        bareWakes = bareWakes.filter { now - $0 <= config.bareWakeWindow }
        bareWakes.append(now)
        guard bareWakes.count >= config.maxBareWakes else { return false }
        bareWakes = []
        prefixUntil = now + config.prefixRequiredFor
        return true
    }

    public mutating func recordCommand() { bareWakes = [] }

    public mutating func clear() { candidates = []; bareWakes = []; pausedUntil = nil; prefixUntil = nil; nameUntil = nil }
}
