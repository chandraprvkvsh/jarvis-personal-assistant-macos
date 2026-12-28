import Foundation
import JarvisCore
import JarvisScheduler

/// Time, date and day at every door. After the crisis and health steps, before everything else, so no model is asked and no wait is possible.
struct ClockRouter: UtteranceRouter {
    let runtime: Runtime
    func route(_ text: String) async -> RoutedReply? {
        ClockFacts(now: runtime.clock.now(), timeZone: runtime.options.timeZone).answer(text).map { RoutedReply(lines: [$0]) }
    }
}
