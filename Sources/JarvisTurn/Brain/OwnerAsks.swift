import Foundation

enum OwnerAsks: Equatable {
    case web(String)
    /// The whole answer of the model; `deep`: with thinking.
    case answer(String, deep: Bool)
    case stopSearch, whatFound, whatSearched, showWhole

    private static let polite = #"^(?:(?:please|hey|ok(?:ay)?|jarvis|now|(?:can|could|would|will) you|i want you to|go(?: and)?)[ ,]+)*"#
    private static let net = #"(?:the )?(?:internet|web|net|google)"#
    /// Behind a verb "Google Calendar" and "the net profit" are things of their own, and no place to search.
    private static let netItself = #"(?:the )?(?:internet|web|google(?! (?:ads?|analytics|docs?|drive|sheets?|slides|meet|calendar|maps|cloud|forms?|play|workspace|pay|account|review)\b)|net(?![- ](?:profit|worth|income|revenue|sales|margin|loss|banking|present|asset|salary|pay)\b))"#
    /// "Google it": the model knows from the conversation what "it" is.
    private static let backRef = Rx(#"^(?:it|that|this|them|those|these|that one|this one)(?: (?:up|please|for me))*$"#)
    private static let webFirst = Rx(polite + #"(?:(?:search|look(?: up)?|check|browse|find out|find)(?: (?:on|in|through))? "# + netItself + #"|(?:do|run) a (?:web|google|internet) search|web ?search|google(?! (?:ads?|analytics|docs?|drive|sheets?|slides|meet|calendar|maps|cloud|forms?|play|workspace|pay|account|review)\b)|(?:search|look|check) online)(?:(?: to)? (?:find(?: out)?|see|check|look up))?(?: (?:for|about|on|and tell me))?[ ,:]+(.+)$"#)
    private static let webLast = Rx(polite + #"(?:search(?: for)?|look up|look for|find(?: out)?|check) (.+?) (?:(?:on|in|over|from) "# + net + #"|online)$"#)
    private static let webHindi = Rx(#"^(?:internet|google|net|web) (?:pe|par|pr|se) (.+?) (?:dhoondh?o|dhundh?o|search karo|khojo|dekho|batao|pata karo)$"#)
    private static let model = #"(?:the |my )?(?:local )?(?:model|llm)(?: model)?"#
    private static let ask = Rx(polite + #"(?:ask|query|check with|consult|run (?:this|it|that|a query) (?:by|past|through|on|to|with)) "# + model + #"[ ,:]+(?:(?:to|for|about|and) )?(.+)$"#)
    private static let askHindi = Rx(#"^"# + model + #" (?:se|ko) (?:poo?ch\w*|puch\w*|bol\w*|kah\w*)(?: (?:ki|ke|do|lo|na))*[ ,:]+(.+)$"#)
    private static let words = Rx(#"^(?:write|draft|compose|explain|suggest|summari[sz]e|describe|compare|translate|rewrite|brainstorm|come up with|think of|give me)\b"#)
    /// "Write a two line follow-up to Acme" asks for a text, and puts nothing on a list.
    static func wantsWords(_ q: String) -> Bool { words.matches(q.trimmingCharacters(in: .whitespaces)) }
    private static let askLast = Rx(polite + #"(.+?),? (?:using|ask) "# + model + #"$"#)
    private static let think = Rx(polite + #"(?:think|reason)(?: (?:really|very))? (?:hard(?:er)?|deep(?:ly|er)?|carefully|properly|long)(?: (?:and hard|again))?(?: (?:about|on|and(?: then)?(?: tell me)?))?[ ,:]+(.+)$"#)
    private static let thinkLast = Rx(#"^(.+?)[ ,]+(?:and )?(?:think (?:hard|deeply|carefully)(?: about it)?|take your time|with deep(?:er)? (?:thinking|reasoning))$"#)
    /// "Think about it" is a request only with the question beside it or on its own: "I need to think about it" is not one.
    private static let thinkIt = Rx(polite + #"think about it(?:[,:.]+ *(?:and )?| and )(?:then )?(?:tell me )?(.+)$"#)
    private static let thinkItLast = Rx(#"^(?!(?:please |jarvis,? )*(?:remind|add|note|save|create|set|schedule|move|call|send|write|tell)\b)(.+?)[,.?!;:]+ *(?:and |then |please )*think about it$"#)
    private static let thinkAlone = Rx(polite + #"think (?:about it|(?:hard|carefully|deeply)(?: about (?:it|this|that))?)$"#)
    private static let detail = Rx(polite + #"(?:explain|describe|compare|tell me|write|draft|give me)\b.+\b(?:in (?:full |great |more )?detail|in depth|step by step|a (?:full|long|detailed) (?:answer|explanation))$"#)
    /// "Write a detailed comparison of oak and pine", "explain in detail how a heat pump works": the length stands in front of the subject.
    private static let detailFirst = Rx(polite + #"(?:(?:write|draft|compose|give|show|do|make)(?: (?:me|us))? (?:an?|the) (?:(?:very|really|more|long|full) (?:and )?)*(?:detailed|in[- ]?depth|thorough|comprehensive|full|long|complete) (?:\w+ ){0,2}?(?:comparison|analysis|explanation|overview|description|breakdown|summary|report|guide|essay|answer|review|account|history|article) (?:of|between|on|about|for|to|comparing|explaining)|(?:explain|describe|compare|tell|write)(?: (?:to )?(?:me|us))? (?:in (?:full |great |more |some )?detail|in depth))\b.*\w.*$"#)
    /// What only the tools know, or do: the user's own day and list, today's facts, and a second thing to do. A day or an hour makes it the user's own work.
    private static let needsTools = Rx(#"\b(?:(?:my|our) (?:\w+ )?(?:day|week|month|year|schedule|calendar|agenda|tasks?|to-?dos?|reminders?|list|notes?|expenses?|spending|deals?|pipeline|contacts?|diary|journal)|latest|newest|current(?:ly)?|recent(?:ly)?|news|online|on the (?:web|internet|net)|search|and (?:then )?(?:save|send|e-?mail|remind|add|put|store|keep|note)|today|tonight|tomorrow|yesterday|(?:by|before|at|on|until|next|this) (?:\d|noon|midnight|the end of|(?:mon|tues|wednes|thurs|fri|satur|sun)day|week|month)|in (?:\d+|an?|half an|two|three|five|ten|twenty|thirty) (?:minutes?|hours?|days?|weeks?))\b"#)
    private static let stop = Rx(#"^(?:please )?(?:stop|cancel|end|abort) (?:the |that |this |your )?(?:search(?:ing)?|web search|research(?:ing)?|looking)$"#)
    private static let found = Rx(#"^(?:so )?what (?:did|have) you (?:find|found|learn(?:ed)?)(?: out)?(?: (?:about it|online|on the web|in your research))?$"#)
    private static let searched = Rx(#"^what (?:did|have) you search(?:ed)?(?: for)?(?: (?:online|on the web|on the internet))?(?: for)?$"#)
    private static let whole = Rx(polite + #"(?:show|read|give|tell|open)(?: me)? (?:the |that |your )?(?:whole|full|entire|complete|long) (?:thing|answer|text|reply|response|version)$"#)

    /// "Its share price": the subject is in the conversation, which only the model has. "How cats clean their fur" names its own.
    private static let pointsBack = Rx(#"^(?:(?:what|who|how|when|where|much|many|old|is|are|was|were|the|of|about|for|on|in|latest|current|price|news)\b[ ']*)*(?:its|his|her|their)\b"#)

    /// `raw` keeps its capitals; a full stop or question mark at the end does not matter.
    static func parse(_ raw: String) -> OwnerAsks? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines), s = t.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
        func rest(_ r: Rx) -> String? { r.groups(s)?[1].map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,:")) }.flatMap { $0.isEmpty ? nil : $0 } }
        if stop.matches(s) { return .stopSearch }
        if found.matches(s) { return .whatFound }
        if searched.matches(s) { return .whatSearched }
        if whole.matches(s) { return .showWhole }
        if let q = rest(ask) ?? rest(askLast) ?? rest(askHindi) {
            if case .web(let w)? = parse(q) { return .web(w) }
            if let d = rest2(think, q) ?? rest2(thinkLast, q) { return .answer(d, deep: true) }
            return .answer(q, deep: false)
        }
        if let q = rest(webHindi) ?? rest(webFirst) ?? rest(webLast), !pointsBack.matches(q), !backRef.matches(q) { return .web(q) }
        if thinkAlone.matches(s) { return .answer(s, deep: true) }
        if let q = rest(thinkIt) ?? rest(thinkItLast) { return .answer(q, deep: true) }
        if let q = rest(think) ?? rest(thinkLast) { return .answer(q, deep: true) }
        if detail.matches(s) || detailFirst.matches(s) && !needsTools.matches(s) { return .answer(s, deep: false) }
        return nil
    }
    private static func rest2(_ r: Rx, _ s: String) -> String? { r.groups(s)?[1] }
}
