import Foundation

/// Entries and answers in words that can be read out. All of it is written here, none by a model.
public struct LogWords: Sendable {
    let zone: TimeZone, now: Date
    public init(zone: TimeZone, now: Date) { self.zone = zone; self.now = now }

    static let names = ["work.deep": "deep work", "work.meeting": "meetings", "work.other": "other work", "work.total": "work", "work.*": "work",
        "exercise.run": "a run", "exercise.gym": "gym", "exercise.walk": "a walk", "exercise.cycle": "cycling", "exercise.swim": "a swim", "exercise.yoga": "yoga", "exercise.sport": "sport", "exercise.none": "no exercise", "exercise.*": "exercise",
        "food.meal": "a meal", "food.junk": "junk food", "food.sugar": "sweets", "food.skipped_meal": "a skipped meal", "drink.water": "water", "drink.alcohol": "alcohol", "drink.caffeine": "caffeine",
        "sleep.duration": "sleep", "sleep.bedtime": "bedtime", "sleep.wake": "waking up", "sleep.quality": "sleep quality", "health.symptom": "a symptom", "health.measurement": "a measurement", "health.weight": "weight", "health.med": "medication",
        "rel.partner_time": "time with your partner", "rel.family_time": "family time", "rel.friends_time": "time with friends", "rel.conflict": "an argument",
        "habit.screen_time": "screen time", "habit.meditation": "meditation", "habit.reading": "reading", "habit.journal": "journaling", "habit.smoking": "smoking", "startup.action": "startup work", "errand.done": "an errand", "spend": "spending"]
    public static func name(_ type: String) -> String { names[type] ?? String(type.split(separator: ".").last ?? "an entry").replacingOccurrences(of: "_", with: " ") }

    /// Without "a".
    public static func bare(_ type: String) -> String { name(type).replacingOccurrences(of: #"^an? "#, with: "", options: .regularExpression) }

    public func entry(_ e: LogEntry) -> String {
        let j = e.json, a = j["attrs"]
        var t = e.type == "habit.custom" ? a["name"].string ?? "a habit" : e.type == "startup.action" ? a["kind"].string ?? "startup work" : Self.name(e.type)
        if e.type == "errand.done", let x = a["item"].string { t = x }
        if e.type == "habit.custom", let x = a["kind"].string { t += ", \(x)" }
        if let x = a["slot"].string { t = e.type == "food.skipped_meal" ? "skipped \(x)" : x }
        if let x = a["contact"].string { t += " with \(x)" }
        if e.type.hasPrefix("work"), let x = a["topic"].string, x.split(separator: " ").count < 5 { t += " on \(x)" }
        if e.type.hasPrefix("food") || e.type.hasPrefix("drink") || e.type == "health.symptom", let x = a["item"].string ?? a["symptom"].string ?? a["label"].string, !t.contains(x) { t += ", \(x)" }
        if let x = a["word"].string { t += ", \(x)" } else if let q = j["qty"].number, let u = j["unit"].string { t += ", " + (j["approx"].bool ? "about " : "") + Self.amount(q, u) }
        if j["unit"].string != "min", let m = a["minutes"].number { t += " in " + Self.minutes(m) }
        if let x = j["at"].string ?? a["at"].string { t += " at \(x.replacingOccurrences(of: ":", with: "."))" }
        return Self.clean(t)
    }
    /// "a run, 5 km, and deep work on deck, 4 hours, for today"
    public func entries(_ l: [LogEntry]) -> String {
        let days = Set(l.map(\.date))
        if days.count == 1, let d = days.first { return Self.join(l.map(entry)) + ", for \(day(d))" }
        return Self.join(l.map { entry($0) + " (\(day($0.date)))" })
    }

    public static func join(_ l: [String]) -> String { l.count < 2 ? l.first ?? "" : l.dropLast().joined(separator: "; ") + (l.count > 2 ? "; and " : " and ") + l[l.count - 1] }
    static func amount(_ q: Double, _ unit: String) -> String {
        let n = plain(q)
        switch unit {
        case "min": return minutes(q)
        case "count": return "\(n) times"
        case "rating": return "\(n) of 5"
        case "drinks", "cups", "glasses": return n + " " + (q == 1 ? String(unit.dropLast(unit == "glasses" ? 2 : 1)) : unit)
        case "l": return n + (q == 1 ? " litre" : " litres")
        case "inr": return n + " rupees"
        default: return n + " " + unit
        }
    }
    public static func plain(_ q: Double) -> String { q == q.rounded() ? String(Int(q)) : String(format: "%g", (q * 100).rounded() / 100) }
    static func minutes(_ m: Double) -> String {
        let h = Int(m) / 60, r = Int(m) % 60
        // The way it is said, and the way the user gave it.
        let small = ["two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
        if r == 30, h == 1 { return "an hour and a half" }
        if r == 30, h > 1, h < 13 { return small[h - 2] + " and a half hours" }
        let a = h == 0 ? nil : h == 1 ? "1 hour" : "\(h) hours", b = r == 0 && h > 0 ? nil : r == 1 ? "1 minute" : "\(r) minutes"
        return [a, b].compactMap { $0 }.joined(separator: " ")
    }
    /// Stored words are the user's own, but they may have come in through a microphone: one short line, nothing that looks like markup or a link.
    static func clean(_ s: String) -> String { line(s) }
    public static func line(_ s: String) -> String {
        let t = s.unicodeScalars.map { u in [.control, .format, .lineSeparator, .paragraphSeparator].contains(u.properties.generalCategory) || "<>{}[]|`".unicodeScalars.contains(u) ? " " : String(u) }.joined()
        return String(t.replacingOccurrences(of: "://", with: " ").prefix(120))
    }

    public func day(_ iso: String) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: iso) else { return iso }
        switch cal.dateComponents([.day], from: d, to: cal.startOfDay(for: now)).day {
        case 0?: return "today"
        case 1?: return "yesterday"
        case let n? where n > 1 && n < 7: f.dateFormat = "EEEE"; return f.string(from: d)
        default: f.dateFormat = "d MMMM"; return f.string(from: d)
        }
    }

    // MARK: answers

    /// Types in it that are health. A scorecard may hold any rule, so it counts as one.
    public static func isHealth(_ q: JSON) -> Bool {
        if q["metric"].string == "scorecard" { return true }
        if q["parts"].list.contains(where: isHealth) { return true }
        let t = q["type"].string ?? ""
        return ["food", "drink", "sleep", "mood", "energy", "health"].contains { t == $0 || t.hasPrefix($0 + ".") } || t == "habit.smoking" || t == "*" || t.isEmpty && q["parts"].list.isEmpty
    }

    public func answer(_ q: JSON, _ r: JSON) -> String {
        if !r["parts"].list.isEmpty { return zip(q["parts"].list, r["parts"].list).map { answer($0, $1) }.joined(separator: " ") }
        let name = Self.name(q["type"].string ?? ""), text = r["text"].string ?? "Not logged."
        switch r["metric"].string {
        case "days", "count_days", "days_where":
            let d = r["dates"].strings
            guard !d.isEmpty else { return "No day with \(name) is logged for that time." }
            let km = r["total_km"].number.map { $0 > 0 ? " \(Self.plain($0)) km in all." : "" } ?? ""
            return "\(d.count) \(d.count == 1 ? "day" : "days") with \(name): \(dates(d)).\(km)"
        case "last":
            guard let d = r["date"].string else { return "No \(Self.bare(q["type"].string ?? "")) is logged." }
            return "The last \(Self.bare(q["type"].string ?? "")) in the log: \(day(d))" + (r["qty"].number.flatMap { n in r["unit"].string.map { ", " + Self.amount(n, $0) } } ?? "") + "."
        case "scorecard": return tidy(text)
        case "sum" where r["logged_days"].number == 0: return "Nothing is logged for that time."
        default: return name.prefix(1).uppercased() + name.dropFirst() + ": " + tidy(text.prefix(1).lowercased() + text.dropFirst())
        }
    }
    /// The lines of a scorecard: those that may be said aloud, and how many are about food, drink, sleep and the like.
    public func scores(_ r: JSON) -> (general: [String], health: Int) {
        let l = r["scorecard"].list, mine = l.filter { !Self.isHealth(.object(["type": $0["type"]])) }
        return (mine.compactMap { $0["text"].string.map { tidy($0).trimmingCharacters(in: CharacterSet(charactersIn: ". ")) + "." } }, l.count - mine.count)
    }

    private func dates(_ iso: [String]) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = zone; f.dateFormat = "yyyy-MM-dd"
        let d = iso.compactMap(f.date)
        f.dateFormat = "MMMM"; let months = d.map(f.string), last = months.last
        f.dateFormat = "d"
        return Self.commas(zip(d, months).map { months.allSatisfy { $0 == last } ? f.string(from: $0) : "\(f.string(from: $0)) \($1)" }) + (months.allSatisfy { $0 == last } ? " " + (last ?? "") : "")
    }
    static func commas(_ l: [String]) -> String { l.count < 2 ? l.first ?? "" : l.dropLast().joined(separator: ", ") + " and " + l[l.count - 1] }

    /// lifelog's own sentences, with days and hours the way they are said.
    func tidy(_ s: String) -> String {
        var t = Self.sub(#"\b\d{4}-\d\d-\d\d\b"#, s) { day($0[0]) }
        t = Self.sub(#"\b(\d+) h (\d+) min\b"#, t) { Self.minutes((Double($0[1]) ?? 0) * 60 + (Double($0[2]) ?? 0)) }
        t = Self.sub(#"\b(\d+(?:\.\d+)?) h\b"#, t) { $0[1] == "1" ? "1 hour" : $0[1] + " hours" }
        t = Self.sub(#"\b(\d+) min\b"#, t) { Self.minutes(Double($0[1]) ?? 0) }
        return Self.sub(#"; (\d+) not logged"#, t) { $0[1] == "0" ? "" : "; nothing logged on \($0[1]) of the days" }
    }
    private static func sub(_ p: String, _ s: String, _ f: ([String]) -> String) -> String {
        let ns = s as NSString; var out = "", at = 0
        for m in try! NSRegularExpression(pattern: p).matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: at, length: m.range.location - at)) + f((0..<m.numberOfRanges).map { ns.substring(with: m.range(at: $0)) })
            at = m.range.location + m.range.length
        }
        return out + ns.substring(from: at)
    }
}
