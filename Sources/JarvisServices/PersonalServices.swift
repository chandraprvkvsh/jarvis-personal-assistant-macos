import Foundation

/// What a service says about itself. `modelOrigin` is the machine its model runs on: stored data may go there only when the user agreed to that host.
public struct ServiceHealth: Equatable, Sendable {
    public let modelOrigin: String
    public init(modelOrigin: String) { self.modelOrigin = modelOrigin }
}

public enum ServiceAnswer: Equatable, Sendable {
    case text(String)
    /// The service recognised a crisis. Jarvis shows its own card.
    case crisis
}

/// Goals and tasks Momentum found in the user's words. Nothing is kept before the user's yes.
public struct GoalProposal: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let kind: String, title: String
        /// Momentum's question, when it cannot take this one as it is.
        public let asks: String
        public init(kind: String, title: String, asks: String = "") { self.kind = kind; self.title = title; self.asks = asks }
    }
    public let batch: String, items: [Item], canConfirm: Bool
    public init(batch: String, items: [Item], canConfirm: Bool) { self.batch = batch; self.items = items; self.canConfirm = canConfirm }
}
public enum GoalReading: Equatable, Sendable { case found(GoalProposal), nothing, unread, crisis }

/// The narrow list of what Jarvis asks of the services. Every call fails with a `ServiceFailure`.
public protocol PersonalServices: Sendable {
    func health(_ k: ServiceKind) async throws -> ServiceHealth
    /// `useStored`: the service may show its stored data to its model. Only with the user's consent for that host.
    /// The deltas of the answer; ends after the whole of it.
    func askWellbeing(_ question: String, useStored: Bool) -> AsyncThrowingStream<String, Error>
    /// `goOn`: in the conversation of the question before, when there is one.
    func askWellbeing(_ question: String, useStored: Bool, goOn: Bool) -> AsyncThrowingStream<String, Error>
    func askMomentum(_ question: String, useStored: Bool) async throws -> ServiceAnswer
    /// Keeps the user's words. Returns the id, to take it back.
    func recordWellbeing(_ text: String) async throws -> String
    func forgetWellbeing(_ id: String) async throws
    func recordMomentum(_ text: String, useStored: Bool) async throws -> GoalReading
    /// How many were kept, and how many wait for an answer. nil: they were gone.
    func confirmMomentum(_ batch: String) async throws -> (saved: Int, waiting: Int)?
    func discardMomentum(_ batch: String) async throws
    /// What matters today in Momentum, worded by its code.
    func todayMomentum() async throws -> [String]
    /// The same in its parts.
    func dayMomentum() async throws -> MomentumDay
    /// Goals, projects, habits and the planned days. No model. `.tooOld`: that Momentum service is from before this.
    func recordsMomentum() async throws -> MomentumRecords
    /// What Wellbeing knows about the user. No model.
    func recordsWellbeing() async throws -> WellbeingRecords
}
public extension PersonalServices {
    func recordsMomentum() async throws -> MomentumRecords { throw ServiceFailure.tooOld }
    func recordsWellbeing() async throws -> WellbeingRecords { throw ServiceFailure.tooOld }
    public func askWellbeing(_ question: String, useStored: Bool, goOn: Bool) -> AsyncThrowingStream<String, Error> { askWellbeing(question, useStored: useStored) }
    func dayMomentum() async throws -> MomentumDay { MomentumDay(items: try await todayMomentum().map { .init(title: $0) }) }
}

/// What Momentum has for the day. All of it is the user's stored text or worded by Momentum's code; no model.
public struct MomentumDay: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let title: String, why: [String]
        public init(title: String, why: [String] = []) { self.title = title; self.why = why }
    }
    public struct Open: Equatable, Sendable { public let title: String, due: String?; public init(_ title: String, due: String? = nil) { self.title = title; self.due = due } }
    public struct Done: Equatable, Sendable { public let title: String, today: Bool; public init(_ title: String, today: Bool = false) { self.title = title; self.today = today } }
    public let items: [Item], notices: [String], goals: [String]
    /// All open tasks by date, and how many there are. A Momentum service from before this knows only `items`.
    public let allOpen: [Open], openCount: Int
    /// Finished in the last seven days. nil: that service does not say.
    public let done: [Done]?, doneCount: Int
    public init(items: [Item] = [], notices: [String] = [], goals: [String] = [], open: [Open]? = nil, openCount: Int? = nil, done: [Done]? = nil, doneCount: Int? = nil) {
        self.items = items; self.notices = notices; self.goals = goals; self.done = done; self.doneCount = doneCount ?? done?.count ?? 0
        allOpen = open ?? items.map { Open($0.title) }; self.openCount = openCount ?? allOpen.count
    }
    public var isEmpty: Bool { items.isEmpty && notices.isEmpty && goals.isEmpty }
}

public final class LocalServices: PersonalServices, @unchecked Sendable {
    let door: LocalDoor
    private let lock = NSLock()
    /// The last one in Wellbeing. Memory only.
    private var conversation: String?
    /// After its last word Wellbeing still writes a title and memories, and until then it refuses the next sentence of the same conversation.
    var busyPause: TimeInterval = 1.5
    private static let busyTries = 8
    public init(_ addresses: ServiceAddresses = .fromEnvironment()) { door = LocalDoor(addresses) }
    init(_ addresses: ServiceAddresses, stub: AnyClass) { door = LocalDoor(addresses, stub: stub) }

    public func health(_ k: ServiceKind) async throws -> ServiceHealth {
        let o = try await door.json(k, "GET", k.healthPath, limit: 5)
        guard o["app"] as? String == k.app else { throw ServiceFailure.notOurs }
        guard o["status"] as? String == "ok" else { throw ServiceFailure.noAnswer }
        return ServiceHealth(modelOrigin: o["modelOrigin"] as? String ?? "")
    }

    public func askWellbeing(_ question: String, useStored: Bool) -> AsyncThrowingStream<String, Error> { askWellbeing(question, useStored: useStored, goOn: false) }
    public func askWellbeing(_ question: String, useStored: Bool, goOn: Bool) -> AsyncThrowingStream<String, Error> {
        // The words of a personal question never go to a public search engine.
        let door = door
        return AsyncThrowingStream { out in
            let work = Task {
                do {
                    _ = try await self.health(.wellbeing)
                    var size = 0
                    let overrides = ["webSearch": false, "rag": false, "personalContext": useStored, "spoken": true]
                    var body: [String: Any] = ["message": question, "timezone": TimeZone.current.identifier, "overrides": overrides]
                    if goOn, let c = self.lock.withLock({ self.conversation }) { body["conversationId"] = c }
                    var tries = 0
                    again: while true {
                        let answer = try await door.lines(.wellbeing, "POST", "/api/chat", body, limit: 120)
                        for try await line in answer.lines where line.hasPrefix("data:") {
                            size += line.utf8.count
                            guard size <= LocalDoor.maxBytes * 4, let o = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any] else { throw ServiceFailure.noAnswer }
                            switch o["type"] as? String {
                            case "meta": if let c = o["conversationId"] as? String, UUID(uuidString: c) != nil { self.lock.withLock { self.conversation = c } }
                            case "delta": if let t = o["text"] as? String { out.yield(t) }
                            case "error":
                                guard o["code"] as? String == "conflict", body["conversationId"] != nil else { throw ServiceFailure.noAnswer }
                                tries += 1
                                // Rather an answer in a new conversation than none.
                                if tries > Self.busyTries { body["conversationId"] = nil } else { try await Task.sleep(nanoseconds: UInt64(self.busyPause * 1e9)) }
                                continue again
                            case "done": out.finish(); return
                            default: break
                            }
                        }
                        throw ServiceFailure.noAnswer        // it ended without its last word
                    }
                } catch { out.finish(throwing: LocalDoor.failure(error)) }
            }
            out.onTermination = { _ in work.cancel() }
        }
    }

    public func recordWellbeing(_ text: String) async throws -> String {
        _ = try await health(.wellbeing)
        guard let id = try await door.json(.wellbeing, "POST", "/api/memories", ["content": text], limit: 30)["id"] as? String, UUID(uuidString: id) != nil else { throw ServiceFailure.noAnswer }
        return id
    }
    public func forgetWellbeing(_ id: String) async throws {
        guard let id = UUID(uuidString: id)?.uuidString.lowercased() else { throw ServiceFailure.noAnswer }
        _ = try await health(.wellbeing)
        _ = try await door.json(.wellbeing, "DELETE", "/api/memories/" + id, limit: 10)
    }

    private func momentum(_ path: String, _ body: [String: Any]?, limit: TimeInterval) async throws -> [String: Any] {
        _ = try await health(.momentum)
        return try await door.json(.momentum, body == nil ? "GET" : "POST", "/jarvis/v1/" + path, body, limit: limit)
    }
    public func askMomentum(_ question: String, useStored: Bool) async throws -> ServiceAnswer {
        let o = try await momentum("ask", ["question": question, "use_stored": useStored], limit: 60)
        switch o["status"] as? String {
        case "crisis": return .crisis
        case "ok":
            guard let a = o["answer"] as? String, !a.isEmpty else { throw ServiceFailure.noAnswer }
            let step = o["first_step"] as? String ?? ""
            return .text(step.isEmpty ? a : a + "\nA first step: " + step)
        default: throw ServiceFailure.noAnswer
        }
    }
    public func recordMomentum(_ text: String, useStored: Bool) async throws -> GoalReading {
        let o = try await momentum("record", ["text": text, "use_stored": useStored], limit: 90)
        switch o["status"] as? String {
        case "crisis": return .crisis
        case "nothing_found": return .nothing
        case "saved_unread": return .unread
        case "proposed":
            let items = (o["items"] as? [[String: Any]] ?? []).compactMap { i in (i["title"] as? String).map { GoalProposal.Item(kind: i["kind"] as? String ?? "", title: $0, asks: i["asks"] as? String ?? "") } }
            guard let b = o["batch"] as? String, !items.isEmpty else { throw ServiceFailure.noAnswer }
            return .found(GoalProposal(batch: b, items: items, canConfirm: o["can_confirm"] as? Bool ?? false))
        default: throw ServiceFailure.noAnswer
        }
    }
    public func confirmMomentum(_ batch: String) async throws -> (saved: Int, waiting: Int)? {
        let o = try await momentum("confirm", ["batch": batch], limit: 15)
        switch o["status"] as? String {
        case "saved": return (o["count"] as? Int ?? 0, o["waiting"] as? Int ?? 0)
        case "gone": return nil
        default: throw ServiceFailure.noAnswer
        }
    }
    public func discardMomentum(_ batch: String) async throws { _ = try await momentum("discard", ["batch": batch], limit: 15) }
    public func todayMomentum() async throws -> [String] {
        let d = try await dayMomentum()
        return d.items.map { $0.why.isEmpty ? $0.title : "\($0.title) (\($0.why.joined(separator: ", ")))" } + d.notices
    }
    public func dayMomentum() async throws -> MomentumDay {
        let o = try await momentum("today", nil, limit: 10)
        let items = (o["items"] as? [[String: Any]] ?? []).compactMap { i in (i["title"] as? String).map { MomentumDay.Item(title: $0, why: i["why"] as? [String] ?? []) } }
        func list<T>(_ key: String, _ make: (String, [String: Any]) -> T) -> [T]? { (o[key] as? [[String: Any]])?.compactMap { i in (i["title"] as? String).map { make($0, i) } } }
        return MomentumDay(items: items, notices: o["notices"] as? [String] ?? [], goals: o["goals"] as? [String] ?? [],
                           open: list("open") { .init($0, due: ($1["due"] as? String).flatMap { $0.isEmpty ? nil : $0 }) }, openCount: o["open_count"] as? Int,
                           done: list("done") { .init($0, today: $1["today"] as? Bool ?? false) }, doneCount: o["done_count"] as? Int)
    }
}
