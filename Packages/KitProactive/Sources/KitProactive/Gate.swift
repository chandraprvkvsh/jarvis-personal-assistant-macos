import Foundation

public struct BudgetGate: Sendable {
    public private(set) var state: ProactiveState
    public var budgetPerDay: Int
    public let tz: TimeZone

    public init(budgetPerDay: Int = 5, tz: TimeZone, state: ProactiveState = ProactiveState()) {
        self.budgetPerDay = budgetPerDay; self.tz = tz; self.state = state
    }

    private func today(_ now: Double) -> ProactiveState {
        let day = Policy.localDay(now, tz)
        return state.day == day ? state : ProactiveState(day: day, keys: [])
    }

    public func usedToday(now: Double) -> Int { today(now).keys.count }

    /// Decide one nudge; a delivery of a non-P0 nudge spends one slot of today's budget (and the new state is kept).
    public mutating func admit(_ n: Nudge, quiet: Bool, now: Double) -> Verdict {
        var st = today(now)
        let verdict = Policy.decide(n, now: now, quiet: quiet, usedToday: st.keys.count, budget: budgetPerDay, counted: st.keys.contains(n.key))
        if verdict == .deliver && n.priority != .p0 && !st.keys.contains(n.key) {
            st.keys.append(n.key)
            state = st
        }
        return verdict
    }
}
