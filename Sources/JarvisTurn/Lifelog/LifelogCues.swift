import Foundation
import JarvisCore

enum LifelogCues {
    /// "Log gym 45 minutes": the user names the log.
    static let named = Rx(#"^(?:please |can you |could you )*(?:log|track|record)\b(?! (?:in|out|off|on|into)\b)(?! (?:a |the |an |my )?(?:(?:call|meeting|chat|coffee|lunch|dinner) with\b|decision|expense|task|note|reminder|deal|contact|lead)\b)|\b(?:life ?log|activity log|(?:my|the) log)\b"#)
    /// The sentence orders something else, or talks about doing it.
    static let others = Rx(#"^(?:(?:please|can you|could you|hey|hi|ok|okay|jarvis|and|so|also)[, ]+)*(?:note|remember|keep in mind|(?:make|take|add) (?:a |another )?(?:quick )?note|jot|write|remind|(?:new |add (?:a )?)?task|add (?!\S+(?: and a half)? (?:more )?(?:minutes?|hours?)\b)|create|ask|search|look (?:up|for)|google|find|read (?:me|my|the|out|back|it|that|them)|forget|restore|undelete|bring (?=(?:[\w'’]+ ){0,6}back\b)|play|open|email|text|message|schedule|draft|book|plan|let me|let's|i (?:should|need to|have to|must|want to|will|might|could)|i'(?:ll|d)|(?:what|when|where) should|should i|call (?!with\b))\b|^journal(?: entry)?:|\b(?:from|in) your memory\b|\bko bol(?:na|do|dena)\b|\byaa?d dil\w*\b"#)
    /// Money is the expense list's, also when it went for food. Not when the user says that they had it.
    static let money = Rx(#"\b(?:rupees?|rs|inr|usd|dollars?|euros?|expenses?|paid|costs?)\b|[₹$€]|\bspen[dt] (?:about |around )?[\d.,]+k?\b(?! ?(?:hours?|hrs?|h|minutes?|mins?)\b)"#)
    /// An amount for something, or a decision.
    static let otherRecord = Rx(#"\bdecision\b|^(?:please |can you |could you )*(?:log|record|track) (?:about |around )?(?:₹|\$|€|£|rs\.? ?|inr )?\d[\d,.]*k?(?: (?:rupees|rs|bucks|dollars|euros))? (?:for|on|at|towards) \D"#)
    /// "Log 350 for lunch": what it cost, not what was eaten.
    static let price = Rx(#"^(?:please |can you |could you )*(?:log|record|track) (?:₹|\$|€|£|rs\.? ?|inr )?\d{2,}(?:[,.]\d+)*k?(?: (?:rupees|rs|bucks|dollars|euros))? (?:for|on|towards) (?!\d)"#)
    static let had = Rx(#"\b(?:ate|had|drank|slept|ran|walked|went|did(?! not|n't)|worked|took)\b"#)
    /// Seeing somebody with a name is the contacts'.
    static let met = Rx(#"^(?:i )?(?:just )?(?:met|spoke|talked|had (?:a |an )?(?:quick |long )?(?:call|lunch|coffee|dinner|breakfast|meeting|chat|drinks?))\b.*\b(?:with|met|to) (?!my\b|the\b|a\b|some\b|family\b|friends\b)\w+|^(?:i )?(?:just )?met (?!my\b|the\b|a\b)\w+"#)
    /// Where a sentence with the word "that" is a thought to keep: "note that ...", "i think that ...".
    static let twoParts = Rx(#"^(.+?)[,;.]?\s+(?:(?:and|then|also)\s+)*((?:please )?(?:remind me|add (?:a |an )?(?:task|note|reminder)|make a note|note that)\b.+)$"#)
    /// "Did I run yesterday?" asks for days.
    static let didI = Rx(#"^(?:did|have) i (.+)$"#)
    /// "5 km" after a read-back.
    static let amount = Rx(#"^(?:about |around |make it )?[\w.]+(?: and a half)? ?(?:k|km|miles?|minutes?|mins?|hours?|hrs?)(?: [\w.]+ (?:minutes?|mins?))?$"#)
    static let elsewhere = Rx(#"\b(?:reminders?|tasks?|notes?|list|meeting with)\b"#)
    static let otherPart = Rx(#"\b(?:remind me|remember to|add (?:a |an )?(?:task|note|reminder)|make a note|note that)\b"#)
    static let waiting = Rx(#"^(?:what(?:'s| is)|show(?: me)?|is there anything|anything) (?:still )?(?:waiting|pending|open|to (?:tap|approve))(?: (?:in|from|for|on))? (?:my |the )?(?:life ?log|activity log|log)$"#)
    static let again = Rx(#"^(?:yes,? )?(?:please )?(?:log|add|save) (?:it|that|them) (?:again|anyway|twice|a second time)$"#)
    static let activity = Rx(#"\b(?:runs?|ran|gym|workout|walk(?:ed)?|swim|swam|yoga|cycl\w+|deep work|meetings?|screen time|meditat\w+|reading|breakfast|lunch|dinner|snack|junk|beers?|wine|coffees?|sleep|slept|mood)\b"#)
    private static let things = #"(?:tests?|scripts?|jobs?|builds?|deploy(?:s|ment|ments)?|migrations?|backups?|servers?|apps?|services?|process(?:es)?|quer(?:y|ies)|pipelines?|campaigns?|ads?|demos?|meetings?|workshops?|webinars?|calls?|sessions?|events?|sales?|models?|fans?|engines?|simulations?|crons?|containers?|agents?|bots?|jarvis|laptops?|mac(?:book)?|display|screens?|monitor|computer|phone|system|website|site)"#
    /// "Is the server running", "ran the tests", "run it by Kabir", "the campaign ran for three weeks", "swimming in emails": the verbs of sport, said
    /// of something else. Counts only where the health rules find no person doing it.
    static let reschedules = Rx(#"^(?:please |can you |could you )*(?:move|shift|push|postpone|reschedule|bump) (?:the|my|that|this) .+ (?:to|till|until|by)\b"#)
    static let notSport = Rx(#"^(?:is|are|was|were|why|what|which|who|how|does|do|can|could|will|has|did (?!i\b|an?\b|some\b|my\b|the\b)|have (?!i\b))\b|\b(?:run|ran|runs|running|walk(?:ed|ing)?|cycl(?:ed?|ing)|lift(?:ed|ing)?|swam|swim|swimming|exercis(?:ed?|ing)|climb(?:ed|ing)?|jump(?:ed|ing)?|row(?:ed|ing)?|row|hik(?:ed?|ing)|sprint(?:ed|ing)?|play(?:ed|ing)?) (?:the|an?|some|our|my|another|this|that|these|those|all|it|me|us|him|her|them|out|into|through|over|low|late|short|on|in|at|up|down|behind)\b|\b(?:walk|walked|walking|run|ran|running) \S+ through\b|\b"# + things + #" (?:(?:is|are|was|were|has|have|been|still|now|up|and|just|keeps?|kept) )*(?:ran|runs?|running)\b|\b(?:the|that|this|our|my) (?:\w+ ){1,3}?(?:ran|runs|running)\b|\b(?:ate|eat|eating) (?:my|his|her|their|your|our) words\b|\b(?:bugs?|outages?|issues?|commute|incident|traffic|paperwork|code|features?|admin|"# + things + #") (?:has |have |just |already )*(?:ate|eaten|eats?|eating)\b"#)
    static let asks = Rx(#"^(?:(?:hey|ok|okay|so|and|jarvis|please|(?:can|could) you|do you (?:know|remember)|tell me)[, ]+)*(?:where|who|whose|which|when(?:'s| is| was| are| do| does| did| will| should)|what(?:'s| is| are| was| do| does| did| kind| time| should)|why|how (?:do|does|is|are|can|should|did|much|many|long|far)|(?:am|was|will|would|can|could|should|do) i\b|(?:is|are|was|were|does|can|should|will|would) (?:my|the|there|it|this|that|a|an|i|you|we)\b)"#)
    static let asleep = Rx(#"\b"# + things + #" (?:\w+ ){0,3}?(?:sleep\w*|asleep|slept|woke|wakes?|awake)\b"#)
    /// Words of the body and its habits. A sentence lifelog could not read and that has one of them does not go on to a model.
    static let health = Rx(#"\b(?:ate|eat(?:en|ing)?|food|breakfast|lunch|dinner|supper|snack\w*|junk|sugar|sweets?|dessert|pizza|burgers?|calories|diet|beers?|wine|whisk\w+|vodka|rum|cocktails?|drinks?|drank|drunk|drinking|alcohol|hungover|hangover|coffees?|chai|slept|sleep\w*|nap(?:ped|s)?|woke|insomnia|mood|anxious|smok\w+|cigarettes?|vap\w+|weigh\w*|kilos|calmer|exhausted|khaya|khana|soya|piya|daaru)\b"#)
    static let corrects = Rx(#"^(?:no|nope|nahi|nahin|arre|sorry|wait|oops|actually|hmm|undo|scratch|take (?:it|that) back|delete|remove|erase|scrap|drop|change|correct|fix|make (?:it|that)|move|i (?:meant|mean|said|logged)|it (?:was|should)|that (?:was|should|is)|that's|add \S+(?: and a half)? (?:more )?(?:minutes?|hours?)|last wala|do nahi)\b|\bwas actually\b"#)
    /// "Oh, and a banana after", on the sentence as it was said.
    static let adds = Rx(#"^\s*(?:oh,? )?and an? \w"#)
    /// "Make it 4 pm", "change the decision to 75%": the words of a reminder, a date or another list, not of an amount.
    static let notMine = Rx(#"\b\d{1,2}(?::\d\d)? ?[ap]m\b|%|\bpercent\b|\bo'?clock\b|\b(?:mon|tues|wednes|thurs|fri|satur|sun)day at\b|\blater\b|\b(?:decision|deal|deals|expense|application|follow-?up|note|notes|reminders?|tasks?|title)\b|\b(?:everything|all of it)\b"#)
    static let filler = Rx(#"^(?:ugh|oh|um+|uh+|hmm+|haha|well|so|okay|ok|yeah|yes|honestly|anyway|man|damn|sorry|please|jarvis|today|aaj)[.,! ]*$"#)
    static let removes = Rx(#"^(?:please )?(?:delete|remove|erase|scrap|drop)\b"#)
    static let removesOn = Rx(#"^(?:please )?(?:delete|remove|erase|scrap|drop) (?:my |the )?(today|yesterday|(?:mon|tues|wednes|thurs|fri|satur|sun)day)'?s? (.+)$"#)
    /// "Gym three times a week" is an aim, not a visit.
    static let often = Rx(#"\b(?:times|days|baar|once|twice) (?:a|per|every|each) (?:week|month)\b|\bevery (?:day|morning|evening|night|week|weekday)\b"#)
    /// A habit to begin, to end, or to be told about. "I want to start ..." is an aim for the log only when it says how often.
    static let habit = Rx(#"^(?:please )?(?:stop (?:tracking|counting)\b|(?:drop|remove|end) the habit\b)|\b(?:hold me to (?:it|that)|keep me honest|habit track|track kar(?:o|na)|as a habit|new habit)\b|^(?:please )?start tracking\b|^(?:i want to|i'd like to|help me) start (?!.*\bremind\b).+\b(?:every|each|daily|roz)\b|^(?:how am i doing (?:on|with)|am i on track (?:for|with)|how are my (?:habits|runs|rules))\b"#)
    /// "Am I on track for my three runs this week": a habit of the log. "For the half marathon" is a goal.
    static let ownRule = Rx(#"\b(?:habits?|rules?|runs|walks|routine|streak|times|days|every|each|daily|this week)\b"#)
    static let saved = Rx(#"^(?:(?:wait|hey|ok|okay|so|and|but)[, ]+)*(?:(?:did|has|is|was) (?:that|it|this) (?:get |been |even )?(?:saved?|logged|log|recorded|stored|go in|in the log)|did you (?:save|log|record|get) (?:that|it|this))(?: or not| now| yet)?$"#)
    static let week = Rx(#"^(?:(?:so|and|hey)[, ]+)*how (?:was|is|did) (?:my|this) week(?: go(?:ing)?| been| so far)?$"#)
    static let overwork = Rx(#"\b(?:am i|have i been|i'm|i am) (?:over ?working|working (?:too (?:much|hard|many)|(?:way |far )too (?:much|many)))\b"#)
    static let undoes = Rx(#"^(?:please )?(?:undo(?: (?:that|it|this))?|take (?:that|it) back|scratch that)$"#)
    /// "Deck khatam karun ya pehle run pe jaun?" (shall I): nothing has happened yet.
    static let weighing = Rx(#"\b(?:jau+n?|jaau+n?|karu+n?|khau+n?|piyu+n?|sou+n?)\b"#)
    /// "I'm dying to try that biryani place."
    static let wish = Rx(#"\b(?:dying to|wanna|craving|(?:want|love|like|hoping|planning) to)\b"#)
    /// "Paid the electricity bill": an errand. With an amount it is an expense.
    static let paidBill = Rx(#"^(?:i )?(?:just |finally )?paid (?:the |my |our )?(?:[a-z]+ ){0,3}(?:bills?|rent|taxes|tax|insurance)(?: today| yesterday)?$"#)
    static let closeOnes = Rx(#"\b(?:partner|wife|husband|girlfriend|boyfriend|spouse|date night|mom|mum|mother|dad|father|parents?|kids?|family|friends?)\b"#)
    /// Thinking aloud about a rule is not making one.
    static let hedged = Rx(#"\b(?:should|maybe|perhaps|might|could|would|if|think|thinking|wonder|wish|trying|people|everyone|he|she|they)\b"#)
    /// "How much went on food" is the expense list's.
    static let hoursOn = Rx(#"^(?:please )?(?:log|record|track) ((?:\d+(?:\.\d+)?|an?|one|two|three|four|five|six|seven|eight)(?: and a half)? (?:hours?|minutes?|mins?)) (?:on|for|of) (.+)$"#)
    static let spending = Rx(#"\bhow much (?:money )?(?:went|did i spend|have i spent|do i spend|was spent)\b|^(?:the |our |my )?(?:team )?(?:breakfast|lunch|dinner|coffees?|snacks?|drinks) (?:with|for) (?:\S+ ){1,4}?(?:cost(?: me| us)?|came to|was) (?:about |around )?(?:(?:₹|rs\.?|inr|\$|€|£) ?)?\d{3,}(?: (?:rupees|rs|dollars|euros|bucks))?$|^(?!.*\b(?:ml|mg|g|grams|calories|kcal|cals?|steps|minutes|mins|cups?)\b)(?:the |a |an )?(?:coffees?|chai|tea|lunch|dinner|breakfast|snacks|drinks) (?:₹ ?|rs\.? ?)?\d{2,5}(?: (?:rupees|rs))?,(?: and)? (?:the |a |an )?[a-z]+ (?:[a-z]+ )?(?:₹ ?|rs\.? ?)?\d{2,5}\b"#)
    /// Reasons that make a question worth asking; the others mean that the sentence was not about the log.
    static let askable: Set<String> = ["ambiguous_date", "future_date", "ambiguous_unit", "ambiguous_quantity", "implausible_quantity", "low_confidence_stt", "did_it_happen"]
}
