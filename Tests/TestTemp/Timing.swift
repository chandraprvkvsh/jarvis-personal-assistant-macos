import Foundation

/// A wall-clock budget on a busy Mac. Load only adds time, so the quickest of a few attempts is what the code itself costs:
/// the budget stays as strict as before, and code that is really slow or hangs misses it every time.
public func quickest(under limit: TimeInterval, tries: Int = 5, isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> Void) async rethrows -> TimeInterval {
    var best = TimeInterval.infinity
    for _ in 0..<tries where best >= limit {
        let start = DispatchTime.now().uptimeNanoseconds
        try await body()
        best = min(best, TimeInterval(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
    }
    return best
}

/// Waits for something to happen instead of sleeping a fixed while. Returns at once when it has; false only after `limit`, which is there to catch a hang.
@discardableResult
public func until(_ limit: TimeInterval = 30, isolation: isolated (any Actor)? = #isolation, _ done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(limit)
    while !done() {
        if Date() > end { return false }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    return true
}
