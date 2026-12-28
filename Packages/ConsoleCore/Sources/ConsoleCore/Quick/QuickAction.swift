import Foundation

public enum TextClean {
    static let bidi: Set<UInt32> = [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x200E, 0x200F, 0x061C]

    /// Strip control, format, surrogate, private-use, unassigned and bidi characters; tab becomes a space; newlines kept when asked.
    public static func clean(_ value: String, keepNewlines: Bool = true) -> String {
        var out = String.UnicodeScalarView()
        for u in value.unicodeScalars {
            if u == "\n" { if keepNewlines { out.append(u) } else { out.append(" ") }; continue }
            if u == "\t" { out.append(" "); continue }
            if bidi.contains(u.value) { continue }
            switch u.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned: continue
            default: out.append(u)
            }
        }
        return String(out).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One line, inner whitespace collapsed.
    public static func singleLine(_ value: String) -> String {
        clean(value, keepNewlines: false).split(whereSeparator: { $0 == " " || $0 == "\n" }).joined(separator: " ")
    }
}

public enum QuickKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case task, note, focus, lead, health, relationship
    public var id: String { rawValue }

    public var menuTitle: String {
        switch self {
        case .task: return "Task"
        case .note: return "Note"
        case .focus: return "Focus: log a distraction"
        case .lead: return "Lead note"
        case .health: return "Health (to your health log)"
        case .relationship: return "Relationship note (private)"
        }
    }
    public var buttonTitle: String {
        switch self {
        case .task: return "Add task"
        case .note: return "Add note"
        case .focus: return "Log distraction"
        case .lead: return "Add lead note"
        case .health: return "Send to Vitalis"
        case .relationship: return "Save private note"
        }
    }
    /// Shown under the form before the user presses the button.
    public var notice: String {
        switch self {
        case .health: return "Goes to Vitalis as a proposal. Nothing is saved until you confirm it in Vitalis. The text is cleared after you send it."
        case .relationship: return "Private. Not shared with the model, not logged."
        case .lead: return "Only organisations with an open deal in your deals list can get a note."
        default: return ""
        }
    }
}

public enum QuickCaps {
    public static let title = 200, text = 2000, note = 1000, org = 120, category = 60, relationship = 500, focusNote = 200
    public static let maxBody = 16 * 1024
}

public struct QuickFieldError: Error, Equatable, Sendable {
    public var field: String
    public var message: String
}

/// The form's raw input (what the user typed). Every field optional; `validate` decides.
public struct QuickDraft: Equatable, Sendable {
    public var kind: QuickKind
    public var title = ""
    public var due: String = ""          // yyyy-MM-dd or empty
    public var text = ""
    public var minutes = 5
    public var category = ""
    public var note = ""
    public var org = ""
    public var nextFollowup = ""
    public init(kind: QuickKind) { self.kind = kind }
}

public struct QuickAction: Equatable, Sendable {
    public var kind: QuickKind
    public var fields: [String: QuickValue]
    public var requestID: String

    public var freeTexts: [String] {
        ["title", "org", "text", "note", "category"].compactMap { k in if case .text(let s)? = fields[k] { return s } else { return nil } }
    }

    public var fingerprint: String {
        var parts = ["kind=\(kind.rawValue)"]
        for k in fields.keys.sorted() {
            switch fields[k]! {
            case .text(let s): parts.append("\(k)=s:\(s.unicodeScalars.count):\(s)")
            case .int(let i): parts.append("\(k)=i:\(i)")
            }
        }
        return parts.joined(separator: "\u{1F}")
    }

    public func jsonBody() throws -> Data {
        var obj: [String: Any] = ["request_id": requestID, "confirm": true]
        for (k, v) in fields {
            switch v {
            case .text(let s): obj[k] = s
            case .int(let i): obj[k] = i
            }
        }
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        guard data.count <= QuickCaps.maxBody else { throw QuickFieldError(field: "body", message: "That is too long to send.") }
        return data
    }
}

public enum QuickValue: Equatable, Sendable { case text(String), int(Int) }

public enum RequestID {
    /// 22 URL-safe characters from the OS CSPRNG (well inside 8...64).
    public static func make<G: RandomNumberGenerator>(using g: inout G) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return String((0..<22).map { _ in alphabet[Int.random(in: 0..<alphabet.count, using: &g)] })
    }
    public static func make() -> String { var g = SystemRandomNumberGenerator(); return make(using: &g) }

    public static func isValid(_ s: String) -> Bool {
        guard (8...64).contains(s.utf8.count) else { return false }
        return s.unicodeScalars.allSatisfy { u in
            (u.value >= 48 && u.value <= 57) || (u.value >= 65 && u.value <= 90) || (u.value >= 97 && u.value <= 122) || u == "-" || u == "_"
        }
    }
}

public enum QuickValidator {
    static func text(_ raw: String, field: String, cap: Int, required: Bool, singleLine: Bool) throws -> String? {
        if raw.count > cap * 4 { throw QuickFieldError(field: field, message: "\(field) must be at most \(cap) characters") }
        let t = singleLine ? TextClean.singleLine(raw) : TextClean.clean(raw)
        if t.isEmpty {
            if required { throw QuickFieldError(field: field, message: "\(field) must not be empty") }
            return nil
        }
        if t.count > cap { throw QuickFieldError(field: field, message: "\(field) must be at most \(cap) characters") }
        return t
    }

    static func date(_ raw: String, field: String) throws -> String? {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        let parts = t.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else {
            throw QuickFieldError(field: field, message: "\(field) must be a date like 2027-01-31")
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let comps = DateComponents(year: y, month: m, day: d)
        guard comps.isValidDate(in: cal) else { throw QuickFieldError(field: field, message: "\(field) must be a real date like 2027-01-31") }
        return t
    }

    public static func validate(_ d: QuickDraft, requestID: String) throws -> QuickAction {
        guard RequestID.isValid(requestID) else {
            throw QuickFieldError(field: "request_id", message: "request_id is required: 8 to 64 letters, digits, - or _")
        }
        var f: [String: QuickValue] = [:]
        func put(_ k: String, _ v: String?) { if let v { f[k] = .text(v) } }
        switch d.kind {
        case .task:
            put("title", try text(d.title, field: "title", cap: QuickCaps.title, required: true, singleLine: true))
            put("due", try date(d.due, field: "due"))
        case .note:
            put("text", try text(d.text, field: "text", cap: QuickCaps.text, required: true, singleLine: false))
        case .focus:
            guard (1...600).contains(d.minutes) else { throw QuickFieldError(field: "minutes", message: "minutes must be a whole number from 1 to 600") }
            f["kind"] = .text("distraction")
            f["minutes"] = .int(d.minutes)
            put("note", try text(d.note, field: "note", cap: QuickCaps.focusNote, required: false, singleLine: true))
            put("category", try text(d.category, field: "category", cap: QuickCaps.category, required: false, singleLine: true))
        case .lead:
            put("org", try text(d.org, field: "org", cap: QuickCaps.org, required: true, singleLine: true))
            put("note", try text(d.note, field: "note", cap: QuickCaps.note, required: true, singleLine: false))
            put("next_followup", try date(d.nextFollowup, field: "next_followup"))
        case .health:
            put("text", try text(d.text, field: "text", cap: QuickCaps.text, required: true, singleLine: false))
        case .relationship:
            put("text", try text(d.text, field: "text", cap: QuickCaps.relationship, required: true, singleLine: false))
        }
        return QuickAction(kind: d.kind, fields: f, requestID: requestID)
    }

    public static func needsCrisisCard(_ a: QuickAction, detector: CrisisDetecting) -> Bool {
        let texts = a.freeTexts
        let candidates = texts.count > 1 ? texts + [texts.joined(separator: " ")] : texts
        return candidates.contains { detector.isCrisis($0) }
    }
}
