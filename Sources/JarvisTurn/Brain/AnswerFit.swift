import Foundation
import JarvisCore

/// Whether a sentence can be the answer to the question Jarvis has just asked. Rules, no model. Only a whole statement about something else is told
/// apart here: a fragment ("the landlord", "at five"), an order and everything that touches the question stay what they were. "No" means that the
/// question is over and the sentence is read as if nothing had been asked, under the strict checks of a first sentence. It never makes a yes: who asks
/// for one reads it by its own rules.
enum AnswerFit {
    /// "I have a meeting", "my rent is", "we moved the office": somebody, and what they do or are.
    private static let statement = Rx(#"^(?:(?:and|so|but|well|oh|also|by the way|actually|you know|hey|jarvis|ok|okay)[, ]+)*(?:(?:i|we|he|she|they)(?:'m|'ve|'re|'s| am| have| has| had| are| is| was| were)? \w+|(?:my|our|his|her|their|the) (?:\w+ ){1,3}?(?:is|are|was|were|has|have|had|keeps?|wants?|said|says|came|comes|went|got|gets|will|won't|doesn't|didn't|isn't|\w{3,}ed)\b)"#)
    /// "I mean the bank", "I want it logged", "I have to call the dentist", "I'd say Friday": speaks to the question.
    private static let toIt = Rx(#"^(?:(?:and|so|but|well|oh|no|yes|hmm|ok|okay)[, ]+)*(?:i|we)(?:'d|'ll|'ve|'m)? (?:(?:just|really|only|also) )*(?:mean|meant|want|wanted|would|like|say|said|think|guess|prefer|choose|pick|need|have (?:to|no idea)|got to|must|should|don't (?:know|care|mind)|do not (?:know|care|mind)|not sure|am not sure|was (?:talking|thinking) (?:about|of)|can do (?:it|that))\b"#)
    /// Which one, what for, when, shall I: only one kind of thing answers these. "What worries you most?" takes any statement.
    private static let narrow = Rx(#"\b(?:which (?:one|of|task|reminder|day|time|date)|do you (?:mean|want me)|did you mean|want me to|(?:shall|should) i|remind you of what|(?:when|what time|what day|how long) (?:should|shall|do you want|would you like)|at what time|what should i (?:remind|call|name|log|add|put|write)|say the whole|what (?:is|was) (?:it|the thing)(?: that)? you (?:want|need|wanted)|what (?:do you want|would you like) (?:me|to be reminded))\b|^(?:is|was) (?:it|that|this)\b|\bor (?:is it )?something else\b|^(?:delete|remove|forget|clear)\b[^?]*\?$"#)
    /// "I finished the second one too", "we did the one at three": picks out of what was read.
    private static let picks = Rx(#"\b(?:the|that|this|number) (?:\w+ )?one\b|\bnumber (?:\d+|one|two|three|four|five)\b|\b(?:both|all|none|neither) of (?:them|those|these)\b|\b(?:the )?(?:former|latter)\b"#), asksWhich = Rx(#"\bwhich\b|\bdo you mean\b|\bdid you mean\b|, or\b"#)
    private static let asksWhen = Rx(#"\b(?:when|what time|what day|which day|how long)\b"#)
    private static let around = Rx(#"\b(?:it|that|this|should|would|could|can|be|is|will|do|make|let's|say|i|i'd|i'll|we|on|at|by|around|about|maybe|then|please|the|for|a|same|free|there|fine|works?|good|ok|okay|after|before|sometime|later|best|better)\b"#)

    /// "What is the boiling point of water", "why is the sky blue": a whole question of its own. One about what was asked says "it", "one", "which".
    private static let own = Rx(#"^(?:(?:and|so|but|well|oh|also|by the way|hey|jarvis|ok|okay)[, ]+)*(?:what (?:is|are|was|were|would|does|did|do|should|can)|what's|who|why|how (?:do|does|did|many|much|far|old|long|is|are|can|should)|when (?:is|was|did|does)|(?:aaj |kal )?(?:mujhe |main |maine )?(?:kya kya|kya|kaise|kyu+n|kahan)) \w"#),
        speaksOfIt = Rx(#"\b(?:it|that|this|they|them|those|these|ones?|which|options?|choices?|mean|reminders?|remind|same|other|both)\b"#)

    static func fits(_ raw: String, to question: String, zone: TimeZone) -> Bool {
        let s = SpokenForms.plain(raw).text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'"), q = question.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        if own.matches(s), !speaksOfIt.matches(s), s.split(separator: " ").count >= 4, narrow.matches(q), OwnerWords.stems(around.removing(from: s)).subtracting(["what", "who", "why", "how", "when"]).isDisjoint(with: OwnerWords.stems(around.removing(from: q))) { return false }
        guard statement.matches(s), !toIt.matches(s), narrow.matches(q) else { return true }
        if asksWhich.matches(q), picks.matches(s) { return true }
        // One word of the thing asked about is enough: "my car loan is what I meant".
        if !OwnerWords.stems(around.removing(from: s)).isDisjoint(with: OwnerWords.stems(around.removing(from: q)).subtracting(["remind", "log", "call", "mean", "want", "else", "someth"])) { return true }
        // "It is on Friday at three", "we meet on Friday": nothing but the time, and a word or so.
        guard asksWhen.matches(q) else { return false }
        let x = TimeResolver(timeZone: zone).extract(from: s)
        return x.whenText != nil && OwnerWords.stems(around.removing(from: x.rest)).count <= 1
    }
}
