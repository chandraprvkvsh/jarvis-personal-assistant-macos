import Foundation

public struct ListeningWish: Equatable, Sendable {
    public enum State: Equatable, Sendable { case off, running, blocked }
    public enum Step: Equatable, Sendable {
        case nothing, start, stop
        /// The permission is missing. Said once, until listening has run again.
        case tellBlocked
    }
    public private(set) var state = State.off
    /// "Hands-free is on." is owed: it was on before this start, or it waited for the permission.
    private var owed = false
    public init() {}

    /// At launch, when it was on before: the next start says that it still is.
    public mutating func carryOn() { owed = true }
    /// After a `.start`: whether to say that it is on. Once, and not during a timed pause.
    public mutating func greet(paused: Bool) -> Bool { defer { owed = false }; return owed && !paused }

    /// Whether there is a timed "stop listening" that can be ended now.
    public func canResume(pausedUntil: Date?, now: Date) -> Bool { state == .running && pausedUntil.map { $0 > now } == true }

    public mutating func check(wanted: Bool, allowed: Bool) -> Step {
        let new: State = !wanted ? .off : allowed ? .running : .blocked
        guard new != state else { return .nothing }
        state = new
        switch new { case .off: owed = false; return .stop; case .running: return .start; case .blocked: owed = true; return .tellBlocked }
    }
}
