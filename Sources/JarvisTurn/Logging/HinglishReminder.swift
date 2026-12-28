import Foundation
import JarvisCore
import KitAdvice

/// "Kal subah 9 baje yaad dilana ki deck bhejna hai." The time words of this Mac's own resolver are English, and a time a model translated is
/// not taken as said, so these are read by the shared rules instead. No model.
public enum HinglishReminder {
    public struct Found: Equatable, Sendable { public var title: String; public var due: Date?; public var isHealth: Bool }

    private static let time = #"(?:baje|ghant[ae]|minute (?:mein|me|baad)|din baad|subah|shaam|dopahar|raat|parso|kal)"#
    private static let cue = Rx(#"\byaad (?:dil\w*|rakh\w*|kar(?:a|wa)\w*)\b|\breminder (?:laga|daal|set kar)\w*\b|\bremind me\b.*\b"# + time + #"\b|\b"# + time + #"\b.*\bremind me\b"#)
    private static let days = Rx(#"\b(\d+|ek|do|teen|char|paanch|chhe|saat) din baad\b"#), numbers = ["ek": 1, "do": 2, "teen": 3, "char": 4, "paanch": 5, "chhe": 6, "saat": 7]
    private static let fraction = Rx(#"\b(?:(sava|sawa|saadhe|sadhe|saade|sade|paune|pone) (?=\S+ baje\b)|(dedh|ded|dhai|dhaai|adhai) baje\b)"#)
    private static let bajes = Rx(#"\bbaje\b"#)
    private static let keep = Rx(#"\byaad rakh"#)

    public static func parse(_ raw: String, now: Date, timeZone: TimeZone) -> Found? {
        guard raw.count <= 300, cue.matches(raw) else { return nil }
        // The shared rules know whole hours only: "sawa paanch baje" is read as five, and the quarter is put on afterwards.
        var raw = TakenBack.times(in: raw), extra = 0.0
        if let g = Self.fraction.groups(raw), let w = g[1]?.lowercased() {
            extra = w.hasPrefix("sa") && w.hasSuffix("a") ? 900 : w.hasPrefix("p") ? -900 : 1800
            raw = Self.fraction.removing(from: raw, with: w.hasPrefix("d") && !w.hasPrefix("dh") ? "ek baje" : w.contains("hai") || w.contains("haa") ? "do baje" : "")
        }
        let v = IntentClassifier(router: nil, clock: { WallClock(date: now, timeZone: timeZone) }).decideRules(raw)
        guard v.kind == .REMIND, var title = v.args["title"]?.string else { return nil }
        // "Mummy roz yaad dilati thi ki ...": told, not asked for. What is about health goes to Vitalis all the same.
        if !v.sensitivities.contains("health"), Story.tells(raw) { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        var due: Date?
        if let w = v.args["when"]?.string {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "yyyy-MM-dd'T'HH:mm"
            due = f.date(from: String(w.prefix(16)))?.addingTimeInterval(extra)
        } else {
            // Only a day was said: nine in the morning, like "tomorrow".
            let l = raw.lowercased()
            let n = days.groups(l)?[1].flatMap { numbers[$0] ?? Int($0) } ?? (Rx(#"\bparso\b"#).matches(l) ? 2 : Rx(#"\bkal\b"#).matches(l) ? 1 : nil)
            due = n.flatMap { cal.date(byAdding: .day, value: $0, to: cal.startOfDay(for: now)) }.flatMap { cal.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }
        }
        // A part of the time is left in the title ("dus minute baad", "shukravar ko"): these rules read only some of it, so the resolver reads all
        // of it. Two clock times are two reminders, and not for these rules.
        let mine = TimeResolver(timeZone: timeZone), left = mine.extract(from: title)
        if left.whenText != nil {
            guard bajes.removing(from: raw, with: "§").filter({ $0 == "§" }).count < 2, let w = mine.extract(from: raw).whenText, let d = mine.resolve(w, now: now)?.date, !left.rest.isEmpty else { return nil }
            title = left.rest; due = d
        }
        // "Yaad rakhna ki meri car neeli hai" is a fact, not a reminder.
        if due == nil, keep.matches(raw) { return nil }
        return Found(title: title.trimmingCharacters(in: SpokenForms.edges), due: due, isHealth: v.sensitivities.contains("health"))
    }

    // One clause, one clock time with its "baje", and "yaad dila dena" at its end or behind the time.
    private static let whole = Rx(#"^(?:(?:mujhe|please|arre|jarvis|acha|accha)[, ]+)*(?:(?:aaj|kal|parson?|subah|dopahar|shaam|raat|ko)[ ,]+){0,4}\S+ baje[ ,]+(?:.+?[ ,]+(?:yaad (?:dila (?:dena|do|dijiye)|dilana)|reminder (?:laga|daal) (?:do|dena))|yaad (?:dilana|dila (?:dena|do)) (?:ki )?.+)[.! ]*$"#)
    private static let more = Rx(#"\?|[;.!] *\S|\b(?:aur|and|then|phir|also|but|lekin|par|ya|or|agar|if|jab|kya|nahi+n?|mat|sorry|actually|wait|tak|har|roz\w*|every|pehle|baad|dono|same|usi|kabhi|shayad|remind)\b"#)
    /// Such a sentence, read whole. The model puts the title into English, which are not the user's words, and then nothing was set.
    static func sure(_ raw: String, now: Date, timeZone: TimeZone) -> Found? {
        guard whole.matches(raw), !more.matches(raw), !Story.tells(raw), let f = parse(raw, now: now, timeZone: timeZone), !f.isHealth, let due = f.due, due > now,
              (2...8).contains(f.title.split(separator: " ").count), !TitleCheck.isHollow(f.title), TimeResolver(timeZone: timeZone).extract(from: f.title).whenText == nil else { return nil }
        return f
    }

    public static func batch(_ raw: String, now: Date, timeZone: TimeZone) -> IntentBatch? {
        guard let f = parse(raw, now: now, timeZone: timeZone), !f.title.isEmpty else { return nil }
        let out = DateFormatter(); out.locale = Locale(identifier: "en_US_POSIX"); out.timeZone = timeZone; out.dateFormat = "d MMMM 'at' HH:mm"
        return IntentBatch(intents: [Intent(op: .add, title: f.title, when: f.due.map { WhenSpec(text: out.string(from: $0), kind: .at) }, confidence: 0.9)], source: .fallback)
    }
}
