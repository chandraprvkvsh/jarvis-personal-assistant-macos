import Foundation
import JarvisCore

/// "No, I meant Rahul", "make it Friday", "delete that": a sentence that only makes sense after another one. Rules only.
enum Correction: Equatable {
    case undo
    /// "delete it", "that was wrong", "don't save that"
    case drop
    /// "that's done", "mark it done"
    case finished
    /// An explicit correction: "I meant X", "change it to X". Free text counts.
    case to(String, explicit: Bool, move: Bool)
    /// "not Ravi, Rahul"
    case swap(old: String, new: String)

    private static let no = #"(?:(?:no|nope|sorry|wait|oops|actually|hmm|hang on|hold on|my mistake|correction|nahi+n?|arre)[,. ]+)+"#
    private static let it = #"(?:it|that|this|them|that one|this one|the last one|the last (?:thing|entry))"#
    private static let undoRx = Rx("^(?:" + no + ")?(?:undo(?: " + it + "| (?:the|my) last change| what you just did)?|take (?:that|it) back|scratch that|revert (?:that|it))$")
    private static let dropRx = Rx("^(?:" + no + ")?(?:(?:delete|remove|erase|scrap|discard|cancel) " + it + #"|(?:that|this|it)(?:'s| is| was) (?:wrong|a mistake|not right|not what i said)|(?:don't|do not) (?:save|log|keep|record|add) (?:that|it|this)|i (?:didn't|did not|never) say that)$"#)
    private static let doneRx = Rx("^(?:mark " + it + " (?:as )?(?:done|complete|completed|finished)|(?:that one|this one|it|that)(?:'s| is) (?:done|finished|complete))$")
    private static let swaps = [Rx("^(?:" + no + #")?(?:i (?:said|meant) )?not (.+?)(?:,| but| i (?:said|meant)) (?:but |i (?:said|meant) )?(.+)$"#)], swapBack = Rx("^(?:" + no + #")?(?:i (?:said|meant)|it(?:'s| is| was)|make it) (.+?),? not (.+)$"#)
    /// "No, five, not nine", "ping, not pin"
    private static let swapShort = [Rx("^" + no + #"([^,]{1,40}),? not (?:at |on |for )?([^,]{1,40})$"#), Rx(#"^([\w']+), not ([\w']+)$"#)]
    private static let meant = Rx("^(?:" + no + #")?(?:i (?:meant|mean|said)|(?:it|that) should (?:be|have been|say)|it's supposed to be|correction:?) (?:to say )?(.+)$"#)
    private static let make = Rx("^(?:" + no + ")?(make|change|correct|fix|set|update|move|push|shift|postpone|reschedule|bump|delay|put) " + it + #" (?:back )?(?:to |for |at |until |till |by |on )?(.+)$"#)
    private static let was = Rx("^(?:" + no + ")?(?:it|that)(?:'s| is| was) (?:actually |for |on )?(.+)$")
    private static let bare = Rx("^" + no + "(?:to |for )?(.+)$")

    /// The name of another reminder, whose time is meant.
    static let sameAs = Rx(#"^(?:the )?same (?:time|hour) as (?:the |my |our )?(.+)$"#)

    /// `t` without name, politeness and end punctuation.
    static func parse(_ t: String) -> Correction? {
        if undoRx.matches(t) { return .undo }
        if dropRx.matches(t) { return .drop }
        if doneRx.matches(t) { return .finished }
        if let g = swaps[0].groups(t), let a = g[1], let b = g[2] { return .swap(old: a, new: b) }
        if let g = swapBack.groups(t), let b = g[1], let a = g[2] { return .swap(old: a, new: b) }
        if let g = swapShort[0].groups(t) ?? swapShort[1].groups(t), let b = g[1], let a = g[2], t.contains(", not ") || NewTime.isHourOrDay(a) && NewTime.isHourOrDay(b), b.split(separator: " ").count <= 3 { return .swap(old: a, new: b) }
        if let g = meant.groups(t), let x = g[1] { return .to(x, explicit: true, move: false) }
        if let g = make.groups(t), let v = g[1]?.lowercased(), let x = g[2] { return .to(x, explicit: true, move: ["move", "push", "shift", "postpone", "reschedule", "bump", "delay"].contains(v)) }
        if let g = was.groups(t), let x = g[1] { return .to(x, explicit: false, move: false) }
        if let g = bare.groups(t), let x = g[1] { return .to(x, explicit: false, move: false) }
        return nil
    }
    /// What follows "no, " or "actually, ", when that is a request of its own.
    static func remainder(_ t: String) -> String? { bare.groups(t)?[1] }
}

/// A new time said for something that already has one: what was not said stays as it was.
struct NewTime {
    static let hasDay = Rx(#"\b\d{1,2}(?:st|nd|rd|th)\b|\b(?:aaj|kal|parso|(?:som|mangal|budh|guru|brihaspati|veer|shukra?|shani|ravi|it)[vw]a+r|today|tomorrow|tmrw|tonight|(?:mon|tues|wednes|thurs|fri|satur|sun)day|week|weekend|month|january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept?|oct|nov|dec|\d{1,2}(?:st|nd|rd|th)|end of (?:the )?(?:day|week)|in \S+ (?:minutes?|mins?|hours?|days?|weeks?))\b"#)
    static let sameTime = Rx(#"[, ]*\b(?:(?:at|for) )?(?:(?:the )?same (?:time|hour)|(?:time|samay) (?:wahi|vahi|same)|(?:wahi|vahi|usi) (?:time|samay)(?: (?:pe|par))?)(?: rakh\w*)?\b"#)
    static let shift = Rx(#"^(\d+|an?|half an|two|three|four|five|ten|fifteen|twenty|thirty) (minutes?|mins?|hours?|days?|weeks?) (later|earlier)$"#)

    private static let halfSaid = Rx(#"[ap]\.?m\b|\b(?:morning|afternoon|evening|night|noon|midday|midnight|subah|dopahar|shaam|raat|1[3-9]:\d\d|2[0-3]:\d\d|0\d:\d\d)\b|\bin \d"#)
    private static let dayHour = Rx(#"\b(today|tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)day) (?=(?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)(?: (?:fifteen|thirty|forty[- ]five|o'?clock|[ap]m|in the (?:morning|afternoon|evening)))?$)"#)

    static func isHourOrDay(_ s: String) -> Bool { Rx(#"^(?:at |on )?(?:\d{1,2}(?::\d\d)?(?: ?[ap]m)?|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|today|tomorrow|tonight|(?:mon|tues|wednes|thurs|fri|satur|sun)day)$"#).matches(s) }
    private static let byLength = Rx(#"^(?:(back|forward|earlier|later|ahead|up) )?(?:by )?(?:about |another )?(.+?)(?: (back|forward|earlier|later|sooner|ahead|baad|pehle))?$"#), more = Rx(#"\b(?:more|extra|aur) (?=(?:minutes?|mins?|hours?|days?|weeks?|din|ghant\w*|hafte)\b)"#)
    private static let sooner = Rx(#"\b(?:bring|earlier|sooner|prepone|pehle)\b"#), further = Rx(#"\b(?:push|delay|postpone|later|back|baad|extend)\b"#)
    /// "Back by an hour", "two hours later", "by half an hour" with a sentence that says which way. nil: no length, or it does not say.
    static func moved(_ words: String, in sentence: String?) -> Double? {
        let plain = more.removing(from: words.lowercased(), with: "")
        guard let g = byLength.groups(plain), let l = g[2], let n = TimeResolver.seconds(ofLength: l) else { return nil }
        let way = [g[1], g[3]].compactMap { $0 }.joined(separator: " ") + " " + (plain == words.lowercased() ? "" : "later ") + (sentence ?? "")
        // "Bring it forward" is sooner; "push it forward" may be either.
        if sooner.matches(way) { return further.matches(way) && g[3] == nil && g[1] == nil ? nil : -n }
        return further.matches(way) ? n : nil
    }
    /// nil = the words are not a time, or not only a time.
    static func resolve(_ words: String, old: Date?, now: Date, resolver: TimeResolver, in sentence: String? = nil) -> Date? {
        // "Friday, same time": the time of day it has.
        var words = words
        if old != nil { let day = sameTime.removing(from: words); if day != words { 
            // "Two more days, same time": from the time it has, not from now.
            if let old, !hasDay.matches(day), let n = moved(Rx(#"^in "#).removing(from: day.lowercased(), with: ""), in: sentence) { return old.addingTimeInterval(n) }
            guard hasDay.matches(day) else { return nil }; words = day } }
        let cal = resolver.calendar, l = Self.dayHour.removing(from: words.lowercased(), with: "$1 at ")      // "Thursday seven thirty"
        if let g = shift.groups(l), let old, let n = TimeResolver.amountValue(g[1] ?? "") {
            let unit = g[2] ?? "", secs: Double = unit.hasPrefix("min") ? 60 : unit.hasPrefix("h") ? 3600 : unit.hasPrefix("d") ? 86400 : 604800
            return old.addingTimeInterval((g[3] == "later" ? 1 : -1) * n * secs)
        }
        if let old, resolver.extract(from: l).whenText == nil, let n = moved(l, in: sentence) { return old.addingTimeInterval(n) }
        let bareHour = l.range(of: #"^\d{1,2}(?:[:.]\d{2})?$"#, options: .regularExpression) != nil
        let text = bareHour || Rx(#"^(?:five|six|seven|eight|nine|ten|eleven|twelve|one|two|three|four|half|quarter)\b(?! (?:an? |of an )?(?:hours?|minutes?|mins?|days?|weeks?)\b)"#).matches(l) ? "at " + l : l
        let ex = resolver.extract(from: text)
        guard let when = ex.whenText, ex.rest.isEmpty || ex.rest == text, let r = resolver.resolve(when, now: now, in: sentence) ?? resolver.resolve(text, now: now, in: sentence) else { return nil }
        guard ex.rest.isEmpty else { return nil }
        guard let old else { return r.date }
        let day = hasDay.matches(l)
        if day, r.explicitTime || l.contains("tonight") || l.contains("end of") { return r.date }
        let timeFrom = day ? old : r.date, dayFrom = day ? r.date : old
        var c = cal.dateComponents([.hour, .minute], from: timeFrom)
        // "No, 9:15" for something at eight in the morning is the morning too, whatever the time is now.
        if !day, let h = c.hour, !halfSaid.matches(l) {
            let other = (h + 12) % 24, was = cal.component(.hour, from: old)
            if (7..<22).contains(other), abs(other - was) < abs(h - was) { c.hour = other }
        }
        return cal.date(bySettingHour: c.hour ?? 9, minute: c.minute ?? 0, second: 0, of: dayFrom)
    }
}
