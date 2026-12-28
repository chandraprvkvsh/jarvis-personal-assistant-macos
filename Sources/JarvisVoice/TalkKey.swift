import Foundation
import KitVoice

public struct TalkKey: Equatable, Sendable {
    public enum Holder: Sendable { case nobody, session, pushToTalk }
    public private(set) var holder: Holder = .nobody
    /// The latest press came while Jarvis was speaking, and ended that line.
    public private(set) var overLine = false
    /// The slowest key repeat of macOS begins after 1.8 seconds.
    static let repeats: TimeInterval = 2
    private var pressedAt: TimeInterval?
    public init() {}
    /// For the menu. `status`: what registering the key returned, nil = no key was asked for.
    public static func menuLine(status: Int32?) -> String? {
        status.map { $0 == 0 ? "Talk key: hold Control+Option+J" : "Talk key Control+Option+J is taken or blocked" }
    }

    /// Ask at every press, before `press`. macOS reports one press for each time the key goes down, so another one while it counts as held means that
    /// the release was lost: the old recording is over, and this press is a new one. One that follows at once is taken for a repeat and changes nothing.
    public mutating func releaseWasLost(at t: TimeInterval) -> Bool {
        defer { pressedAt = t }
        guard holder != .nobody, let last = pressedAt else { return false }
        return t - last > Self.repeats
    }
    /// False when a press is already being served; then nothing may be opened.
    public mutating func press(overLine: Bool = false, sessionTakesIt: () -> Bool) -> Bool {
        guard holder == .nobody else { return false }
        self.overLine = overLine
        holder = sessionTakesIt() ? .session : .pushToTalk
        return true
    }
    /// "Stop" or "cancel that", said with the key that silenced a line: about that line, so it must not take back the last change. The hands-free
    /// session knows this by itself; plain push-to-talk asks here.
    public func onlySilences(_ text: String) -> Bool { overLine && BuiltInCommand.onlySilences(text) }
    /// What to do with words said with the key: nil = nothing. "Cancel" over a line while a question waits is the answer to it, as the plain word:
    /// "cancel that" may be taken for "take back the last change". "Stop" is about the line alone.
    public func request(_ text: String, questionWaits: Bool) -> String? {
        guard onlySilences(text) else { return text }
        return questionWaits && BuiltInCommand.cancels(text) ? "cancel" : nil
    }
    /// Push-to-talk could not open the microphone.
    public mutating func failed() { holder = .nobody }
    /// Who must stop listening now.
    public mutating func release() -> Holder { defer { holder = .nobody }; return holder }
}
