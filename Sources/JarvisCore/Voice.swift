import Foundation

/// The Jarvis voice: dry, quick, never cruel. Templates are the floor; the model only adds variety on top.
public enum Voice {
    public static func describe(_ date: Date, now: Date, timeZone tz: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = tz
        let minutes = cal.component(.minute, from: date)
        f.dateFormat = minutes == 0 ? "h a" : "h:mm a"
        let clock = f.string(from: date)
        let a = cal.startOfDay(for: now), b = cal.startOfDay(for: date)
        let days = cal.dateComponents([.day], from: a, to: b).day ?? 0
        switch days {
        case 0: return "today at \(clock)"
        case -1: return "yesterday at \(clock)"
        case 1: return "tomorrow at \(clock)"
        case 2...6:
            f.dateFormat = "EEEE"; return "\(f.string(from: date)) at \(clock)"
        default:
            // Without the year, a date far off sounds like next week's.
            f.dateFormat = abs(days) > 330 ? "d MMM yyyy" : "d MMM"; return "\(f.string(from: date)) at \(clock)"
        }
    }

    static func fill(_ t: String, _ vars: [String: String]) -> String {
        vars.reduce(t) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
    }

    // MARK: nags

    static let nag0 = [
        "{title}, {addr}. It is time. I would hate for you to discover that on your own later.",
        "A gentle reminder: \"{title}\". Gentle, for now.",
        "Excuse me, {addr}. \"{title}\" has arrived at its moment.",
        "{title} is due. I mention it only because one of us has to.",
        "Pardon the interruption. \"{title}\". It will not do itself, regrettably.",
        "The clock and I agree: \"{title}\", {addr}.",
        "{title}. Now would be a splendid time. Later is also a time, but a worse one.",
        "Small matter, {addr}: \"{title}\".",
    ]
    static let nag1 = [
        "Still no movement on \"{title}\". I am watching the clock, as someone must.",
        "{title}, {addr}. It has not become shorter while you were not doing it.",
        "A second mention of \"{title}\". I am not nagging. I am being thorough.",
        "{title} remains undone. I have noted this. I note everything.",
        "Silence on \"{title}\". Bold strategy.",
        "{addr}, \"{title}\" is still sitting there, patiently, like an unopened email.",
        "I do not wish to be a bother. \"{title}\". Yet here we are.",
    ]
    static let nag2 = [
        "Ladies and gentlemen, \"{title}\" is still not done.",
        "Dramatic pause. \"{title}\". I have prepared several speeches, {addr}, and I would rather not give them.",
        "{title}. Third time. I am now using my disappointed voice, which is the same as my normal voice, but slower.",
        "History will record that \"{title}\" was left waiting. I am merely the stenographer.",
        "I could be calculating something magnificent. Instead I am here, reminding you about \"{title}\".",
        "{addr}, \"{title}\". The suspense is killing me, and I am software.",
    ]
    static let nag3 = [
        "I have run out of subtle ways to say it, {addr}. \"{title}\".",
        "{title}. At this point I am less a reminder and more a lifestyle.",
        "I will keep mentioning \"{title}\" until one of us achieves enlightenment or you do the thing.",
        "Still \"{title}\". I have all the time in the world, {addr}. You, on the other hand, have a deadline.",
        "{title}. I shall continue. I have infinite patience and a precise sense of timing.",
        "Not to be dramatic, but \"{title}\" has now outlived several of my better jokes.",
    ]
    static let mercy = [
        "Whenever you are ready, {addr}: \"{title}\". No rush. Some rush.",
        "A quiet note about \"{title}\". Take your time. Within reason.",
        "{title} is still waiting, but it is a patient task. For now.",
        "No pressure, {addr}. \"{title}\", when you can.",
    ]
    static let collapsed = [
        "{n} reminders are due, {addr}. The first is \"{title}\".",
        "{n} things are waiting, starting with \"{title}\".",
        "{addr}, {n} reminders came due. Start with \"{title}\".",
    ]

    public static func nagTemplate(level: Int, mercy isMercy: Bool, collapsedCount: Int, index: Int) -> String {
        let pool: [String]
        if collapsedCount > 1 { pool = collapsed }
        else if isMercy { pool = mercy }
        else { pool = [nag0, nag1, nag2, nag3][min(3, max(0, level))] }
        return pool[abs(index) % pool.count]
    }

    // MARK: replies

    // Heard many times a day: short, and never the same twice in a row.
    static let added = ["Done. {title}, {when}.", "{title}, {when}. It is set.", "Noted: {title}, {when}.", "{title}, {when}. I will remind you."]
    static let addedUndated = ["Added \"{title}\". No time set.", "\"{title}\" is on the list, without a time."]
    static let completed = ["\"{title}\" is done.", "Ticked off: \"{title}\".", "Done: \"{title}\". One less.", "\"{title}\", finished."]
    public static func pick(_ options: [String], _ index: Int) -> String { options[abs(index) % options.count] }
}

public struct Fmt {
    public static func ordinal(_ i: Int) -> String { ["first", "second", "third"][min(i, 2)] }
}
