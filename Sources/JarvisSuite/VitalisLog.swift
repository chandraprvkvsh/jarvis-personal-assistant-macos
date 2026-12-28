import Foundation
import SQLite3
import JarvisScheduler
import enum KitCore.AppPaths

/// The user's health log as Vitalis keeps it, for questions about it. The file is opened read-only for each question and nothing of it is kept.
/// The switch in Vitalis that shuts Jarvis out holds here as well.
public struct VitalisLog: Sendable {
    public struct Entry: Equatable, Sendable {
        public let kind: String, at: Date, text: String, fields: [String: String], value: Double?, unit: String
    }
    public struct Medicine: Equatable, Sendable { public let name: String, dose: String, schedule: String, times: [String] }
    public struct Visit: Equatable, Sendable { public let title: String, at: Date }
    public struct Records: Sendable { public var entries: [Entry] = [], medicines: [Medicine] = [], visits: [Visit] = [] }
    public enum Reading: Sendable { case records(Records), shut, unreadable, none }

    let path: String
    public init(path: String) { self.path = path }

    /// A runtime in test mode never reaches the user's log, also when nobody set the folder.
    public static func path(on runtime: Runtime) -> String {
        var env = ProcessInfo.processInfo.environment
        if runtime.options.testMode, (env["JARVIS_SUITE_HOME"] ?? "").isEmpty { env = ["JARVIS_SUITE_HOME": (runtime.options.dataDir as NSString).appendingPathComponent("suite")] }
        return (AppPaths.supportDir(.vitalis, environment: env) as NSString).appendingPathComponent("vitalis.sqlite")
    }

    public func read() -> Reading {
        guard FileManager.default.fileExists(atPath: path) else { return .none }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return .unreadable }
        sqlite3_busy_timeout(db, 1000)
        func rows<T>(_ sql: String, _ make: (OpaquePointer) -> T) -> [T]? {
            var st: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { return nil }
            defer { sqlite3_finalize(st) }
            var out: [T] = []
            while true { switch sqlite3_step(st) { case SQLITE_ROW: out.append(make(st)); case SQLITE_DONE: return out; default: return nil } }
        }
        func text(_ s: OpaquePointer, _ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
        func json<T>(_ s: String, _ empty: T) -> T { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? T ?? empty }
        guard let shut = rows("SELECT value FROM prefs WHERE key='suite_enabled'", { text($0, 0) }) else { return .unreadable }
        if shut.first == "0" { return .shut }
        guard let e = rows("SELECT kind,at,text,fields,value,unit FROM entries WHERE deleted_at IS NULL ORDER BY at DESC, created_at DESC LIMIT 5000", {
                Entry(kind: text($0, 0), at: Date(timeIntervalSince1970: sqlite3_column_double($0, 1)), text: text($0, 2), fields: json(text($0, 3), [String: String]()),
                      value: sqlite3_column_type($0, 4) == SQLITE_NULL ? nil : sqlite3_column_double($0, 4), unit: text($0, 5)) }),
              let m = rows("SELECT name,dose,schedule,times FROM medications WHERE active=1 ORDER BY name COLLATE NOCASE", { Medicine(name: text($0, 0), dose: text($0, 1), schedule: text($0, 2), times: json(text($0, 3), [String]())) }),
              let v = rows("SELECT title,at FROM appointments WHERE done=0 ORDER BY at", { Visit(title: text($0, 0), at: Date(timeIntervalSince1970: sqlite3_column_double($0, 1))) })
        else { return .unreadable }
        return .records(Records(entries: e, medicines: m, visits: v))
    }
}

/// A question about what is in the health log, answered by code. Nothing is judged: no "normal", no advice, no cause.
public struct HealthAsk: Equatable, Sendable {
    public enum Subject: Equatable, Sendable { case sleep, pressure, measure(String), mood, meals, activity, symptom(String), taken(String), medicines, lab(String), visits, all }
    public enum Span: Equatable, Sendable { case latest, days(from: Int, to: Int, String), night, nightBefore }
    public let subject: Subject, span: Span
    /// "Am I sleeping better than before."
    public let compares: Bool

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    private static let lead = rx(#"^(?:(?:hey|ok|okay|so|and|jarvis|please|(?:can|could) you|tell me(?: (?:one|1|a|another|this) (?:thing|question))?|(?:one|quick|a quick) (?:thing|question)|do you know|(?:ask|check) vitalis)[,: ]+)+"#)
    /// "Whether my dentist visit is this week": a question, told as one.
    private static let whether = rx(#"^whether (my (?:[\w'-]+ ){1,4}?)(is|was|are|were) "#)
    /// "Any medicine I need to take tonight": what is on the list, and no advice to take it. "Should I" and "can I" are for others.
    private static let due = rx(#"^(?:(?:is|are) there |do i have )?(?:any|what|which)(?: other| more)? (?:medicines?|medications?|meds|tablets?|pills?|supplements?|doses?)(?: (?:that |which )?(?:i|do i|i've) (?:still )?(?:need|have|got|am supposed|'m supposed) to take| (?:is|are) due| due| left| pending| to take| for me)+(?: (?:for |at )?(?:today|tonight|now|tomorrow|night|this (?:morning|afternoon|evening)))*$"#)
    /// "Summarise my health, work and life in three lines."
    private static let sums = rx(#"^(?:summari[sz]e|sum up|(?:give me |show me )?(?:a |the )?(?:quick |short |brief )?(?:summary|overview) of|(?:give me |show me )?(?:a |the )?(?:quick |short |brief )?(?:summary|overview) on) (?:my |the )?((?:(?:health|sleep|fitness|work|life|tasks?|day|week|goals|family|money|and|my|also)[, ]*)+)(?: (?:in|for|from) (?:[\w-]+ ){0,3}?(?:lines?|sentences?|words|short|brief|week|today))?$"#)
    private static let asks = rx(#"^(?:how (?:much|many|long|often|well|did|was|has|have|is|are|am)|how's|when(?:'s| did| was| is| do| am| have)|what(?:'s| is| was| were| are| did| do| have| has| medic\w+| meds| tablets| pills| symptoms| appointments)|which|did i|have i|was i|am i (?:on|taking|sleeping|getting|due)|do i have|is my|are my|has my|show|list|read|my last|any|about my)\b"#)
    /// Advice, the world's facts and changes are for others.
    private static let not = rx(#"\b(?:should|shall|can|could i|need to|do i need|safe|healthy|normal|too (?:much|little|many|high|low)|why|okay to|ok to|mean|means|cause[sd]?|side effects?|interact\w*|remind\w*|reminders?|tasks?|cost|price)\b|\bhow (?:do|to|would)\b|\bwhat (?:helps|to do|if)\b"#)
    private static let mine = rx(#"\b(?:i|my|me|i've|i'm)\b|^(?:any|when's the next|what (?:medic|meds|symptoms))"#)
    private static let others = rx(#"\bmy (?:\w+ )?(?:mother|mom|mum|father|dad|parents?|wife|husband|partner|girlfriend|boyfriend|son|daughter|kids?|child|baby|brother|sister|friends?|boss|grand\w+|uncle|aunt|dog|cat)\b"#)
    private static let symptoms = rx(#"\b(headache|migraine|nausea|fever|cough|cramp|rash|heartburn|bloating|dizz\w+|fatigue|sore throat|(?:back|chest|knee|neck|joint|stomach|shoulder) ?(?:pain|ache)|toothache|symptom|pain|cold|flu)(?:es|s)?\b"#)
    private static let measures: [(NSRegularExpression, String)] = [(rx(#"\bweigh(?:t|ed)?\b"#), "weight"), (rx(#"\b(?:blood sugar|glucose|sugar level)\b"#), "glucose"), (rx(#"\b(?:heart rate|pulse)\b"#), "heart rate"), (rx(#"\b(?:my|body) temp(?:erature)?\b"#), "temperature"), (rx(#"\b(?:spo2|oxygen)\b"#), "oxygen")]
    private static let sleep = rx(#"\b(?:sleep(?:ing)?|slept)\b"#), bp = rx(#"\b(?:blood pressure|bp)\b"#), mood = rx(#"\b(?:mood|been feeling)\b"#), meals = rx(#"^(?:what|when|did|have|show|list)\b.*\b(?:i|my) (?:\w+ )?(?:eat|ate|eaten|meals?|breakfast|lunch|dinner)\b"#)
    private static let activity = rx(#"\b(?:exercis\w*|work(?:ed)? out|workouts?|gym|walk(?:ed|s)?|run|ran|swim|swam|yoga|cycl\w+|steps|active)\b"#), labs = rx(#"\b(hba1c|cholesterol|vitamin d|b12|tsh|h(?:a)?emoglobin|lab results?|blood tests?|lab reports?)\b"#)
    private static let took = rx(#"\b(?:did i (?:already )?(?:take|have)|have i (?:already )?(?:taken|had)|when did i (?:last )?take) (?:my |the |any |an? )*(.+?)(?: (?:already|yet|today|yesterday|this (?:morning|evening|afternoon|week)|last (?:night|week)|tonight))*$"#)
    private static let drug = rx(#"\b(?:take|taken|took|taking|medic\w+|meds?|tablets?|pills?|capsules?|syrups?|doses?|sprays?|drops|balm|gel)\b"#)
    private static let list = rx(#"\b(?:medicines?|medications?|meds|tablets|pills|supplements) (?:am i|do i|are|i'm|i am|on my|list)\b|\bmy (?:current )?(?:medicines?|medications?|meds|medicine list|tablets|pills)\b|\bam i taking\b"#)
    private static let visit = rx(#"\b(?:doctor'?s?|dentist'?s?|clinic|hospital|medical|health|physio\w*|check-?up|eye|cardiolog\w+|dermatolog\w+)(?: \w+)? (?:appointments?|visits?)\b|\b(?:next|see|seeing) (?:my |the |a )?(?:doctor|dentist|physio\w*|check-?up|cardiologist|dermatologist)\b|\bappointments?\b.*\b(?:in vitalis|doctor|dentist)\b"#)
    private static let general = rx(#"^(?:how(?:'s| is| has| was) my health(?: been)?|how have i been (?:health-?wise|doing health-?wise)|(?:what|which)(?: \w+)?(?: did i| have i| is| i)? (?:logged?|recorded?)(?: in| for)? ?(?:my )?(?:vitalis|health)?|(?:show|read|list|give me)(?: me)? (?:a |my )?health (?:log|summary|overview))\b"#)
    private static let latest = rx(#"\b(?:last|latest|most recent|recent|current(?:ly)?|now)\b"#), change = rx(#"\b(?:better|worse|more|less|improv\w*|going (?:up|down)|gone (?:up|down)|rising|falling|trend\w*|chang\w+|compared|than (?:before|last))\b"#)

    public static func parse(_ raw: String) -> HealthAsk? {
        guard raw.count <= 200 else { return nil }
        var s = raw.replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        s = lead.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "").lowercased()
        if s.hasPrefix("what about my ") { s = "about my " + s.dropFirst(14) }
        s = whether.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$2 $1")
        let when = span(s)
        if has(due, s) { return HealthAsk(subject: .medicines, span: when ?? .latest, compares: false) }
        if let part = sums.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).flatMap({ Range($0.range(at: 1), in: s) }).map({ s[$0] }), part.contains("health") || part.contains("fitness") { return HealthAsk(subject: .all, span: when ?? .days(from: -6, to: 0, "in the last seven days"), compares: false) }
        guard has(asks, s), !has(not, s), !has(others, s) else { return nil }
        func ask(_ x: Subject, _ y: Span? = nil) -> HealthAsk { HealthAsk(subject: x, span: y ?? when ?? .latest, compares: has(change, s)) }
        func first(_ r: NSRegularExpression) -> String? { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).flatMap { Range($0.range(at: 1), in: s) }.map { String(s[$0]) } }
        if has(general, s) { return ask(.all, when ?? .days(from: -6, to: 0, "in the last seven days")) }
        guard has(mine, s) else { return nil }
        if has(visit, s) { return ask(.visits) }
        if has(bp, s) { return ask(.pressure) }
        for (r, name) in measures where has(r, s) { return ask(.measure(name)) }
        if let l = first(labs) { return ask(.lab(l.hasPrefix("lab") || l.hasPrefix("blood") ? "" : l)) }
        // "How often have I had a headache": had, and not taken. "Cold medicine" is a medicine.
        if let x = first(symptoms), !has(drug, s) { return ask(.symptom(x == "symptom" ? "" : x)) }
        if let what = first(took), HealthCue.matches(s) { return ask(.taken(what)) }
        if has(list, s) { return ask(.medicines) }
        if has(sleep, s), !s.contains("asleep") { return ask(.sleep, s.contains("last night") ? .night : when ?? (s.hasPrefix("how did i sleep") || s.hasPrefix("how long did i sleep") ? .night : .days(from: -6, to: 0, "in the last seven days"))) }
        if let x = first(symptoms) { return ask(.symptom(x == "symptom" ? "" : x)) }
        if has(mood, s) { return ask(.mood, when ?? .days(from: -6, to: 0, "in the last seven days")) }
        if has(meals, s) { return ask(.meals, when ?? .days(from: 0, to: 0, "today")) }
        if has(activity, s), s.contains(" i ") || s.contains("my ") { return ask(.activity, when ?? (s.contains("last") ? .latest : .days(from: -6, to: 0, "in the last seven days"))) }
        return nil
    }
    /// What such a summary names besides health.
    public static func alsoSums(_ raw: String) -> (work: Bool, life: Bool) {
        let s = raw.lowercased()
        func said(_ p: String) -> Bool { s.range(of: "\\b(?:" + p + ")\\b", options: .regularExpression) != nil }
        guard said("summari[sz]e|sum up|summary|overview") else { return (false, false) }
        return (said("work|tasks?|goals|day"), said("life|family"))
    }
    /// "And the night before", "what about last week", right after such a question: the same thing for another time.
    private static let another = rx(#"^(?:and|what about|how about|and what about|and how about|aur|then)[, ]+(?:on |for |in )?(?:the )?((?:night|day) before(?: (?:last|that|yesterday))?|last night|yesterday|today|last (?:week|month|year)|(?:the )?week before(?: that)?|this (?:week|month|year)|(?:the )?last \d{1,3} days)$"#)
    public static func next(_ raw: String, after question: String) -> HealthAsk? {
        let s = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        guard let m = another.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s), let last = parse(question), last.subject != .medicines, last.subject != .visits else { return nil }
        let words = String(s[r]), nights = last.subject == .sleep
        let span: Span? = words.hasPrefix("night before") ? .nightBefore
            : words.hasPrefix("day before") ? (nights && last.span == .night ? .nightBefore : self.span("day before yesterday")) : words.contains("week before") ? self.span("last week") : self.span(words)
        return span.map { HealthAsk(subject: last.subject, span: $0, compares: false) }
    }
    /// Whole days counted from today.
    static func span(_ s: String) -> Span? {
        func n(_ p: String) -> Int? { s.range(of: p, options: .regularExpression).flatMap { Int(s[$0].filter(\.isNumber)) } }
        if s.contains("night before last") { return .nightBefore }
        if s.contains("last night") { return .night }
        if s.contains("day before yesterday") { return .days(from: -2, to: -2, "the day before yesterday") }
        if s.contains("yesterday") { return .days(from: -1, to: -1, "yesterday") }
        if s.range(of: #"\b(?:today|tonight|this (?:morning|afternoon|evening))\b"#, options: .regularExpression) != nil { return .days(from: 0, to: 0, "today") }
        if let d = n(#"\b\d{1,3} days\b"#), d > 0 { return .days(from: 1 - d, to: 0, "in the last \(d) days") }
        if s.contains("last week") { return .days(from: -13, to: -7, "in the week before this one") }
        if s.contains("last month") { return .days(from: -59, to: -30, "in the month before this one") }
        if s.contains("week") || s.contains("lately") || s.contains("recently") || s.contains("these days") { return .days(from: -6, to: 0, "in the last seven days") }
        if s.contains("month") { return .days(from: -29, to: 0, "in the last thirty days") }
        if s.contains("year") { return .days(from: -364, to: 0, "in the last year") }
        return nil
    }
}

/// The answer: what is said, and the entries for the screen.
public struct HealthAnswer: Equatable, Sendable {
    public let said: String, shown: [String]

    public static func make(_ q: HealthAsk, _ r: VitalisLog.Records, now: Date, zone: TimeZone) -> HealthAnswer {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let today = cal.startOfDay(for: now)
        func num(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
        func day(_ d: Date) -> String {
            let n = cal.dateComponents([.day], from: today, to: cal.startOfDay(for: d)).day ?? 0
            if n == 0 { return "today" }; if n == -1 { return "yesterday" }; if n == 1 { return "tomorrow" }
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = abs(n) < 7 ? "EEEE" : cal.component(.year, from: d) == cal.component(.year, from: now) ? "d MMMM" : "d MMMM yyyy"
            return (n < 0 && n > -7 ? "last " : "on ") + f.string(from: d)
        }
        func clock(_ d: Date) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "h:mm a"; return f.string(from: d).replacingOccurrences(of: ":00", with: "") }
        func when(_ d: Date) -> String { "\(day(d)) at \(clock(d))" }
        func inside(_ e: VitalisLog.Entry) -> Bool {
            guard e.at <= now else { return false }
            switch q.span {
            case .latest: return true
            // "Last night" is logged at ten in the evening or on the morning after.
            case .night: return e.at >= today.addingTimeInterval(-6 * 3600)
            case .nightBefore: return e.at >= today.addingTimeInterval(-30 * 3600) && e.at < today.addingTimeInterval(-6 * 3600)
            case .days(let a, let b, _): return e.at >= cal.date(byAdding: .day, value: a, to: today)! && e.at < cal.date(byAdding: .day, value: b + 1, to: today)!
            }
        }
        let words = { () -> String in switch q.span { case .latest: ""; case .night: " for last night"; case .nightBefore: " for the night before last"; case .days(_, _, let w): " \(w)" } }()
        func what(_ e: VitalisLog.Entry) -> String {
            switch e.kind {
            case "measurement": return e.fields["systolic"].map { "blood pressure \($0) over \(e.fields["diastolic"] ?? "?")" } ?? [e.fields["measure"], e.value.map(num), e.unit].compactMap { $0 }.joined(separator: " ")
            case "sleep": return "slept \(e.value.map(num) ?? "?") hours"
            case "mood": return "mood " + (e.fields["mood"] ?? "")
            case "medication_taken": return "took " + [e.fields["name"], e.fields["dose"]].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            case "symptom": return (e.fields["symptom"] ?? e.text) + (e.value.map { ", \(num($0)) out of 10" } ?? "")
            case "activity": return (e.fields["activity"] ?? e.text) + (e.value.map { ", \(num($0)) minutes" } ?? "")
            case "meal": return e.fields["meal"] ?? e.text
            case "lab": return [e.fields["test"], e.fields["value_as_printed"], e.unit].compactMap { $0 }.joined(separator: " ")
            default: return e.fields["text"] ?? e.text
            }
        }
        func list(_ l: [String]) -> String { l.count < 2 ? l.first ?? "" : l.dropLast().joined(separator: ", ") + " and " + l.last! }
        func done(_ s: String, _ l: [VitalisLog.Entry] = []) -> HealthAnswer { HealthAnswer(said: s, shown: l.count > 1 ? l.prefix(30).map { "\(when($0.at)): \(what($0))" } : []) }
        func none(_ thing: String) -> HealthAnswer { done("Vitalis has no \(thing) logged\(words).") }
        func of(_ kind: String, _ holds: (VitalisLog.Entry) -> Bool = { _ in true }) -> [VitalisLog.Entry] { r.entries.filter { $0.kind == kind && inside($0) && holds($0) } }
        func mean(_ v: [Double]) -> Double { v.reduce(0, +) / Double(max(1, v.count)) }
        func times(_ n: Int) -> String { n == 1 ? "once" : n == 2 ? "twice" : "\(n) times" }
        func stem(_ s: String) -> String { let l = s.lowercased(); return l.count > 4 && l.hasSuffix("s") ? String(l.dropLast()) : l }
        /// The same number of days before, for "better than before".
        func before(_ kind: String, _ pick: (VitalisLog.Entry) -> Double?) -> Double? {
            guard q.compares, case .days(let a, let b, _) = q.span else { return nil }
            let n = b - a + 1, from = cal.date(byAdding: .day, value: a - n, to: today)!, to = cal.date(byAdding: .day, value: a, to: today)!
            let v = r.entries.filter { $0.kind == kind && $0.at >= from && $0.at < to }.compactMap(pick)
            return v.isEmpty ? nil : mean(v)
        }

        switch q.subject {
        case .sleep:
            let l = of("sleep") { $0.value != nil }
            guard let f = l.first, let v = f.value else { return none("sleep") }
            if q.span == .nightBefore { return done("You slept \(num(v)) hours the night before last.") }
            if q.span == .night || q.span == .latest || l.count == 1 { return done(q.span == .night ? "You slept \(num(v)) hours last night." : "You logged \(num(v)) hours of sleep \(day(f.at)).") }
            let all = l.compactMap(\.value), low = l.min { $0.value! < $1.value! }!, high = l.max { $0.value! < $1.value! }!
            var s = "You slept \(num(mean(all))) hours a night on average\(words), over \(l.count) entries."
            if low.value != high.value { s += " The shortest was \(num(low.value!)) hours \(day(low.at)), the longest \(num(high.value!)) \(day(high.at))." }
            if let b = before("sleep", \.value) { s += " In the same time before it was \(num(b))." }
            return done(s, l)
        case .pressure:
            let l = of("measurement") { $0.fields["systolic"] != nil }
            guard let f = l.first else { return none("blood pressure") }
            let one = "\(f.fields["systolic"]!) over \(f.fields["diastolic"] ?? "?")"
            guard q.span != .latest, l.count > 1 else { return done("Your last blood pressure was \(one), \(when(f.at)).", q.span == .latest ? Array(l.prefix(10)) : l) }
            let hi = l.compactMap { Double($0.fields["systolic"]!) }, lo = l.compactMap { Double($0.fields["diastolic"] ?? "") }
            return done("You logged \(l.count) readings\(words), \(num(mean(hi).rounded())) over \(num(mean(lo).rounded())) on average. The last was \(one), \(when(f.at)).", l)
        case .measure(let name):
            let key = name.components(separatedBy: " ")[0]
            let l = of("measurement") { ($0.fields["measure"] ?? "").lowercased().contains(key) && $0.value != nil }
            guard let f = l.first else { return none(name) }
            var s = "Your last \(name) was \(num(f.value!)) \(f.unit)".trimmingCharacters(in: .whitespaces) + ", \(when(f.at))."
            if l.count > 1, q.span != .latest || q.compares, let o = l.last { s += o.value == f.value ? " It was the same \(day(o.at))." : " It was \(num(o.value!)) \(day(o.at))." }
            return done(s, q.span == .latest ? Array(l.prefix(10)) : l)
        case .mood:
            let l = of("mood"); guard let f = l.first else { return none("mood") }
            return done(l.count == 1 ? "You logged your mood \(times(1))\(words): \(f.fields["mood"] ?? f.text), \(day(f.at))." : "You logged your mood \(times(l.count))\(words). Newest first: \(list(l.prefix(3).map { "\($0.fields["mood"] ?? $0.text) \(day($0.at))" })).", l)
        case .meals:
            let l = of("meal"); if l.isEmpty { return none("meals") }
            return done("You logged \(list(l.prefix(4).reversed().map { "\(what($0)) \(q.span == .days(from: 0, to: 0, "today") ? "at \(clock($0.at))" : when($0.at))" })).", l)
        case .activity:
            let l = of("activity"); guard let f = l.first else { return none("exercise") }
            if q.span == .latest || l.count == 1 { return done("Your last logged exercise was \(what(f)), \(when(f.at)).") }
            let min = l.compactMap(\.value).reduce(0, +)
            return done("You logged exercise \(times(l.count))\(words)\(min > 0 ? ", \(num(min)) minutes in all" : ""). The last was \(what(f)), \(day(f.at)).", l)
        case .symptom(let s):
            let l = of("symptom") { s.isEmpty || (($0.fields["symptom"] ?? "") + " " + $0.text).lowercased().contains(stem(s)) }
            guard let f = l.first else { return none(s.isEmpty ? "symptoms" : s) }
            if q.span == .latest { return done("The last \(s.isEmpty ? "symptom" : s) you logged was \(when(f.at))\(s.isEmpty ? ": \(what(f))" : f.value.map { ", \(num($0)) out of 10" } ?? "").", Array(l.prefix(10))) }
            return done("You logged \(s.isEmpty ? "symptoms" : s) \(times(l.count))\(words). The last was \(what(f)), \(when(f.at)).", l)
        case .taken(let name):
            let any = ["medicine", "medicines", "medication", "med", "meds", "tablet", "tablets", "pill", "pills"].contains(name)
            let l = r.entries.filter { e in e.kind == "medication_taken" && e.at <= now && (any || stem(e.fields["name"] ?? e.text).contains(stem(name)) || stem(e.text).contains(stem(name))) }
            let span = q.span == .latest ? HealthAsk.Span.days(from: 0, to: 0, "today") : q.span, here = HealthAsk(subject: q.subject, span: span, compares: false)
            let hits = l.filter { e in if case .days(let a, let b, _) = here.span { return e.at >= cal.date(byAdding: .day, value: a, to: today)! && e.at < cal.date(byAdding: .day, value: b + 1, to: today)! }; return inside(e) }
            if let f = hits.first { return done("Yes, Vitalis has it: you \(what(f)) \(when(f.at)).", hits) }
            // Nobody may take a dose again because an entry is missing.
            return done("Vitalis has no entry for \(any ? "a medicine" : name)\(q.span == .latest ? " today" : words). That does not mean you did not take it." + (l.first.map { " The last entry is from \(when($0.at))." } ?? ""))
        case .medicines:
            if r.medicines.isEmpty { return done("There is no medicine on your list in Vitalis.") }
            let l = r.medicines.map { m in [m.name, m.schedule].filter { !$0.isEmpty }.joined(separator: " ") + (m.times.isEmpty ? "" : " at \(list(m.times))") }
            return HealthAnswer(said: "Your list in Vitalis has \(l.count) medicine\(l.count == 1 ? "" : "s"): \(list(Array(l.prefix(4))))\(l.count > 4 ? ", and \(l.count - 4) more" : ""). The doses are in Vitalis.", shown: l.count > 4 ? l : [])
        case .lab(let test):
            let l = of("lab") { test.isEmpty || ($0.fields["test"] ?? $0.text).lowercased().contains(test) }
            guard let f = l.first else { return none(test.isEmpty ? "lab results" : test) }
            return done("Your last \(test.isEmpty ? "lab result" : "result") was \(what(f)), \(day(f.at)).", Array(l.prefix(15)))
        case .visits:
            let l = r.visits.filter { $0.at >= now }
            guard let f = l.first else { return done("Vitalis has no appointment coming up.") }
            return HealthAnswer(said: "Your next appointment is \(f.title), \(when(f.at))." + (l.count > 1 ? " After that, \(l[1].title) \(day(l[1].at))." : ""), shown: l.count > 2 ? l.map { "\(when($0.at)): \($0.title)" } : [])
        case .all:
            let l = r.entries.filter(inside); if l.isEmpty { return done("Nothing is logged in Vitalis\(words).") }
            var parts: [String] = []
            let nights = l.filter { $0.kind == "sleep" }.compactMap(\.value)
            if !nights.isEmpty { parts.append("\(num(mean(nights))) hours of sleep on average") }
            if let p = l.first(where: { $0.fields["systolic"] != nil }) { parts.append(what(p)) }
            let moves = l.filter { $0.kind == "activity" }.count; if moves > 0 { parts.append("exercise \(times(moves))") }
            let bad = l.filter { $0.kind == "symptom" }; if let b = bad.first { parts.append("\(bad.count == 1 ? "one symptom" : "\(bad.count) symptoms"), the last \(b.fields["symptom"] ?? b.text)") }
            return done(parts.isEmpty ? "You logged \(l.count) \(l.count == 1 ? "thing" : "things")\(words)." : "From your log\(words): \(list(parts)).", l)
        }
    }
}
