import Foundation
import KitVoice

/// Lets a talk go on without the name: after a spoken reply the microphone listens for eight seconds more. Pure; times are of the capture clock.
/// Whoever talks in the room is heard then too, so only what is plainly meant for Jarvis counts, and it ends by itself.
struct ConversationWindow {
    enum Verdict: Equatable { case take, close, ignore }
    /// What the microphone was opened by: an answer, an answer that asks something, or a question Jarvis asks by itself.
    enum After { case statement, question, offer }
    /// Sentences, and seconds, since the name was last said.
    static let maxTurns = 6, longest: TimeInterval = 180
    static let minConfidence = 0.3

    private var turns = 0, since: TimeInterval?

    /// The name or the talk key: a new talk.
    mutating func named(at t: TimeInterval) { turns = 0; since = t }
    mutating func tookOne() { turns += 1 }
    mutating func over() { since = nil }
    var isOn: Bool { since != nil }
    func mayGoOn(at t: TimeInterval) -> Bool { since.map { t - $0 <= Self.longest && turns < Self.maxTurns } ?? false }

    private static let closers: Set<String> = [
        "thanks", "thank you", "thanks a lot", "thank you very much", "okay thanks", "ok thanks", "okay thank you", "great thanks", "that's all", "that is all", "thats all", "that's it", "that will be all", "nothing else",
        "no thanks", "no thank you", "ok", "okay", "great", "good", "cool", "nice", "perfect", "alright", "all right", "got it", "bye", "goodbye", "good night", "i'm done", "we're done", "never mind", "stop", "stop it", "cancel", "enough", "be quiet",
    ]
    /// Beginnings of a question, an order, a correction or something that is added.
    private static let openings = try! NSRegularExpression(pattern: "^(?:" + [
        #"(?:and|also|but|then|so|okay|ok|yes|yeah|no|sorry|wait|actually|please|oh|hmm|sure|alright)\b[, ]+(?=\S+ )"#,
    ].joined(separator: "|") + ")+")
    private static let meant = try! NSRegularExpression(pattern: "^(?:" + [
        #"(?:what|what's|whats|when|when's|where|who|who's|why|how|how's|which)\b"#,
        #"(?:is|are|was|were|do|does|did|have|has|can|could|will|would|should|shall) (?:i|my|there|it|that|this|the|you|we|any|anything|one)\b"#,
        #"(?:remind|(?:stop|quit) (?:that|this|it|telling|asking|doing|saying|speaking|reminding)|don't|do not|be quiet|speak up|add|set|move|push|postpone|snooze|delay|reschedule|change|rename|delete|remove|cancel|drop|undo|restore|mark|tick|finish|complete|tell me|show|read|list|give me|explain|find|search|look|note|log|write|save|remember|forget|schedule|plan|start|repeat|say|go on|continue|skip|make|put|call it|open|book|track)\b"#,
        #"(?:i (?:mean|meant|did|finished|already|also|need to|have to|want|said)|i've|not (?:that|this|the|on|at|today|tomorrow)|the (?:first|second|third|last|other|next)|both|all of them|more|tell|instead|make it|that one|this one|it's|on|at|in|to|for|by|with|without|tomorrow|today|tonight|next week|monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#,
    ].joined(separator: "|") + ")")

    private static let answers: Set<String> = [
        "yes", "yeah", "yep", "yes please", "sure", "ok", "okay", "go ahead", "yes, go ahead", "yes go ahead", "sure, go ahead", "okay, go ahead", "yes, do it", "go on", "please", "please do", "do it", "haan", "let's do it", "tell me", "no", "nope", "nah", "no thanks", "no thank you", "no that's okay", "no, that's okay", "no that's ok", "no, that's ok", "no that's fine", "no, that's fine", "not now", "later", "not today",
    ]

    /// "Cancel that", said in a quiet room, is a request like "undo". "Stop" and "cancel" end the talk.
    static func takesBack(_ text: String) -> Bool { let w = Set(text.lowercased().split { !$0.isLetter }); return BuiltInCommand.match(text) == .stop && w.isSuperset(of: ["cancel", "that"]) }

    static func withoutMisheardName(_ text: String) -> String {
        text.replacingOccurrences(of: #"^\s*jar[,.!?]\s+(?=\S)"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// After a question to the user any words may be the answer. Otherwise they must sound meant for Jarvis.
    static func judge(_ text: String, confidence: Double?, after: After) -> Verdict {
        let t = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .,!?;"))
        // About what was just done, so it must be the user's for certain. After something Jarvis offered by itself it is only a no.
        if after != .offer, takesBack(t) { return (confidence ?? 0) >= minConfidence ? .take : .ignore }
        if BuiltInCommand.match(t) == .stop || BuiltInCommand.match(t) == .neverMind { return .close }
        if after == .question { return t.isEmpty ? .ignore : .take }
        if after == .offer, answers.contains(t) { return (confidence ?? 0) >= minConfidence ? .take : .ignore }
        if closers.contains(t) { return .close }
        // Words the recogniser had not finished carry no certainty.
        guard let confidence, confidence >= minConfidence else { return .ignore }
        if ["undo", "why", "continue", "more"].contains(t) { return .take }
        guard (2...30).contains(t.split(separator: " ").count) else { return .ignore }
        func strip(_ rx: NSRegularExpression, _ s: String) -> String { rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "") }
        let core = strip(openings, t)
        return meant.firstMatch(in: core, range: NSRange(core.startIndex..., in: core)) == nil ? .ignore : .take
    }
}
