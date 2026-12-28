import Foundation

/// A model sometimes writes down how it is going to answer before it answers: what it was told, what it knows, how long the answer may be. Nobody
/// should hear or read that. Everything up to the last such sentence goes; when no answer is left behind it, there is no answer.
enum Reasoning {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    /// In no answer to anybody, whatever it is about.
    private static let sure = rx(#"\bheard,? (?:and )?not read\b|\bconversation summary\b|\bsystem prompt\b|\bthe user(?:'s|’s)? (?:is|says?|said|wants?|asks?|asked|has|feels?|seems?|message|question|format|request|instructions?)\b|\bwhat the user\b|\bdetected intent\b"#
        + #"|\b(?:check|review|look at) the evidence\b|\bthe evidence i have\b|\bgrounded (?:answer|recommendation|response)\b|^(?:(?:okay|ok|so|now|alright)[, ]+)*let me (?:also )?(?:draft|craft|compose|formulate)\b"#)
    /// In a short personal answer these are about the answer too. In a long text about anything ("the instructions say to grease the tin") they may not be.
    private static let planning = rx(#"\bthe (?:instructions?|prompt|format) (?:says?|asks?|tells?|wants?|requires?)\b|\b(?:under|within|below|at most|max(?:imum)?) \d+ words\b|\bat most one question\b"#
        + #"|\b(?:this|the|my) (?:answer|response|reply) (?:should|must|has to|needs to)\b|\bthe advisor (?:already )?(?:said|says|suggested)\b"#
        + #"|^(?:(?:okay|ok|so|now|alright)[, ]+)*(?:let me|i (?:should|need to|must)) (?:also )?(?:check (?:if|whether|what|the)|think (?:about|through) what|structure|keep (?:this|it) (?:short|brief|concise|under)|respond|answer (?:with|in|this)|be (?:honest|direct|clear|concise|careful|specific) (?:about|but|and|here))\b"#
        + #"|\bi (?:don't|don’t|do not) know their (?:financ|business|situation|savings|runway|timeline|idea|details|context|name)"#)
    private static let tags = rx(#"<(think|thinking|reasoning|scratchpad)>[\s\S]*?</\1>"#), openTag = rx(#"</?(?:think|thinking|reasoning|scratchpad)>"#)
    /// "... short and direct.Honestly? I would": the answer sticks to the end of the thought.
    private static let glued = rx(#"(?<=[a-z][.!?])(?=[A-Z][a-z]*\b)"#)

    static func isReasoning(_ sentence: String, general: Bool = false) -> Bool { has(sure, sentence) || !general && has(planning, sentence) }

    /// The text without the model's thoughts about it, nil when nothing else is there. Text without such thoughts comes back unchanged.
    /// `general`: a text about anything, which is judged by the certain signs only.
    static func strip(_ text: String, general: Bool = false) -> String? {
        var t = tags.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        // Only the end mark: what stands before it are thoughts. Only the beginning: it never came to an answer.
        let ns = t as NSString
        if let m = openTag.matches(in: t, range: NSRange(location: 0, length: ns.length)).last {
            guard ns.substring(with: m.range).hasPrefix("</") else { return nil }
            t = ns.substring(from: m.range.upperBound)
        }
        let parted = glued.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: " ")
        let all = ServicesRouter.sentences(parted)
        guard let last = all.lastIndex(where: { isReasoning($0, general: general) }) else { return t.trimmingCharacters(in: .whitespacesAndNewlines) }
        // Where the last thought ends in the text itself, so that lists and paragraphs behind it keep their form.
        guard let at = parted.range(of: all[last], options: .backwards)?.upperBound else { return nil }
        let rest = parted[at...].trimmingCharacters(in: CharacterSet(charactersIn: " \n\t\"”)-*"))
        return rest.split(whereSeparator: \.isWhitespace).count >= 4 ? rest : nil
    }
}
