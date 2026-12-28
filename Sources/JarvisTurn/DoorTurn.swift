import ConsoleCore
import Foundation

/// What a door command may want to know about the turn it is asked in, and what it can say back besides its line.
/// One per turn, found by a task-local, so turns never see each other's.
public final class DoorTurn: @unchecked Sendable {
    /// nil for typed words.
    public let trigger: VoiceTrigger?
    /// Start of the first word on the capture clock, and the least certain word. nil = typed or unknown.
    public let startedAt: TimeInterval?, confidence: Double?
    /// Many false wakes lately (`WakeSession.answersNeedName`).
    public let noisy: Bool
    private let lock = NSLock()
    private var _asksBack = false, _screen: String?
    /// Set when the line is a question.
    public var asksBack: Bool { get { lock.withLock { _asksBack } } set { lock.withLock { _asksBack = newValue } } }
    /// A longer form for the panel.
    public var screen: String? { get { lock.withLock { _screen } } set { lock.withLock { _screen = newValue } } }

    init(trigger: VoiceTrigger? = nil, startedAt: TimeInterval? = nil, confidence: Double? = nil, noisy: Bool = false) { self.noisy = noisy; self.trigger = trigger; self.startedAt = startedAt; self.confidence = confidence }

    /// The turn being worked on. nil outside a door command.
    public static var current: DoorTurn? { TurnReport.current?.door }
}
