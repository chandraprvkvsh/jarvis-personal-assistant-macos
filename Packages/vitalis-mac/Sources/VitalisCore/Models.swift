import Foundation

public enum EntryKind: String, Codable, CaseIterable, Sendable {
    case symptom, medicationTaken = "medication_taken", meal, sleep, activity, mood, measurement, lab, note
    public var label: String {
        switch self {
        case .symptom: return "Symptom"; case .medicationTaken: return "Medicine"; case .meal: return "Meal"; case .sleep: return "Sleep"
        case .activity: return "Activity"; case .mood: return "Mood"; case .measurement: return "Measurement"; case .lab: return "Lab result"; case .note: return "Note"
        }
    }
}

/// Where a saved row came from. Only `user` rows may be written directly; `rules` and `model` rows exist only through an accepted proposal.
public enum Origin: String, Codable, Sendable { case user, rules, model }

public struct Entry: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: EntryKind
    public var at: Date
    public var tz: String
    public var text: String
    /// Kind-specific values exactly as stated (for example name, dose, systolic, diastolic, severity, site).
    public var fields: [String: String]
    public var value: Double?
    public var unit: String?
    public var origin: Origin
    public var createdAt: Date
    public var proposalID: String?
    public var deleted: Bool
    public init(id: String = UUID().uuidString, kind: EntryKind, at: Date, tz: String = TimeZone.current.identifier, text: String,
                fields: [String: String] = [:], value: Double? = nil, unit: String? = nil, origin: Origin = .user,
                createdAt: Date = Date(), proposalID: String? = nil, deleted: Bool = false) {
        self.id = id; self.kind = kind; self.at = at; self.tz = tz; self.text = text; self.fields = fields; self.value = value; self.unit = unit
        self.origin = origin; self.createdAt = createdAt; self.proposalID = proposalID; self.deleted = deleted
    }
}

public struct Medication: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String            // as stated
    public var dose: String            // as stated, never interpreted
    public var schedule: String        // as stated
    public var kind: String            // prescription | otc | supplement | unknown
    public var active: Bool
    /// Reminder times as "HH:mm" (24 hour), set by the user.
    public var times: [String]
    /// When true, Vitalis offers this reminder to Jarvis as a plain reminder (title chosen by the user).
    public var shareWithJarvis: Bool
    public var createdAt: Date
    public init(id: String = UUID().uuidString, name: String, dose: String = "", schedule: String = "", kind: String = "unknown",
                active: Bool = true, times: [String] = [], shareWithJarvis: Bool = false, createdAt: Date = Date()) {
        self.id = id; self.name = name; self.dose = dose; self.schedule = schedule; self.kind = kind; self.active = active
        self.times = times; self.shareWithJarvis = shareWithJarvis; self.createdAt = createdAt
    }
}

public struct Appointment: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var at: Date
    public var notes: String
    public var done: Bool
    public var shareWithJarvis: Bool
    public var createdAt: Date
    public init(id: String = UUID().uuidString, title: String, at: Date, notes: String = "", done: Bool = false, shareWithJarvis: Bool = false, createdAt: Date = Date()) {
        self.id = id; self.title = title; self.at = at; self.notes = notes; self.done = done; self.shareWithJarvis = shareWithJarvis; self.createdAt = createdAt
    }
}

public enum ProposalTarget: String, Codable, Sendable { case entry, medication, appointment }
public enum ProposalStatus: String, Codable, Sendable { case pending, accepted, rejected, expired }

/// Something the app (rules or model) thinks the user meant. Nothing becomes a record until the user accepts it.
public struct Proposal: Identifiable, Equatable, Sendable {
    public var id: String
    public var batch: String
    public var createdAt: Date
    public var expiresAt: Date
    public var sourceText: String
    public var target: ProposalTarget
    public var entryKind: EntryKind?
    public var at: Date?
    public var atPhrase: String
    public var fields: [String: String]
    public var value: Double?
    public var unit: String?
    public var confidence: Double
    public var origin: Origin
    public var status: ProposalStatus
    /// Reasons to look twice, shown on the card: "model", "time guessed", "no time given".
    public var flags: [String]
    public init(id: String = UUID().uuidString, batch: String, createdAt: Date, sourceText: String, target: ProposalTarget, entryKind: EntryKind? = nil,
                at: Date? = nil, atPhrase: String = "", fields: [String: String] = [:], value: Double? = nil, unit: String? = nil,
                confidence: Double = 1, origin: Origin, status: ProposalStatus = .pending, flags: [String] = [],
                ttl: TimeInterval = 72 * 3600) {
        self.id = id; self.batch = batch; self.createdAt = createdAt; self.expiresAt = createdAt.addingTimeInterval(ttl); self.sourceText = sourceText
        self.target = target; self.entryKind = entryKind; self.at = at; self.atPhrase = atPhrase; self.fields = fields; self.value = value; self.unit = unit
        self.confidence = confidence; self.origin = origin; self.status = status; self.flags = flags
    }

    /// One line the user reads on the card.
    public var summary: String {
        switch target {
        case .medication: return [fields["name"], fields["dose"], fields["schedule"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        case .appointment: return fields["title"] ?? sourceText
        case .entry:
            var parts: [String] = []
            if let k = entryKind { parts.append(k.label) }
            switch entryKind {
            case .measurement:
                if let s = fields["systolic"], let d = fields["diastolic"] { parts.append("blood pressure \(s)/\(d)") }
                else if let m = fields["measure"], let v = value { parts.append("\(m) \(Format.number(v))\(unit.map { " " + $0 } ?? "")") }
            case .sleep: if let v = value { parts.append("\(Format.number(v)) hours") }
            case .mood: if let v = value { parts.append("\(Format.number(v)) out of 5") }
            case .symptom:
                parts.append(fields["symptom"] ?? sourceText)
                if let v = value { parts.append("severity \(Format.number(v)) out of 10") }
            case .lab: parts.append("\(fields["test"] ?? "") \(fields["value_as_printed"] ?? "") \(unit ?? "")".trimmed)
            case .medicationTaken: parts.append([fields["name"], fields["dose"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "))
            case .activity: parts.append(fields["activity"] ?? sourceText); if let v = value { parts.append("\(Format.number(v)) min") }
            case .meal: parts.append(fields["meal"] ?? sourceText)
            default: parts.append(fields["text"] ?? sourceText)
            }
            return parts.filter { !$0.isEmpty }.joined(separator: ": ")
        }
    }
}

public enum Format {
    public static func number(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
}
public extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }
