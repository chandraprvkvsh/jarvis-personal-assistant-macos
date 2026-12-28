import Foundation
import JarvisCore

enum Asked {
    private static let start = #"(?:^|[.,;:!?] +|\b(?:and|also|so|then|but|please|jarvis|now|just|ok(?:ay)?|you|to) )"#

    private static let keep = Rx(start + #"(?:(?:note|write|jot|log|record|save|store|keep|remember|memori[sz]e|add|put|make|take|leave|capture|file)\b(?! (?:it|that|this) (?:up|off|out)\b)|(?:don'?t|do not) (?:let me )?forget\b)"#
        + #"|\b(?:for the record|for later|for (?:future |your )?reference|you should know|by the way,? (?:i|my) (?:\w+ )?(?:always|never|usually|prefer)|fyi|in mind|(?:a|new|quick) (?:note|idea|thought)(?=[:,])|in(?:to)? (?:the |my )notes|note to self|(?:hang|hold) on to (?:that|this|it)(?= *(?:$|[,.;!]))|don't lose (?:that|this)(?= *(?:$|[,.;!]))|just so (?:you know(?!,? you\b)|it's (?:written|noted) down)|save (?:it|that|this) somewhere|make sure you(?:'ve| have) (?:got )?(?:that|it|this)|^idea(?: for [^:]{1,40})?(?=:)|yaa?d (?:rakh\w*|kar\w*)|(?:note|likh|save) (?:kar\w*|le\w*|lo|do|de\w*|bana\w*)|likho)\b"#)
    /// "Note that ...", "keep in mind ...", "write this down".
    static func toKeep(_ s: String) -> Bool { keep.matches(plain(s)) }

    private static let list = Rx(#"\b(?:remind\w*|reminders?|alarm|wake me|ping me|nudge me|tell me|(?:don'?t|do not) let me|(?:don'?t|do not) forget|make sure|(?:can'?t|cannot|can not|must not|mustn'?t) (?:slip|be missed|be late|forget)|task|to-?do|my list|the list|schedule|follow[- ]?up|yaa?d(?! (?:dila|kar(?:a|wa))(?:y|i\b))|(?:list|reminders?) (?:mein|me|main) (?:daal|dal|add|likh|rakh|laga|jod)\w*)\b|"# + start + #"(?:add|set|put|book|plan)\b"#)
    private static let must = Rx(#"\b(?:needs?|must|should|ought|have to|has to|had better|got to|gotta|supposed to|due|deadline|promised|agreed to|committed to|would|hai|hain|hoga|padega|chahiye)\b"#)
    private static let wish = Rx(#"^(?:(?:i|we) (?:really |just |also )*(?:want|wish|would like|plan|hope|intend|aim|am trying|are trying|am going)|i'd (?:really )?(?:like|love)|i'm (?:trying|going|planning)|my (?:goal|plan|habit) is|from now on|no more)\b"#)
    private static let habit = Rx(#"\b(?:start(?:ing)?|stop(?:ping)?|begin(?:ning)?|quit(?:ting)?|get into|habit|routine|every|each|daily|nightly|weekly|regularly|always|more often|less)\b"#)
    private static let report = Rx(#"^(?:(?:and|so|well|yeah|oh) )?(?:i|we|he|she|they|it|you|(?:the|my|our|his|her|their|that|this|those|these) (?:\w+ ){1,2}?|\w+ )(?:(?:just|already|also|finally|really|never|nearly|almost) )*(?:ran|did|had|went|was|were|met|got|made|said|told|sent|came|took|saw|felt|spoke|wrote|built|gave|found|kept|left|lost|won|thought|knew|is|are|am|looks?|seems?|feels?|sounds?|(?!need)\w{3,}ed)\b"#)
    /// A habit somebody wishes for, or something that is or was: nothing in it asks for a reminder.
    static func isRemark(_ s: String) -> Bool {
        let t = plain(s)
        guard !list.matches(t) else { return false }
        return wish.matches(t) && habit.matches(t) || report.matches(t) && !must.matches(t) || musing.matches(t) && !hour.matches(t)
    }

    private static let hour = Rx(#"\b(?:at|by) \d|\b\d{1,2}(?::\d\d)? ?[ap]m\b|\b(?:today|tomorrow|tonight|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b"#)
    /// "I should probably be nicer to people": a thought about oneself.
    private static let musing = Rx(#"\b(?:i|we) (?:(?:really|probably|honestly|maybe) )*(?:should|ought to|need to|could|must|have to) (?:(?:really|probably|maybe|just|honestly|also|try to|learn to|start to) )*(?:be(?! (?:at|in|on|there|back|home|ready)\b)|become|feel|worry|care|stop(?= (?:be|being|worry\w*|think\w*|complain\w*|doing|over\w*|car\w*|eat\w*|drink\w*|smok\w*|check\w*|procrastinat\w*|try\w*)\b)|start(?! (?:the|a|on))|quit|get better|complain|relax|slow down|chill|trust|listen|sleep|eat|drink|laugh|smile)\b|\bi should(?:n't| not)? have\b"#)
    private static let order = Rx(start + #"(?:remind|add|put|set|book|plan|make|create|note|pencil|jot|log|move|push|mark|tick|buy|call|ring|phone|send|e-?mail|text|message|pay|get|pick up|drop off|hand over|collect|renew|order|submit|file|check|ask|tell|follow up|write|wake|nudge|ping|schedule|cancel|print|clean|fix|return|review|prepare|finish|update|delay|shift|postpone|reschedule|delete|remove|rename|slot in|have me(?! \w+ing\b)|get me to|(?:\w+ )?(?:minutes?|hours?) on the (?:clock|timer)|(?:start|run|give me) (?:a|an|another|the) (?:[\w-]+ ){0,4}?(?:timer|alarm|countdown))\b"#)
    private static let joint = Rx(#",? ?\band (?=(?:tomorrow|tonight|at \d|on \w+day)\b[^,;.]{0,30} remind me\b)|(?:[,;.]|\b(?:and|then|plus|also|aur|phir)\b)[ ,]*(?:(?:and|then|also|please|aur) )*(?=(?:nudge|ping|wake|jot|record|clear|schedule|follow up|remind|log|add|put|note|move|push|delay|shift|postpone|reschedule|mark|tick|delete|remove|cancel|drop|rename|buy|call|ring|send|book|pay|set|make|remember|i (?:have )?(?:spent|paid|finished|need to|have to|did)|yaa?d|spent|paid)\b)|\b(?:and|plus|also)\b[ ,]*(?:also )?(?=\d[\d,]*k? (?:rupees |rs |bucks )?(?:for|on) )|\baur (?=(?:\S+ ){1,14}?(?:kar|laga|bata|de|dila|hata|bhej|daal|rakh|le)\S* ?(?:do|dena|lena|hai|dijiye)?\b)"#)
    /// "Yaad dila dena", "please remind me": asks, and says nothing about what.
    private static let bare = Rx(#"\b(?:yaa?d|dila\w*|kara\w*|dena|dijiye|do|remind\w*|reminders?|me|mujhe|please|add|put|set|make|note|log|laga\w*|kar\w*|bata\w*|it|that|this|them|on|to|my|the|list|aur|also|and|hai|h|zara|bhai|yaar)\b"#)
    static func content(_ s: String) -> String { bare.removing(from: plain(s)) }
    /// The sentence taken apart where another request begins. One piece when there is no other.
    static func requests(in s: String) -> [String] {
        let t = s.replacingOccurrences(of: "\u{2019}", with: "'")
        return joint.removing(from: t, with: "\n").split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;")) }.filter { !$0.isEmpty }
    }

    /// "Would you kindly", "if it isn't too much trouble", "could I request": politeness, and no doubt.
    private static let courtesy = Rx(#"\b(?:would|could|can|will) you(?: (?:please|kindly|be so kind as to|mind))* |\b(?:can|could|may) i (?:please |kindly )?(?:request|ask for|have|get) (?=(?:a|another) reminder)|\bif (?:it isn't|it's not|it is not|that isn't|that's not) too much (?:trouble|bother|to ask)\b,? ?|\bif you (?:don't mind|please)\b,? ?"#)
    private static let doubt = Rx(#"\b(?:(?<!check )(?<!see )(?<!ask )(?<!find out )if|unless|maybe|perhaps|might|would|could|wish|imagine|suppose|wants?|(?<!let's )(?<!lets )says?|said|told|asked|agar|shayad|kaash|bola|boli)\b"#)
    /// The words themselves ask for it, and nothing makes them somebody else's or an if.
    static func plainly(_ s: String) -> Bool { if Story.tells(s) { return besideAStory(s) }; let t = courtesy.removing(from: plain(s), with: "please "); return !FallbackParser.asksToKnow(s) && (!doubt.matches(t) && !isRemark(t) && (order.matches(t) || list.matches(t)) || reminds.matches(t) || ownSentence(s)) }
    /// "My mother used to remind me to lock the gate, set a reminder at nine for it": an order beside what is only told.
    static func besideAStory(_ s: String) -> Bool {
        beside.matches(s) || { let all = s.replacingOccurrences(of: #"[.;!?]\s+"#, with: "\n", options: .regularExpression).split(separator: "\n").map(String.init); return all.count > 1 && all.contains { !Story.tells($0) && plainly($0) } }()
    }
    private static let beside = Rx(#"(?:[,;.!?]|\b(?:and|so|but|aur|ab|toh|isliye|lekin))\s*(?:(?:and|so|but|now|please|jarvis|then|can you|could you)[, ]+)*(?:(?:(?:set|add|put|create|make|give me|schedule) (?:me |up )*|(?:i (?:want|need|would like)|i'd like) )(?:one\b|(?:an?|another) (?:\p{L}+ )?(?:reminder|alarm|timer|task|nudge|note)\b|you to\b)|(?:don'?t|do not) let me forget\b|(?:you )?do (?:the same|(?:it|that) (?:for me|now))\b)|(?:[,;.!?]|\b(?:so|but))\s*(?:(?:and|so|but|now|please|jarvis|then)[, ]+)*wake me\b"#)
    /// "Rahul said he'd send the term sheet. Follow up with him on Wednesday.": the order stands in a sentence of its own, and what somebody said in
    /// the one before. Not behind "she told me two things": there it may be hers.
    private static func ownSentence(_ s: String) -> Bool {
        let all = s.replacingOccurrences(of: #"[.!]\s+"#, with: "\n", options: .regularExpression).split(separator: "\n").map { plain(String($0)) }
        guard all.count > 1, let last = all.last, orders.matches(last), !doubt.matches(last), !isRemark(last), !FallbackParser.asksToKnow(last) else { return false }
        return !passedOn.matches(all[all.count - 2])
    }
    private static let orders = Rx(#"^(?:(?:so|please|and|then|ok|okay|jarvis)[, ]+)*(?:follow up|remind|chase|check (?:in )?with|get back to|add|put|note|schedule|book)\b"#)
    private static let passedOn = Rx(#"\b(?:told|asked|asks|tells|wants|texted|wrote|messaged|emailed) (?:me|us)\b|\bsaid(?: to me)?$|:$|\b(?:things|points|requests)$"#)
    /// "Three hours from now I want to review it": what the user means to do, asked about only when it has no time.
    static func means(_ s: String) -> Bool { let t = plain(s); return !wont.matches(t) && !doubt.matches(will.removing(from: t, with: "i will")) && !(wish.matches(t) && habit.matches(t)) && will.matches(t) }
    /// "I will not touch it", "I don't have to go".
    static let wont = Rx(#"\b(?:i|we) (?:will|must|should|need|do|am|are) not\b(?! (?:forget|miss|let))|\b(?:i|we) (?:won't|needn't|don't (?:have|need|want) to)\b(?! (?:forget|miss|let))|\b(?:i|we)(?:'ll| will)? never\b|\b(?:i'm|i am|we're|we are) not (?:going|planning|about)\b|\boff the hook\b"#)
    private static let will = Rx(#"\b(?:i|we) (?:also |really |just |still )?(?:want to|need to|have to|must|should|gotta|plan to|will|am going to)\b|^(?:(?:and|so|also|oh|ok|okay)[, ]+)*(?:need to|have to|got to|gotta|must) |\b(?:i'll|i've got to|mujhe .+\w+n[aei]|\w{2,}n[aei] (?:hai|hain|hoga|padega|hogi|padegi))\b"#)
    private static let reminds = Rx(start + #"(?:always )?remind me\b(?! of\b)|\balways remind me\b(?! of\b)|^(?!.*\b(?:didn'?t|won'?t|refused|my|did not|will not|let)\b)(?:(?:ok|okay|please|jarvis|and|oh|also)[, ]+)*(?:an? )?(?:[\w-]+ ){1,4}timer (?:for|to)\b[^.?]*, ?go$|^(?:(?:every ?day|daily|weekdays?|tomorrow|tonight) )?(?:at )?[\w: ]{1,24}, an? (?:nudge|reminder|ping|alarm) to\b|^(?:(?:and|oh|ok|okay)[, ]+)*(?:oh )?(?:and )?another (?:one|reminder) (?:(?:at|for) \d|tomorrow\b)|\byaa?d (?!dila(?:y|i\b))(?:dil\w*|kar(?:a|wa) ?(?:do|de|dena|dijiye\w*))\b|\w+ne ko (?:bol|keh)(?:na|do|dena)\b|\b(?:poke|yell at|buzz|nag) me (?:at|on|in|to|about|when|tomorrow|tonight)\b|\breminder please\b|\breminder (?:laga|daal|bana|set kar)(?:o|na| ?(?:do|de|dena|dijiye))\b|\bkeep me honest\b|\bhold me to (?:it|that)\b|\b(?:don't|do not) let (?:it|this|that|me) (?:slide|slip|forget)\b"#)

    private static let know = Rx(#"\?|\b(?:search\w*|look(?:ing)? (?:\w+ ){0,3}?(?:up|for|into)|find (?:out|me)|google|research\w*|online|internet|(?:tell|show|give|get) me|let me know|(?:want|like|need|love) to (?:know|find|see|hear|understand)|wonder\w*|curious|any (?:idea|news|update)|do you know|(?:can|could|would) you|bata\w*|pata|dhoo?ndh\w*|kitn[aei]|kaun\w*|kahan|kaise|kyu\w*|kya|kab|dekh\w*|khoj\w*|samjha\w*|net (?:pe|par)|web|bol(?:o|na)|sun(?:ao|a do))\b"#)
    /// Nothing in the words asks for the web itself.
    static func webNotSaid(_ s: String) -> Bool { !web.matches(plain(s)) }
    private static let web = Rx(#"\b(?:search|google|research|online|internet|web|net|look up|look (?:it|this|that) up|find out|khoj\w*|news)\b"#)
    private static let question = Rx(#"^(?:(?:and|so|but|also|ok(?:ay)?|hey|jarvis|then|well|now|please|um+|uh+|like)[, ]+)*(?:what|when|who|whose|which|where|why|how|is|are|was|were|do|does|did|has|have|will|would|should|can|could|kya|kab|check|compare|explain|describe|latest|current)\b"#)
    /// A question, a request, or a short topic ("the weather in Pune"). A long statement is somebody talking, perhaps the television.
    static func toKnow(_ s: String) -> Bool {
        let t = plain(s)
        return t.split(separator: " ").count <= 5 || know.matches(t) || question.matches(t) || behind.matches(t)
    }
    /// "I am going to Jaipur next month, what should I see": the question stands behind a statement, with or without a comma, and speech has no question
    /// mark. Somebody asks for themselves ("what should I", "do I need"), or a new piece of the sentence begins like a question. "He never told him where the
    /// money was" is neither.
    private static let behind = Rx(#"\b(?:what|which|where|when|who|why|how)(?: (?!i\b|we\b)[\w-]+){0,4}? (?:should|can|could|do|would|must|shall|will|am|are) (?:i|we)\b|[,;.:!] *(?:(?:and|so|but|then|also)[, ]+)*(?:(?:what|which|where|when|why|how|who)(?:'s| is| are| was| do| does| did| can| should| would| will| \w+ (?:is|are|do|does|did|can|should|would|will)| (?:much|many|long|far|often))\b|(?:is|are|do|does|can|could|will|would|should) (?:it|there|that|this|the|i|we|you|they)\b|(?:any|some) (?:\w+ )?(?:tips|ideas|advice|suggestions?|recommendations?|places|options)\b|(?:suggest|recommend|name)\b|(?:the )?(?:best|top|good|cheapest|nearest) (?:\w+ ){1,3}?(?:to|in|for|near|there|around)\b)|\b(?:so|and|but) (?:do|can|should|will|is it|is the|are there|is there) (?:i|we|worth|safe|a|any|good)\b"#)

    private static func plain(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces) }
}
