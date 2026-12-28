import Foundation
@testable import ConsoleCore

/// Deterministic RNG (SplitMix64) for reproducible approval codes in tests. Production uses SystemRandomNumberGenerator.
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A monotonic clock the test moves by hand.
final class TestClock: @unchecked Sendable {
    var t: TimeInterval = 1000
    func advance(_ s: TimeInterval) { t += s }
}

final class FakeData: ConsoleDataSource, @unchecked Sendable {
    var overviewResult: Result<Overview, Error> = .success(Overview())
    var quickResult: Result<QuickResult, Error> = .success(QuickResult(ok: true, message: "Task added to the Planner."))
    var advice: AdviceStatus = AdviceStatus(categories: ["general", "startup"], badge: "Advice: general, startup @ LAN")
    var sentQuick: [QuickAction] = []
    var contextCalls: [Int] = []

    func overview() async throws -> Overview { try overviewResult.get() }
    func quick(_ action: QuickAction) async throws -> QuickResult { sentQuick.append(action); return try quickResult.get() }
    func adviceStatus() async throws -> AdviceStatus { advice }
    func messageContext(_ id: Int) async throws -> MessageContext {
        contextCalls.append(id)
        return MessageContext(messageID: id, used: [.init(cid: "c1", source: "momentum", ref: "task:1", category: "general")],
                              withheld: ["health": 2], ownerView: "I used: 1 task; withheld: 2 health items")
    }
}

final class FakeBackend: AssistantBackend, @unchecked Sendable {
    var replies: [AssistantReply] = []
    var received: [(text: String, source: TurnSource, history: [ConversationTurn])] = []
    var approved: [(String, String)] = []
    var rejected: [String] = []
    var rejectError: Error?

    func reply(to text: String, source: TurnSource, history: [ConversationTurn]) async throws -> AssistantReply {
        received.append((text, source, history))
        return replies.isEmpty ? AssistantReply(text: "ok") : replies.removeFirst()
    }
    func approve(approvalID: String, argsDigest: String) async throws -> String { approved.append((approvalID, argsDigest)); return "Done." }
    func reject(approvalID: String) async throws { if let rejectError { throw rejectError }; rejected.append(approvalID) }
}

final class FakeServices: ServiceControlling, @unchecked Sendable {
    var rows: [ServiceRow] = [ServiceRow(id: "planner", title: "Planner (momentum)", kind: "core", state: "stopped", port: 28765)]
    var started: [String] = []
    var stopped: [String] = []
    var label: String { "fake" }
    func list() async throws -> [ServiceRow] { rows }
    func start(_ id: String) async throws -> ServiceOpResult { started.append(id); return ServiceOpResult(ok: true, message: "planner started") }
    func stop(_ id: String) async throws -> ServiceOpResult { stopped.append(id); return ServiceOpResult(ok: true, message: "planner stopped") }
}

@MainActor
final class FakeRecognizer: SpeechRecognizing {
    var isOnDevice = true
    var onPartial: ((String) -> Void)?
    var next = RecognizedSpeech(text: "", confidence: 0.9, startedAt: 0)
    var beginError: Error?
    var began = 0, cancelled = 0
    func begin() throws { if let beginError { throw beginError }; began += 1 }
    func finish() async -> RecognizedSpeech { next }
    func cancel() { cancelled += 1 }
}

@MainActor
final class FakeSynth: SpeechSynthesizing {
    var queue: [Int] = []
    var isSpeaking: Bool { !queue.isEmpty }
    var onFinished: ((Int, TimeInterval) -> Void)?
    var onCancelled: (() -> Void)?
    var spoken: [String] = []
    var stopped = 0
    var voices: [VoiceDescriptor] = []
    var selected: String?
    private var token = 0
    func availableVoices() -> [VoiceDescriptor] { voices }
    func selectVoice(identifier: String) -> Bool { guard voices.contains(where: { $0.identifier == identifier }) else { return false }; selected = identifier; return true }
    func speak(_ text: String) -> Int { token += 1; spoken.append(text); queue.append(token); return token }
    func stop() { stopped += 1; queue.removeAll(); onCancelled?() }
    /// The test plays "this utterance finished" callbacks by hand, in order.
    func finishNext(at t: TimeInterval) { guard !queue.isEmpty else { return }; let k = queue.removeFirst(); onFinished?(k, t) }
    func finish(at t: TimeInterval) { while !queue.isEmpty { finishNext(at: t) } }
}

@MainActor
final class FakeNotifier: Notifying {
    var scheduled: [LocalNotification] = []
    func schedule(_ n: LocalNotification) async throws { scheduled.append(n) }
    func cancel(id: String) { scheduled.removeAll { $0.id == id } }
}

final class FakeTransport: HTTPTransport, @unchecked Sendable {
    var handler: (HTTPRequest) -> HTTPResponse = { _ in HTTPResponse(status: 404) }
    var requests: [HTTPRequest] = []
    func send(_ request: HTTPRequest) async throws -> HTTPResponse { requests.append(request); return handler(request) }
}

/// A permissive policy for tests that need a LAN decision.
struct FixedPolicy: EndpointPolicy {
    let decision: EndpointDecision
    func check(_ url: String) -> EndpointDecision { decision }
}
