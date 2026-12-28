import ConsoleCore
import Foundation
import JarvisVoice

/// Lets `AppModel` speak through the one speech output of the app, and tells it when each line is over, on the capture clock.
/// While "Speak replies" is off a line takes no time and is only shown.
@MainActor
final class SpokenReplies: SpeechSynthesizing {
    var onFinished: ((Int, TimeInterval) -> Void)?
    var onCancelled: (() -> Void)?
    private let out: SpeechOut
    private let now: @Sendable () -> TimeInterval
    private let enabled: () -> Bool
    private var counter = 0
    private var open: Set<Int> = []

    init(out: SpeechOut, now: @escaping @Sendable () -> TimeInterval, enabled: @escaping () -> Bool) { self.out = out; self.now = now; self.enabled = enabled }

    var isSpeaking: Bool { !open.isEmpty }

    func speak(_ text: String) -> Int {
        counter += 1
        let token = counter
        open.insert(token)
        let over: @Sendable (Bool) -> Void = { [now] whole in
            let at = now()
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.over(token, at, whole) } }
        }
        if enabled() { out.enqueue(text, done: over) } else { over(true) }
        return token
    }

    private func over(_ token: Int, _ at: TimeInterval, _ whole: Bool) {
        guard open.remove(token) != nil else { return }
        // A line that was cut off never opens an approval window.
        if whole { onFinished?(token, at) } else if open.isEmpty { onCancelled?() }
    }

    func stop() { out.stopNow() }

    // The voice is chosen in the menu (HandsFree), not by the console.
    func availableVoices() -> [VoiceDescriptor] { [] }
    func selectVoice(identifier: String) -> Bool { false }
}
