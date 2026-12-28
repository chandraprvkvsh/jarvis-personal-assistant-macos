import Foundation

final class TalkThread: @unchecked Sendable {
    /// `talk`: anything else that was answered in words ("why is the sky blue").
    enum About: Sendable { case life, work, day, talk }
    struct Exchange: Sendable {
        let about: About, question: String
        var answer: String
        /// What the answer rests on, as data ("Draft the outline: due today").
        var facts = ""
        var isHealth = false
        let at: Date
    }
    static let window: TimeInterval = 600, most = 4
    private let lock = NSLock()
    private var all: [Exchange] = [], new = false, ended: Int?

    /// The newest answer in words that somebody else gave (the tool model, the day's advice). For the next sentence only, and only for the own model.
    struct Latest: Sendable { let exchange: Exchange, isAdvice: Bool; var isPrivate: Bool, turn: Int }
    private var _latest: Latest?
    func note(latest e: Exchange, isAdvice: Bool, isPrivate: Bool, turn: Int) { lock.withLock { _latest = Latest(exchange: e, isAdvice: isAdvice, isPrivate: isPrivate, turn: turn) } }
    func latest(now: Date, turn: Int) -> Latest? { lock.withLock { _latest.flatMap { turn - $0.turn == 1 && now.timeIntervalSince($0.exchange.at) < Self.window ? $0 : nil } } }
    /// A step of it was put on the list in this turn, so "the second one" still means a step of the same answer.
    func carry(_ e: Exchange, isPrivate: Bool, turn: Int) { note(latest: e, isAdvice: false, isPrivate: isPrivate, turn: turn) }

    func note(_ e: Exchange) { lock.withLock { all = Array((all + [e]).suffix(Self.most)); new = true } }
    /// This very sentence was noted already, with what its answer rests on.
    func has(_ question: String) -> Bool { lock.withLock { new && all.last?.question == question } }
    /// The longer answer that came to the screen later belongs to the last exchange.
    func more(_ text: String) { lock.withLock { if !all.isEmpty { all[all.count - 1].answer += " " + text } } }
    /// After every turn. One that was no part of the talk ends it.
    func turnEnded(_ turn: Int) { lock.withLock { if !new { all = [] }; new = false; ended = turn } }
    /// Oldest first; empty when something else came between. `turn`: the one that is being answered now.
    func recent(now: Date, turn: Int) -> [Exchange] {
        lock.withLock {
            guard !new, let ended, turn - ended <= 1, let l = all.last, now.timeIntervalSince(l.at) < Self.window else { return [] }
            return all.filter { now.timeIntervalSince($0.at) < Self.window }
        }
    }
}
