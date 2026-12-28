import Foundation
import JarvisCore
import JarvisSuite

/// A sentence the model may not read, or could not, and that no fixed phrase fits: "the locksmith only comes after lunch, give me a shout at 2:15 to
/// let them in". Rules look for the one thing to do, or the one reminder that is meant, and its one time. Nothing is guessed: it is read back with its
/// time and waits for a yes. Two times, two things, a question, an "if" or a report, and nothing is offered.
enum OwnReading: Equatable {
    case add(title: String, when: String?)
    case move(TaskItem, to: Date)
    case remove(TaskItem)

    private static let lead = Rx(#"^(?:(?:ok|okay|so|um+|uh+|hey|jarvis|please|and|also|then|well|right|now|oh|just|quick one|listen|look|yaar|arre|acha|accha)[, ]+)+"#)
    /// Says that it is wanted, and nothing about what.
    private static let frame = Rx(#"^(?:(?:and|so|please|just) )*(?:(?:don'?t|do not|dont) (?:let me|you dare let me) (?:miss|forget|skip)(?: (?:it|that|this))?|(?:put|stick|add|get|keep|drop|pop|throw) (?:it|that|this) (?:on|in|onto|into|down)(?: (?:the|my|to my))?(?: (?:list|reminders?|calendar|to-?dos?))?(?: for me)?|remind me(?: (?:of|about) (?:it|that|this))?|(?:make|set|create) (?:a|me a) (?:reminder|note)(?: (?:of|for) (?:it|that|this))?|(?:it )?(?:can'?t|cannot|must not|mustn'?t) (?:slip|be missed|be late)|set kar (?:do|dena)|yaad dila (?:do|dena)|laga (?:do|dena)|please|thanks?(?: you)?)$"#)
    private static let ask = Rx(#"\b(?:remind me|(?:nudge|ping|alert|buzz|poke) me|(?:tell|get|have) me(?= to\b)|(?:yell|shout|holler|bark|scream|call out) (?:at|to) me|(?:give me|i (?:want|need)|i'd like) an? (?:shout|nudge|ping|buzz|poke|reminder|alert|heads[- ]up))\b(?: (?:to|about|that|of|for))?"#)
    private static let doubt = Rx(#"\?|\b(?:if|unless|maybe|perhaps|might|wish|imagine|suppose|agar|shayad|kaash|not sure|already|yesterday|every\w*|each|daily|weekly|monthly|nightly|har|roz\w*|last (?:week|month|year|night)|used to|(?:i|we) (?:(?:really|just|still|already) )*(?:feel|miss|hate|wish)|feels? like)\b"#)
    /// "On night shift again": the turn somebody works, and no order to shift anything.
    private static let workShift = Rx(#"\b(?:(?:on|in|off|after|before|from|during|between|an?|the|my|his|her|their|our|your|this|that|next|last|first|second|double|long|late|early|day|night|morning|evening|afternoon|weekend|graveyard|hospital|extra) )+shifts?\b(?! (?:it|that|this|my|the)\b)"#)
    private static let move = Rx(#"\b(?:move|shift|push|nudge (?:it|that)|moved|shifted|pushed|postponed|postpone|reschedule|prepone|make (?:it|that)|put (?:it|that)|change (?:it|that)|bump|rather|instead|shift kar\w*)\b"#)
    private static let gone = Rx(#"\b(?:remove|delete|cancel|drop|scrap|get rid of|take (?:it|that) off|hata\w*|don'?t need|no longer need(?:ed)?)\b"#)
    private static let keepIt = Rx(#"\b(?:don'?t|do not|never|not|won'?t|can'?t|cannot|mat|nahi+n?)\b(?! (?:need|want|have time for|going to make)\b)[^.;]{0,40}?\b(?:remove|delete|cancel|drop|scrap|move|shift|push|hata\w*)\b|\b(?:asked|told|wants|said|says) (?:me|us|you)?"#)
    /// "I have to", "my ... is on": what stands in front of the thing itself.
    private static let owes = Rx(#"^(?:i (?:have|need|want|ought|got|'ve got|am supposed) to|i (?:must|should|gotta|will|'ll)|i'll|i've got to|to|that|about)\s+"#)
    private static let verb = Rx(#"^(?:call|phone|ring|text|message|whatsapp|email|mail|buy|pay|book|order|renew|submit|pick up|drop|collect|return|visit|chase|ask|clean|fix|repair|print|sign|file|review|schedule|reply|send|post|share|charge|pack|cook|prepare|finish|write|check|get|take|bring|meet|read|go|let|update|confirm|transfer|water|open|close|cancel|arrange|draft|talk|speak|discuss|tell|give|hand|test|install|upload|download|set up|organi[sz]e|plan)\b"#)
    /// "Get me the numbers" is asked of Jarvis, not something to remember.
    private static let forMe = Rx(#"^(?:tell|get|give|read|send|show|bring|let) me\b"#)
    private static let isAt = Rx(#"\s+(?:is|are|falls|comes)(?: (?:on|at|due|scheduled|set|for|there))*\s*$|\s+(?:on|at|for|by)\s*$"#)

    private static let ofDay = Rx(#"\b(?:the |my |that )?(today|tonight|tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)day)(?:'s)? (?:one|reminder|task|thing)\b"#)
    private static let byLength = Rx(#"\b((?:an?|half an|one|two|three|\d+|ten|fifteen|twenty|thirty)(?: and a half)? (?:hours?|minutes?|mins?|days?|weeks?) (?:earlier|later|sooner))\b"#)

    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;:!-\u{2013}\u{2014}\u{2026}")) }
    private static func rest(_ s: String, _ r: TimeResolver) -> String { trim(r.extract(from: s).rest) }

    static func read(_ raw: String, open: [TaskItem], resolver: TimeResolver, now: Date) -> OwnReading? {
        let text = lead.removing(from: TakenBack.times(in: raw).replacingOccurrences(of: "\u{2019}", with: "'"), with: ""), orders = workShift.removing(from: text, with: " ")
        guard raw.count <= 240, !Story.tells(raw), !doubt.matches(text), !FallbackParser.asksToKnow(raw), !CrisisCue.matches(raw), !HealthCue.matches(raw), HealthClauses.split(raw) == nil else { return nil }
        // "The Friday one": the only one of that day.
        if let g = ofDay.groups(text), let d = g[1], let on = resolver.resolve(d, now: now)?.date, move.matches(orders) != gone.matches(text), !keepIt.matches(text) {
            guard let t = open.filter({ $0.due.map { resolver.calendar.isDate($0, inSameDayAs: on) } ?? false }).sole else { return nil }
            if gone.matches(text) { return .remove(t) }
            let to = resolver.extract(from: ofDay.removing(from: text, with: "")).whenText
            return to.flatMap { w in resolver.resolve(w, now: now).flatMap { moved(t, $0, w, resolver, now) } }.map { .move(t, to: $0) }
        }
        let when = resolver.extract(from: text).whenText
        let at = when.flatMap { resolver.resolve($0, now: now) }
        guard when == nil || at.map({ $0.date > now }) == true else { return nil }

        // One that is on the list, by its name.
        // "Call" alone names no reminder: "push the Ravi call" is not about "Call the plumber".
        let said = OwnerWords.stems(text), named = open.filter { t in !OwnerWords.stems(verb.removing(from: t.title, with: "")).isDisjoint(with: said) && OwnerWords.evidence(text, title: t.title, others: open.filter { $0.id != t.id }.map(\.title)) == .named }
        if named.count == 1, OwnerWords.stems(named[0].title).intersection(OwnerWords.stems(text)).count >= min(2, OwnerWords.stems(named[0].title).count) || named.count == 1 && (move.matches(orders) || gone.matches(text)) {
            guard !keepIt.matches(text) else { return nil }
            switch (move.matches(orders), gone.matches(text)) {
            case (true, false):
                // "An hour later": from the time it has.
                if let old = named[0].due, let l = byLength.groups(text)?[1], let n = NewTime.moved(l, in: text) { let d = old.addingTimeInterval(n); return d > now ? .move(named[0], to: d) : nil }
                return at.flatMap { moved(named[0], $0, when ?? "", resolver, now) }.map { .move(named[0], to: $0) }
            case (false, true): return when == nil ? .remove(named[0]) : nil
            default: return nil
            }
        }
        guard named.isEmpty else { return nil }

        // Something new. What is asked for stands behind the words that ask; otherwise in the one clause that is an order or a thing with the time.
        if let m = ask.rx.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
            let ns = text as NSString, body = rest(owes.removing(from: trim(ns.substring(from: m.range.location + m.range.length)), with: ""), resolver)
            return title(owes.removing(from: body, with: ""), from: text).map { .add(title: $0, when: when) }
        }
        guard when != nil else { return nil }
        let wanted = text.replacingOccurrences(of: "\u{2026}", with: ",").replacingOccurrences(of: #"\.{2,}|\s[-\x{2013}\x{2014}]\s"#, with: ",", options: .regularExpression)
            .split(whereSeparator: { ",;.!".contains($0) }).map { trim(lead.removing(from: String($0), with: "")) }.filter { !$0.isEmpty }
        let framed = wanted.contains { frame.matches(rest($0, resolver)) }
        let bodies = wanted.map { owes.removing(from: rest($0, resolver), with: "") }.filter { !$0.isEmpty && !frame.matches($0) }
        let wantedOrders = bodies.filter { verb.matches($0) && !forMe.matches($0) }
        if FallbackParser(resolver: resolver).wantsWords(raw, now: now) { return nil }
        if wantedOrders.count == 1, let t = title(wantedOrders[0], from: text) { return .add(title: t, when: when) }
        // "The boiler man is on Monday at 6, put it on the list": only when it is plainly wanted.
        let things = wanted.filter { resolver.extract(from: $0).whenText != nil }.map { isAt.removing(from: rest($0, resolver), with: "") }.filter { !$0.isEmpty && !frame.matches($0) }
        let named2 = things.isEmpty ? bodies : things
        if framed, wantedOrders.isEmpty, named2.count == 1, named2[0].split(separator: " ").count <= 7, let t = title(named2[0], from: text) { return .add(title: t, when: when) }
        return nil
    }
    /// What was not said (the day, or the hour) stays as it is.
    private static func moved(_ t: TaskItem, _ r: ResolvedTime, _ words: String, _ resolver: TimeResolver, _ now: Date) -> Date? {
        guard let old = t.due else { return r.explicitTime ? r.date : nil }
        let c = resolver.calendar, hasDay = day.matches(words)
        guard hasDay || r.explicitTime else { return nil }
        let clock = c.dateComponents([.hour, .minute], from: r.explicitTime ? r.date : old)
        return c.date(bySettingHour: clock.hour ?? 9, minute: clock.minute ?? 0, second: 0, of: hasDay ? r.date : old).flatMap { $0 > now && $0 != old ? $0 : nil }
    }
    private static let day = Rx(#"\b(?:today|tonight|tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)day|kal|parson?|aaj|weekend|week|month|\d{1,2}(?:st|nd|rd|th)|(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)\w*)\b"#)
    private static func title(_ s: String, from sentence: String) -> String? {
        var t = TakenBack.name(trim(s))
        guard t.count <= 90, !OwnerWords.stems(t).isEmpty, !frame.matches(t) else { return nil }
        if TitleCheck.isHollow(t) { guard let whole = TitleCheck.filled(t, from: sentence) else { return nil }; t = whole }
        return t.prefix(1).uppercased() + t.dropFirst()
    }
}
