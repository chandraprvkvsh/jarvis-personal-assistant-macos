import Foundation

// MARK: services (GET /api/v1/console/services, POST /services/{id}/start|stop)

public struct ServiceRow: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var kind: String              // core | optional | tool | desk
    public var state: String             // running, stopped, starting, unhealthy, error, disabled, refused, "not installed", "port busy (not ours)", ...
    public var detail: String?
    public var port: Int?
    public var url: String?
    public var enabled: Bool?
    public var managed: String?          // console | external
    public var startable: Bool?
    public var risk: String?
    public var needsModel: Bool?
    public var consentCategory: String?
    public var isSelf: Bool?

    enum CodingKeys: String, CodingKey {
        case id, title, kind, state, detail, port, url, enabled, managed, startable, risk
        case needsModel = "needs_model", consentCategory = "consent_category", isSelf = "self"
    }

    public init(id: String, title: String, kind: String, state: String, detail: String? = nil, port: Int? = nil, url: String? = nil,
                enabled: Bool? = true, managed: String? = "console", startable: Bool? = true) {
        self.id = id; self.title = title; self.kind = kind; self.state = state; self.detail = detail; self.port = port; self.url = url
        self.enabled = enabled; self.managed = managed; self.startable = startable
    }

    public var canStart: Bool { (startable ?? false) && (enabled ?? true) && state != "running" && state != "starting" && isSelf != true }
    public var canStop: Bool { (startable ?? false) && (state == "running" || state == "unhealthy" || state == "starting") && isSelf != true }

    /// SF Symbol per state: shape differs per state so state is never told by colour alone.
    public var stateSymbol: String {
        switch state {
        case "running": return "checkmark.circle"
        case "starting": return "arrow.triangle.2.circlepath"
        case "stopped": return "stop.circle"
        case "unhealthy", "port busy (not ours)": return "exclamationmark.circle"
        case "error", "refused": return "xmark.octagon"
        case "disabled", "not installed": return "minus.circle"
        default: return "questionmark.circle"
        }
    }
}

public struct ServiceOpResult: Codable, Equatable, Sendable {
    public var ok: Bool
    public var message: String
    public var service: ServiceRow?
    public init(ok: Bool, message: String, service: ServiceRow? = nil) { self.ok = ok; self.message = message; self.service = service }
}

// MARK: overview (GET /api/v1/console/overview)

public struct OverviewSection<T: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public var status: String            // ok | unavailable
    public var data: T?
    public var reason: String?
    public var isOK: Bool { status == "ok" && data != nil }
}

public struct OverviewTask: Codable, Equatable, Sendable, Identifiable {
    public var id: Int?
    public var title: String?
    public var dueDate: String?
    public var dueTime: String?
    public var priority: Int?
    public var overdue: Bool?
    enum CodingKeys: String, CodingKey { case id, title, priority, overdue, dueDate = "due_date", dueTime = "due_time" }
}
public struct OverviewTasks: Codable, Equatable, Sendable { public var tasks: [OverviewTask]? }

public struct OverviewReminder: Codable, Equatable, Sendable {
    public var id: Int?
    public var title: String?
    public var dueUTC: String?
    public var status: String?
    enum CodingKeys: String, CodingKey { case id, title, status, dueUTC = "due_utc" }
}
public struct OverviewReminders: Codable, Equatable, Sendable { public var reminders: [OverviewReminder]? }

/// Health is COUNTS ONLY by contract: titles never leave Vitalis.
public struct OverviewHealth: Codable, Equatable, Sendable {
    public var unreadNotifications: Int?
    public var dueReminders: Int?
    public var proposalsPending: Int?
    enum CodingKeys: String, CodingKey {
        case unreadNotifications = "unread_notifications", dueReminders = "due_reminders", proposalsPending = "proposals_pending"
    }
}

public struct OverviewFocus: Codable, Equatable, Sendable {
    public var categories: Int?
    public var overLimit: Int?
    public var minutesToday: Int?
    enum CodingKeys: String, CodingKey { case categories, overLimit = "over_limit", minutesToday = "minutes_today" }
}

public struct BalanceRow: Codable, Equatable, Sendable {
    public var label: String?
    public var done: Double?
    public var target: Double?
    public var met: Bool?
}
public struct OverviewBalance: Codable, Equatable, Sendable {
    public var areas: [String: [BalanceRow]]?
    public var daysLeft: Int?
    public var warning: String?
    enum CodingKeys: String, CodingKey { case areas, warning, daysLeft = "days_left" }
}

public struct OverviewServiceState: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Sendable { public var id: String; public var title: String?; public var state: String? }
    public var services: [Row]?
}

public struct OverviewVoice: Codable, Equatable, Sendable {
    public var state: String
    public var since: Int?
    public var muted: Bool?
    public var mode: String?
    public var headphones: Bool?

    public init(state: String, since: Int? = nil, muted: Bool? = nil, mode: String? = nil, headphones: Bool? = nil) {
        self.state = state; self.since = since; self.muted = muted; self.mode = mode; self.headphones = headphones
    }

    enum CodingKeys: String, CodingKey { case state, since, muted, mode, headphones }

    /// One JSON scalar, typed the way Python sees it (a JSON `true` is never a number here, `1` is never a bool).
    enum Scalar: Decodable {
        case bool(Bool), int(Int), double(Double), string(String), other
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let b = try? c.decode(Bool.self) { self = .bool(b) }
            else if let i = try? c.decode(Int.self) { self = .int(i) }
            else if let d = try? c.decode(Double.self) { self = .double(d) }
            else if let s = try? c.decode(String.self) { self = .string(s) }
            else { self = .other }
        }
    }

    /// `v.strip().lower()[:30]` matched against `^[a-z][a-z0-9_ -]{0,29}$` (Python `$` also allows one final newline).
    static func word(_ v: Scalar?) -> String? {
        guard case .string(let raw)? = v else { return nil }
        let t = String(String.UnicodeScalarView(raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().unicodeScalars.prefix(30)))
        var body = Array(t.unicodeScalars)
        if body.last == "\n" { body.removeLast() }
        guard let f = body.first, (97...122).contains(f.value), body.count <= 30 else { return nil }
        let ok = body.dropFirst().allSatisfy { c in (97...122).contains(c.value) || (48...57).contains(c.value) || c == "_" || c == " " || c == "-" }
        return ok ? t : nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func scalar(_ k: CodingKeys) -> Scalar? { (try? c.decodeIfPresent(Scalar.self, forKey: k)) ?? nil }
        guard let st = Self.word(scalar(.state)) else {
            throw DecodingError.dataCorruptedError(forKey: .state, in: c, debugDescription: "no valid voice state")
        }
        state = st
        mode = Self.word(scalar(.mode))
        switch scalar(.since) {
        case .int(let i)? where i >= 0 && i < (1 << 34): since = i
        case .double(let d)? where d >= 0 && d < Double(1 << 34): since = Int(d)
        default: since = nil
        }
        if case .bool(let b)? = scalar(.muted) { muted = b }
        if case .bool(let b)? = scalar(.headphones) { headphones = b }
    }
}

public struct Overview: Codable, Equatable, Sendable {
    public var generatedUTC: Int?
    public var tasks: OverviewSection<OverviewTasks>?
    public var reminders: OverviewSection<OverviewReminders>?
    public var health: OverviewSection<OverviewHealth>?
    public var balance: OverviewSection<OverviewBalance>?
    public var focus: OverviewSection<OverviewFocus>?
    public var serviceState: OverviewSection<OverviewServiceState>?
    public var voice: OverviewVoice?
    enum CodingKeys: String, CodingKey {
        case tasks, reminders, health, balance, focus, voice
        case generatedUTC = "generated_utc", serviceState = "service_state"
    }
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        generatedUTC = try c.decodeIfPresent(Int.self, forKey: .generatedUTC)
        tasks = try c.decodeIfPresent(OverviewSection<OverviewTasks>.self, forKey: .tasks)
        reminders = try c.decodeIfPresent(OverviewSection<OverviewReminders>.self, forKey: .reminders)
        health = try c.decodeIfPresent(OverviewSection<OverviewHealth>.self, forKey: .health)
        balance = try c.decodeIfPresent(OverviewSection<OverviewBalance>.self, forKey: .balance)
        focus = try c.decodeIfPresent(OverviewSection<OverviewFocus>.self, forKey: .focus)
        serviceState = try c.decodeIfPresent(OverviewSection<OverviewServiceState>.self, forKey: .serviceState)
        voice = (try? c.decodeIfPresent(OverviewVoice.self, forKey: .voice)) ?? nil  // an invalid voice object never fails the overview
    }
}

// MARK: quick (POST /api/v1/console/quick/{kind})

public struct QuickResult: Codable, Equatable, Sendable {
    public var ok: Bool?
    public var message: String?
    public var reply: String?            // health: the fixed proposal line
    public var crisis: Bool?
    public var card: CrisisCard?
    public var error: String?
    public var field: String?
    public var replayed: Bool?
    public var proposalID: String?
    public var link: String?
    enum CodingKeys: String, CodingKey {
        case ok, message, reply, crisis, card, error, field, replayed, link
        case proposalID = "proposal_id"
    }
    public init(ok: Bool? = nil, message: String? = nil, reply: String? = nil, crisis: Bool? = nil, card: CrisisCard? = nil,
                error: String? = nil, field: String? = nil) {
        self.ok = ok; self.message = message; self.reply = reply; self.crisis = crisis; self.card = card; self.error = error; self.field = field
    }
    /// The line to show the user: never the user's own text (the server never echoes it either).
    public var ownerLine: String { reply ?? message ?? error ?? (ok == true ? "Done." : "Something went wrong. Nothing was changed.") }
}

// MARK: advice status (GET /api/v1/advice/status) - read only; consent changes happen ONLY in the Advice setup sheet.

public struct AdviceStatus: Codable, Equatable, Sendable {
    public var categories: [String]?
    public var badge: String?
    public var banner: String?
    public var hostClass: String?
    public var needsSetup: Bool?
    public var bound: Bool?
    public var effective: [String: Bool]?
    public var reason: String?
    enum CodingKeys: String, CodingKey {
        case categories, badge, banner, bound, effective, reason
        case hostClass = "host_class", needsSetup = "needs_setup"
    }
    public init(categories: [String]? = nil, badge: String? = nil, banner: String? = nil, hostClass: String? = nil, needsSetup: Bool? = nil) {
        self.categories = categories; self.badge = badge; self.banner = banner; self.hostClass = hostClass; self.needsSetup = needsSetup
    }
    /// Default when nothing is known: health and relationship denied.
    public static let unknown = AdviceStatus(categories: ["general", "startup"], badge: "Advice: unknown (health and relationship withheld)")
}

// MARK: "What I used" (GET /api/v1/messages/{id}/context): ids and categories only, never item text.

public struct MessageContext: Codable, Equatable, Sendable {
    public struct Used: Codable, Equatable, Sendable { public var cid: String; public var source: String; public var ref: String; public var category: String }
    public var messageID: Int
    public var used: [Used]
    public var withheld: [String: Int]
    public var ownerView: String
    enum CodingKeys: String, CodingKey { case used, withheld, messageID = "message_id", ownerView = "owner_view" }
    public init(messageID: Int, used: [Used], withheld: [String: Int], ownerView: String) {
        self.messageID = messageID; self.used = used; self.withheld = withheld; self.ownerView = ownerView
    }
}

// MARK: models check (GET /api/v1/console/models)

public struct ModelsCheck: Codable, Equatable, Sendable {
    public var status: String
    public var reachable: Bool?
    public var model: String?
    public var latencyMS: Int?
    public var reason: String?
    enum CodingKeys: String, CodingKey { case status, reachable, model, reason, latencyMS = "latency_ms" }
}

public enum ChatEvent: Equatable, Sendable {
    case turnStarted(turnID: String)
    case thinking(elapsed: Double)
    case textDelta(String)
    case approvalRequired(actionID: String, tool: String, preview: String)
    case toolResult(actionID: String, ok: Bool, summary: String)
    case turnDone(messageID: Int)
    case error(code: String, message: String)
    case crisis(CrisisCard)
    case unknown(String)

    /// Decode one server frame. Unknown types are kept as `.unknown(type)` and ignored by the model.
    public static func decode(_ data: Data) -> ChatEvent? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = obj["type"] as? String else { return nil }
        func s(_ k: String) -> String { obj[k] as? String ?? "" }
        switch type {
        case "turn_started": return .turnStarted(turnID: s("turn_id"))
        case "thinking": return .thinking(elapsed: obj["elapsed_s"] as? Double ?? 0)
        case "text_delta": return .textDelta(s("text"))
        case "approval_required", "tool_started":
            let a = obj["action"] as? [String: Any] ?? [:]
            let id = a["id"] as? String ?? ""
            let tool = a["tool"] as? String ?? ""
            let preview = a["preview"] as? String ?? ""
            return type == "approval_required" ? .approvalRequired(actionID: id, tool: tool, preview: preview) : .unknown(type)
        case "tool_result": return .toolResult(actionID: s("action_id"), ok: obj["ok"] as? Bool ?? false, summary: s("summary"))
        case "turn_done": return .turnDone(messageID: obj["message_id"] as? Int ?? -1)
        case "error": return .error(code: s("code"), message: s("message"))
        case "crisis":
            guard let c = obj["card"] as? [String: Any] else { return nil }
            return .crisis(CrisisCard(title: c["title"] as? String ?? "", body: c["body"] as? String ?? "",
                                      lines: c["lines"] as? [String] ?? [], link: c["link"] as? String))
        default: return .unknown(type)
        }
    }
}
