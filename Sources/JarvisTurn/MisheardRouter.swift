import Foundation
import JarvisCore
import JarvisScheduler

/// "Cancelled that." may be "cancel that" misheard, or a remark. Said aloud it is asked about and nothing is done. This is a reply like any other, so
/// a question asked before it is over and a later "yes" does not answer that one.
struct MisheardRouter: UtteranceRouter {
    func route(_ text: String) async -> RoutedReply? {
        guard TurnChannel.current == .spoken, case .ask(let line) = Misheard.read(text, spoken: true) else { return nil }
        return RoutedReply(lines: [line])
    }
}
