import Foundation
import KitCore
import KitIPC

// MARK: today and trends. Code counts; nothing here interprets a number.

public struct DaySummary: Equatable, Sendable {
    public var entries: [Entry]
    public var byKind: [EntryKind: Int]
    public var medicinesTaken: [String]
    public var upcomingAppointments: [Appointment]
    public var pending: Int
}

public struct TrendPoint: Equatable, Sendable { public var day: Date; public var value: Double }
public struct Trends: Equatable, Sendable {
    public var sleepHours: [TrendPoint]          // one point per night with data
    public var sleepAverage: Double?
    public var weight: [TrendPoint]
    public var systolic: [TrendPoint]
    public var diastolic: [TrendPoint]
    public var bpRange: (min: String, max: String)?
    public var dosesLogged: Int
    public var dosesScheduled: Int
    public static func == (a: Trends, b: Trends) -> Bool { a.sleepHours == b.sleepHours && a.weight == b.weight && a.systolic == b.systolic && a.diastolic == b.diastolic && a.dosesLogged == b.dosesLogged && a.dosesScheduled == b.dosesScheduled && a.sleepAverage == b.sleepAverage }
}

public struct Insights: Sendable {
    let store: VitalisStore
    let tz: TimeZone
    public init(store: VitalisStore, timeZone: TimeZone = .current) { self.store = store; self.tz = timeZone }
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = tz; return c }

    public func today(now: Date) throws -> DaySummary {
        let start = cal.startOfDay(for: now), end = cal.date(byAdding: .day, value: 1, to: start)!
        let es = try store.entries(from: start, to: end)
        var by: [EntryKind: Int] = [:]; for e in es { by[e.kind, default: 0] += 1 }
        let meds = es.filter { $0.kind == .medicationTaken }.compactMap { $0.fields["name"] }
        return DaySummary(entries: es, byKind: by, medicinesTaken: meds, upcomingAppointments: try store.appointments(upcomingFrom: now, includeDone: false).prefix(5).map { $0 }, pending: store.pendingCount(now: now))
    }

    public func trends(now: Date, days: Int = 7) throws -> Trends {
        let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now))!
        let start = cal.date(byAdding: .day, value: -(days - 1), to: cal.startOfDay(for: now))!
        let es = try store.entries(from: start, to: end).sorted { $0.at < $1.at }
        func series(_ f: (Entry) -> Double?) -> [TrendPoint] { es.compactMap { e in f(e).map { TrendPoint(day: e.at, value: $0) } } }
        let sleep = series { $0.kind == .sleep ? $0.value : nil }
        let sys = series { $0.kind == .measurement && $0.fields["measure"] == "blood pressure" ? Double($0.fields["systolic"] ?? "") : nil }
        let dia = series { $0.kind == .measurement && $0.fields["measure"] == "blood pressure" ? Double($0.fields["diastolic"] ?? "") : nil }
        var range: (String, String)? = nil
        if let smin = sys.map(\.value).min(), let smax = sys.map(\.value).max(), let dmin = dia.map(\.value).min(), let dmax = dia.map(\.value).max() {
            range = ("\(Format.number(smin))/\(Format.number(dmin))", "\(Format.number(smax))/\(Format.number(dmax))")
        }
        let meds = try store.medications(activeOnly: true)
        let scheduled = meds.reduce(0) { $0 + $1.times.count } * days
        let medNames = Set(meds.map { $0.name.lowercased() })
        let logged = es.filter { $0.kind == .medicationTaken && medNames.contains(($0.fields["name"] ?? "").lowercased()) }.count
        return Trends(sleepHours: sleep, sleepAverage: sleep.isEmpty ? nil : (sleep.map(\.value).reduce(0, +) / Double(sleep.count) * 10).rounded() / 10,
                      weight: series { $0.kind == .measurement && $0.fields["measure"] == "weight" ? $0.value : nil },
                      systolic: sys, diastolic: dia, bpRange: range, dosesLogged: logged, dosesScheduled: scheduled)
    }
}

// MARK: what Jarvis may see

public enum SummaryBuilder {
    /// Counts, plus only the reminders and appointments the user flagged "Show in Jarvis". Never entries, never labs, never notes.
    public static func build(store: VitalisStore, now: Date, timeZone: TimeZone) -> SuiteSummary {
        let ins = Insights(store: store, timeZone: timeZone)
        let today = try? ins.today(now: now)
        let pending = store.pendingCount(now: now)
        var items: [SummaryItem] = []
        for a in ((try? store.appointments(upcomingFrom: now, includeDone: false)) ?? []) where a.shareWithJarvis {
            items.append(SummaryItem(id: a.id, title: a.title, kind: "appointment", due: a.at))
        }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        for m in ((try? store.medications(activeOnly: true)) ?? []) where m.shareWithJarvis {
            for t in m.times {
                let hm = t.split(separator: ":").compactMap { Int($0) }
                guard hm.count == 2, var d = cal.date(bySettingHour: hm[0], minute: hm[1], second: 0, of: now) else { continue }
                if d < now { d = cal.date(byAdding: .day, value: 1, to: d) ?? d }
                items.append(SummaryItem(id: "\(m.id)-\(t)", title: "Medicine reminder", kind: "reminder", due: d))   // neutral title: no medicine name leaves this app
            }
        }
        items.sort { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        let logged = today?.entries.count ?? 0
        let headline = "\(logged) logged today, \(pending) waiting for your OK"
        return SuiteSummary(app: .vitalis, generatedAt: now, headline: headline,
                            counts: ["loggedToday": logged, "pending": pending, "upcomingAppointments": today?.upcomingAppointments.count ?? 0],
                            pendingProposals: pending, items: items)
    }
}

// MARK: reminders through the system scheduler

public struct PlannedNotification: Equatable, Sendable {
    public var id: String
    public var title: String
    public var body: String
    /// Daily repeat at this hour and minute, or a single moment.
    public var daily: (hour: Int, minute: Int)?
    public var at: Date?
    public static func == (a: PlannedNotification, b: PlannedNotification) -> Bool {
        a.id == b.id && a.title == b.title && a.body == b.body && a.at == b.at && a.daily?.hour == b.daily?.hour && a.daily?.minute == b.daily?.minute
    }
}

public enum ReminderPlanner {
    public static let maxPending = 60       // macOS keeps at most 64 pending local notifications per app
    /// Wording is neutral by default, so a locked screen shows nothing about health. With `showDetails` the medicine or appointment is named.
    public static func plan(medications: [Medication], appointments: [Appointment], now: Date, showDetails: Bool) -> [PlannedNotification] {
        var out: [PlannedNotification] = []
        for a in appointments where !a.done && a.at > now {
            let name = showDetails ? a.title : "an appointment you set"
            for (suffix, lead) in [("1h", 3600.0), ("1d", 86400.0)] where a.at.addingTimeInterval(-lead) > now {
                out.append(PlannedNotification(id: "appt-\(a.id)-\(suffix)", title: "Vitalis", body: suffix == "1h" ? "In about an hour: \(name)" : "Tomorrow: \(name)", daily: nil, at: a.at.addingTimeInterval(-lead)))
            }
        }
        for m in medications where m.active {
            for t in m.times {
                let hm = t.split(separator: ":").compactMap { Int($0) }
                guard hm.count == 2 else { continue }
                out.append(PlannedNotification(id: "med-\(m.id)-\(t)", title: "Vitalis", body: showDetails ? "Time for \(m.name)" : "A reminder you set is due", daily: (hm[0], hm[1]), at: nil))
            }
        }
        // soonest one-shots matter most; daily repeats keep a slot each
        let daily = out.filter { $0.daily != nil }, once = out.filter { $0.daily == nil }.sorted { ($0.at ?? .distantFuture) < ($1.at ?? .distantFuture) }
        return Array((daily + once).prefix(maxPending))
    }
}

// MARK: export

public enum Exporter {
    static func iso(_ d: Date?) -> String? { d.map { ISO8601DateFormatter().string(from: $0) } }

    /// Everything, including soft-deleted rows, so a backup is complete. Readable by any JSON tool.
    public static func json(store: VitalisStore) throws -> Data {
        let es = try store.entries(includeDeleted: true, limit: 1_000_000).map { e -> [String: Any] in
            var d: [String: Any] = ["id": e.id, "kind": e.kind.rawValue, "at": iso(e.at)!, "tz": e.tz, "text": e.text, "fields": e.fields, "origin": e.origin.rawValue, "deleted": e.deleted]
            if let v = e.value { d["value"] = v }; if let u = e.unit { d["unit"] = u }; return d
        }
        let ms = try store.medications().map { ["id": $0.id, "name": $0.name, "dose": $0.dose, "schedule": $0.schedule, "kind": $0.kind, "active": $0.active, "times": $0.times, "shareWithJarvis": $0.shareWithJarvis] as [String: Any] }
        let aps = try store.appointments().map { ["id": $0.id, "title": $0.title, "at": iso($0.at)!, "notes": $0.notes, "done": $0.done, "shareWithJarvis": $0.shareWithJarvis] as [String: Any] }
        let root: [String: Any] = ["app": "vitalis-mac", "format": 1, "entries": es, "medications": ms, "appointments": aps]
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    /// A readable record for a clinic visit: what was written down, as written, with no interpretation added.
    public static func markdown(store: VitalisStore, from: Date, to: Date, timeZone: TimeZone) throws -> String {
        let f = DateFormatter(); f.timeZone = timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
        var out = "# Health log, \(f.string(from: from).prefix(10)) to \(f.string(from: to).prefix(10))\n\nThis is a personal record of what the owner wrote down. It is not medical advice and nothing in it has been interpreted.\n\n"
        let es = try store.entries(from: from, to: to).sorted { $0.at < $1.at }
        for kind in EntryKind.allCases {
            let rows = es.filter { $0.kind == kind }; if rows.isEmpty { continue }
            out += "## \(kind.label)\n"
            for e in rows { out += "- \(f.string(from: e.at)): \(describe(e))\n" }
            out += "\n"
        }
        let meds = try store.medications(activeOnly: true)
        if !meds.isEmpty { out += "## Medicines on the list (as stated)\n" + meds.map { "- \($0.name) \($0.dose) \($0.schedule)".trimmed }.joined(separator: "\n") + "\n" }
        return out
    }
    static func describe(_ e: Entry) -> String {
        switch e.kind {
        case .measurement:
            if let s = e.fields["systolic"], let d = e.fields["diastolic"] { return "blood pressure \(s)/\(d) \(e.unit ?? "")".trimmed }
            return "\(e.fields["measure"] ?? "measurement") \(e.value.map(Format.number) ?? "") \(e.unit ?? "")".trimmed
        case .lab: return "\(e.fields["test"] ?? "") \(e.fields["value_as_printed"] ?? "") \(e.unit ?? "")".trimmed
        case .sleep: return "slept \(e.value.map(Format.number) ?? "?") hours"
        case .mood: return "mood \(e.fields["mood"] ?? "")"
        case .medicationTaken: return "took \([e.fields["name"], e.fields["dose"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " "))"
        case .symptom: return "\(e.fields["symptom"] ?? e.text)\(e.value.map { ", severity \(Format.number($0))/10" } ?? "")"
        case .activity: return "\(e.fields["activity"] ?? e.text)\(e.value.map { ", \(Format.number($0)) min" } ?? "")"
        case .meal: return e.fields["meal"] ?? e.text
        case .note: return e.fields["text"] ?? e.text
        }
    }

    /// A spreadsheet-safe timeline: cells that start with = + - @ are prefixed so a spreadsheet will not run them as formulas.
    public static func csv(store: VitalisStore, timeZone: TimeZone) throws -> String {
        let f = DateFormatter(); f.timeZone = timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
        func cell(_ s: String) -> String {
            var t = s.replacingOccurrences(of: "\"", with: "\"\"")
            if let c = t.first, "=+-@\t\r".contains(c) { t = "'" + t }
            return "\"\(t)\""
        }
        var lines = ["when,kind,what,value,unit"]
        for e in try store.entries(limit: 1_000_000).sorted(by: { $0.at < $1.at }) {
            lines.append([f.string(from: e.at), e.kind.rawValue, describe(e), e.value.map(Format.number) ?? "", e.unit ?? ""].map(cell).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
