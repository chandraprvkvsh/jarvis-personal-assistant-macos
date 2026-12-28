import Foundation

/// What came of a plan, in the order of its steps.
public struct PlanOutcome: Sendable {
    public enum State: String, Sendable { case done, failed, notDone }
    public var states: [State]
    /// What Jarvis says: the reply of every step that ran, then what was not done.
    public var lines: [String]
    /// The whole plan as one entry. nil when nothing can be taken back.
    public var undo: PlanUndo?
    public var allDone: Bool { states.allSatisfy { $0 == .done } }
}

/// Takes a plan back, last step first. Counts once.
public actor PlanUndo {
    private var steps: [(words: String, back: @Sendable () async -> Bool)]
    init(_ s: [(words: String, back: @Sendable () async -> Bool)]) { steps = s }
    public func callAsFunction() async -> String {
        let all = steps; steps = []
        guard !all.isEmpty else { return "There is nothing recent to undo." }
        for (i, s) in all.reversed().enumerated() {
            guard await s.back() else {
                return "I could not take this back: \(s.words)." + (i > 0 ? " What came after it is undone." : " Nothing else was undone.")
            }
        }
        return all.count == 1 ? "Undone." : "Undone, all \(all.count) changes."
    }
}

/// Does the steps one after another. The first that fails ends it. Nothing a step says goes back to a model.
public struct PlanRunner: Sendable {
    let executor: any PlanExecutor
    public init(_ e: any PlanExecutor) { executor = e }

    public func run(_ p: ValidPlan) async -> PlanOutcome {
        // Something may have changed since it was read back. Better to find out before the first step than after it.
        for s in p.steps {
            if let why = await executor.obstacle(s.action) { return PlanOutcome(states: p.steps.map { _ in .notDone }, lines: ["I did none of it. I could not \(s.words): \(why)"], undo: nil) }
        }
        var states: [PlanOutcome.State] = [], lines: [String] = [], back: [(words: String, back: @Sendable () async -> Bool)] = []
        for s in p.steps {
            let r = await executor.run(s)
            if let u = r.undo { back.append((s.words, u)) }
            lines.append(r.line)
            states.append(r.done ? .done : .failed)
            if !r.done { break }
        }
        if let failed = states.firstIndex(of: .failed) {
            let rest = p.steps[(failed + 1)...]
            lines.append((failed == 0 ? "" : "Done: \(p.steps[..<failed].map(\.words).joined(separator: "; ")). ") + "Not done: " + ([p.steps[failed]] + rest).map(\.words).joined(separator: "; ") + "." + (back.isEmpty ? "" : " Say undo to take back what was done."))
            states += rest.map { _ in .notDone }
        }
        return PlanOutcome(states: states, lines: lines.filter { !$0.isEmpty }, undo: back.isEmpty ? nil : PlanUndo(back))
    }
}
