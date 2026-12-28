import Foundation

public struct FallbackParser: Sendable {
    public let resolver: TimeResolver
    public init(resolver: TimeResolver) { self.resolver = resolver }

    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }

    static let undo = rx(#"^(?:(?:oops|whoops|sorry|no|wait|oh|actually|hey|please|arre)[, ]+)*(?:undo(?: (?:(?:that|this|(?:the|my) last) (?:rename|move|edit|change|delete|deletion|reschedule|tick|reminder|task)|that|it|this|the last (?:one|thing)|what you just did))?|take (?:that|it) back|scratch that|revert (?:that|it)|(?:isko |usko |ise |use |ye |yeh |wo |woh )?(?:undo kar ?(?:do|o|dena)?|wapas (?:kar ?(?:do|o)|lao|la do)))(?: please)?$"#)
    /// "Yes", "yeah go for it", "haan kar do": every word of the sentence says yes. "Yes, but not that one" does not match.
    static let yes: NSRegularExpression = {
        let first = "that'?s (?:right|correct)|yes|yeah|yep|yup|yea|sure(?: thing)?|do it|confirm(?:ed)?|go ahead|go for it|please do|correct|that one|of course|absolutely|definitely|certainly|ok|okay|alright|all right|sounds good|exactly|bang on|spot on|perfect|haan|haa|han|ji|ji haan|bilkul(?: (?:theek|sahi))?|aage badho|sahi hai|theek hai|thik hai|kar do|kardo|kar dijiye"
        let more = "please|sir|jarvis|do that|i am|i'?m (?:sure|certain)|that'?s (?:right|correct|fine|it|the one)|right|thanks|thank you|you can|(?:set|put) (?:it|them) up|add (?:it|them)(?: all)?|all of them|both of them|all (?:two|three|four|five|\\d)|both|(?:delete|remove|clear) (?:it|that|them|both|all|this)(?: of them)?|(?:delete|remove|hata) (?:kar )?(?:do|dijiye)"
        return rx("^(?:" + first + ")(?:[, ]+(?:" + first + "|" + more + "))*$")
    }()
    static let no: NSRegularExpression = {
        let first = "no|nope|nah|cancel(?: that)?|never ?mind|don'?t(?: do (?:it|that))?|do not(?: do (?:it|that))?|leave it|stop|keep (?:it|them|that|both|all)|forget it|not now|nahi|nahin|nahi+n?|mat karo|mat karna|rehne do|jaane do|chhodo"
        // "No, that's okay" turns an offer down. "That's okay" alone does not say which way.
        return rx("^(?:" + first + ")(?:[, ]+(?:" + first + "|please|sir|jarvis|thanks|thank you|leave them|alone|way|(?:that|it)(?:'?s| is) (?:ok|okay|fine|all ?right)))*$")
    }()
    /// A yes that is also just politeness. Without a question it answers nothing.
    static let polite = rx("^(?:ok|okay|alright|all right|sounds good|theek hai|thik hai|of course|absolutely|definitely|certainly|exactly|bang on|spot on|perfect|sahi hai|sure(?: thing)?|correct|haan|ji|bilkul)(?:[, ]+(?:thanks|thank you|jarvis|sir|then))*$")
    static let mercyOn = rx(#"^(?:please )?(?:(?:turn|switch|set)(?: the)? mercy(?: mode)? on|(?:turn on|switch on|enable|start)(?: the| my)? mercy(?: mode)?|mercy(?: mode)?(?: on)?)\b(?!\s+off)|^(?:please )?(?:be nice|stop nagging|go easy|(?:it'?s been |it was |i'?m having |having )?(?:a )?rough day|i['’]?m swamped|ease up)(?:[, ]+(?:(?:to|on|with) me|me|a (?:bit|little)|please|jarvis|(?:just )?(?:for )?(?:today|tonight|now|this (?:week|morning|afternoon|evening))|for a (?:bit|while)|(?:at|with) (?:work|the office|home|meetings|calls|things|stuff)|already|okay|ok|will you|would you))*$"#)
    // Memory. "remember to ..." is a task and is not matched here; "remember that ..." is a fact.
    static let remember = rx(#"^(?:please )?((?:remember|note|keep in mind|bear in mind|make a note|take note|don'?t forget)(?: of)?(?: that|:))\s+(.{3,})$"#)
    static let rememberFyi = rx(#"^(?:fyi|for the record)[, :]+(.{3,})$"#)
    static let recall = rx(#"^(?:what|which)(?: things| facts)? (?:do you|did i|have you) (?:remember|know|recall|tell you|told you|noted|remembered)(?: about me)?(?: so far)?$|^what (?:facts|notes) (?:do you have|have you (?:got|kept))|^(?:list|show|read)(?: me)?(?: my| your)? (?:memories|facts|notes about me)$|^what do you know$"#)
    static let forgetFact = rx(#"^forget (?:that|what i (?:said|told you) about|the fact (?:that|about))\s+(.{2,})$"#)
    /// "Good morning, ...": what stands behind it decides, and only without anything there it is small talk. "Thanks for the reminder" stays whole.
    static let greeting = #"(?:hello|hi|hey|good (?:morning|evening|afternoon|night)|thanks(?: a lot| so much)?|thank you(?: so much| very much)?|cheers)(?: (?:there|jarvis|sir))*"#
    static let greeted = rx("^(?:" + greeting + #"[,.!]*\s+)+(?!(?:so much|very much|a lot|again|for|to|there|jarvis|sir|note|card|letter|e?mail|message|gift|speech|post)s?\b)(?=\w)"#)
    static let chatty = rx(#"^(?:thanks|thank you|cheers|hello|hi|hey|good (?:morning|evening|afternoon|night)|how are you|you there|are you there|who are you)\b"#)
    static let mercyOff = rx(#"^(?:please )?(?:mercy(?: mode)? off|(?:turn|switch|set)(?: the)? mercy(?: mode)? off|(?:turn off|switch off|disable|stop|end|cancel)(?: the| my)? mercy(?: mode)?|back to normal|nag me|no (?:more )?mercy|be mean(?: again)?)$"#)
    // Everyday ways to switch quiet hours (22:00 to 08:00 by default) off and on. Found by hand: "turn quiet hours off" used to do nothing.
    static let quietOff = rx(#"^(?:please )?(?:quiet(?: hours| mode)? (?:off|disabled)|(?:turn|switch|set|put)(?: the)? quiet(?: hours| mode)? off|(?:turn off|switch off|disable|stop|end|cancel|drop)(?: the| my)? quiet(?: hours| mode)?|no (?:more )?quiet(?: hours| mode)?)$"#)
    static let quietOn = rx(#"^(?:please )?(?:quiet(?: hours| mode)? (?:on|enabled|back on)|(?:turn|switch|set|put)(?: the)? quiet(?: hours| mode)? (?:back )?on|(?:turn on|switch on|enable|start|resume|restore)(?: the| my)? quiet(?: hours| mode)?|stop (?:reminding|nagging|pestering) me (?:at night|overnight)|(?:do not|don'?t) (?:remind|nag|pester|disturb) me (?:at night|overnight)|no reminders (?:at night|overnight))$"#)
    private static let listed = #"(?:tasks?|list|reminders?|to-?dos?|agenda|schedule)"#
    private static let whose = #"(?: (?:all|my|the|your|of|our|open|pending|overdue|upcoming|due|other|remaining|next|full|whole|entire|(?:today|tomorrow|tonight|this week|next week|(?:mon|tues|wednes|thurs|fri|satur|sun)day)(?:['’]?s)?))*"#
    /// "Read the contract by Friday" and "show Asha the flat at 6" are things to do: a listing names the list, or nothing at all.
    private static let listing = "(?:list|show|read)(?: out)?(?: me| us)?" + whose + "(?: " + listed + #"\b|(?: [\w'’-]+){1,4}? (?:tasks|reminders|to-?dos|list|items|things|errands|chores|deadlines|alarms|timers|meetings?|appointments?)(?= (?:for|by|due|on|from|at|in|of|this|next|today|tonight|tomorrow|please|again|now)\b|$)| (?:for )?(?:today|tomorrow|tonight)$| everything\b| (?:what['’]?s|what (?:is|do|have))\b|(?<=\bmy) (?:day|plan)\b|$)"#
    static let query = rx("^(?:" + listing + #"|(?:tell|give) me"# + whose + "(?<=\\b(?:my|the|all|s)) " + listed + #"\b|what(?:['’]?s| are| is)"# + whose + "(?<=\\b(?:my|the)) " + listed + #"\b|(?:what|which) (?:reminders?|tasks?|to-?dos?)\b(?!.*\b(?:did|done|finish\w*|complete\w*|yesterday)\b)|what have i got\b|what(?:['’]?s| is| are)? (?:due|on my (?:list|plate|agenda)|left|next|pending|open|overdue|on(?! (?!(?:my|for|the|today|tonight|tomorrow|this|next|mon|tue|wed|thu|fri|sat|sun))))\b|(?:do i have|have i got|is there) anything (?:due |on |planned )?(?=(?:for |on )?(?:today|tomorrow|tonight|this|next|mon|tue|wed|thu|fri|sat|sun))|what (?:all )?do i (?:have|need to do)\b|any(?:thing)? due\b|any (?:reminders?|tasks?|to-?dos?)\b|what am i (?:forgetting|missing)|am i (?:forgetting|missing) anything)"#)
    /// "Give me" only with a length or "until": "give me the investor list at 5" snoozed the task about that list.
    static let snooze = rx(#"^(?:snooze|remind me again|give me(?= (?:(?:about|just|another|at least|maybe) )*(?:(?:\d+|an?|half|one|two|three|four|five|six|seven|eight|nine|ten|fifteen|twenty|thirty|forty|sixty|ninety|some|few|couple)(?:[ -](?:\d+|more|extra|of|an?|half|quarters?|and|few|couple|five|little|solid|good))* ?(?:s|sec(?:ond)?s?|m|min(?:ute)?s?|h|hours?|hrs?|days?|weeks?|moment|bit|while)\b|(?:(?:some|a little|a bit) )?more time\b|until\b|till\b|\d{1,3}$))|ping me again|hold off)\b(.*)$"#)
    /// "Snooze mat karo"
    private static let noSnooze = rx(#"^\s*(?:mat|nahi+n?|nhi)\b|\b(?:mat|nahi+n?|nhi) (?:karo|karna|kar|kijiye)$"#)
    /// Asked of Jarvis and no order the rules know: nothing further down may make a task or a report of it.
    static let giveMe = rx(#"^give me\b"#)
    static let amountAlt = #"\d+|an?|half an?|one|two|three|four|five|six|seven|eight|nine|ten|fifteen|twenty|thirty|forty five|forty"#
    static let duration = rx(#"(?:in|for|by)?\s*("# + amountAlt + #")\s*(min(?:ute)?s?|hours?|hrs?)\b(?:\s*more)?"#)
    static let pingMe = rx(#"^(?:ping|remind) me(?: again)? (?:in|after)\s+("# + TimeWords.length + ")$")
    /// "Remind me later": of what has just rung.
    static let later = rx(#"^(?:remind|ping|nudge|tell) me(?: again)? (?:later(?: on)?|(?:in|after) (?:a (?:bit|while|little while)|some time))$"#)
    /// "Don't remind me about the gym", "stop reminding me to call the bank": the reminder is not wanted.
    private static let notWanted = rx(#"^(?:(?:you )?(?:don['’]?t|do not|need not|needn['’]?t|no need to)(?: (?:have|need) to)? (?:remind|nag|nudge|ping) me(?: again| anymore)?|(?:stop|quit) (?:reminding|nagging|nudging|pinging) me)\b(.*)$"#)
    private static let ofIt = rx(#"^ (?:about|of|to) (?!(?:it|that|this|them|these|those|any\w*|every\w*|all)\b)(.+?)(?: any ?more| again)?$"#)
    /// The name in it. "": it says no more than that, or only for a while ("until five"), which is no order to delete.
    static func unwanted(_ s: String) -> String? {
        guard let m = notWanted.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        let rest = (s as NSString).substring(with: m.range(at: 1))
        guard let n = ofIt.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)) else { return "" }
        let name = (rest as NSString).substring(with: n.range(at: 1)).replacingOccurrences(of: #"(?:[, ]+(?:at all|ever|please|thanks|thank you|jarvis))+$"#, with: "", options: [.regularExpression, .caseInsensitive])
        let limited = name.range(of: #"\b(?:until|till|unless|before|after|while|when|if|now|yet|and|but|so|because|or|just|only|instead|then|yet|during|right (?:away|now)|immediately|temporarily|briefly|early|late|often|once|twice|every|each|today|tonight|(?:this|next|the (?:whole|entire|rest of)) (?:morning|afternoon|evening|night|day|week|weekend|month|year|time|hour)|for (?:the )?(?:an?|another|some|any|now|this|that|time|moment|next|rest|day|week|weekend|month|today|tonight|long|ages|good reason|few|couple|half|\d+|one|two|three|four|five|six|seven|eight|nine|ten|\w*teen|twenty|thirty|forty|fifty|sixty|ninety|minutes?|hours?|days|weeks|months)|(?:on|by|over|via|through) (?:my |the )?(?:phone|mobile|mac|laptop|watch|e?mail|voice|text|speaker)|(?:out )?(?:loud|aloud))\b|,"#, options: [.regularExpression, .caseInsensitive]) != nil
        return limited || TimeWords.firstLength(in: name) != nil || TimeResolver(timeZone: .current).extract(from: name).whenText != nil ? "" : name
    }
    static let notNeeded = rx(#"^(?:i )?(?:don'?t|do not|no longer) need (.+?)(?: anymore| any more)?$"#)
    static let completeD = rx(#"^(?!.*\b(?:to be|must be|should be|needs?|will be|gets?|getting|isn'?t|not|never)\b)(.+?)\s+(?:was |is |has been )?(?:sent|paid|submitted|booked|called|emailed|filed|handled|done|finished|complete|completed)$"#)
    /// "Change" only with "to": "change the oil by Friday" is a thing to do.
    private static let moves = #"(?:push|move|reschedule|postpone|prepone|delay|bump|shift|bring(?=.* (?:forward|ahead) to )|change(?=.* to )(?!.* (?:by|for|until|till) ))"#
    static let reschedule = rx("^" + moves + #"\s+(.+?)\s+(?:to|until|till|for|by)\s+(.+)$"#)
    /// "Move the reminder for the dentist to five": the time stands behind the last "to".
    static let rescheduleTo = rx("^" + moves + #"\s+(.+)\s+to\s+(.+)$"#)
    /// "push the call by 30 minutes", "move it back an hour", "2 hours later": counted from its own time, not from now.
    static let shiftBy = rx(#"^(?:push|move|reschedule|postpone|prepone|delay|bump|shift|bring(?=.* (?:forward|ahead|earlier)\b))\s+(.+?)\s+(?:(?:back|forward|ahead|up|out)\s+)?(?:by\s+)?("# + TimeWords.length + #")(?:\s+(later|earlier|back|forward|ahead|sooner|more))?$"#)
    static let stopTimer = rx(#"^(?:stop|end|kill|cancel) (?:the |my |that )?((?:[\w-]+ ){0,4}(?:timer|alarm))$"#)
    /// A clear order of something to do, without "remind me".
    static let bareTask = rx(#"^(?:call(?! (?:me|it|yourself|you|off)\b)|phone|ring|text|message|whatsapp|email|mail|buy|purchase|pay(?! attention)|book|order|renew|submit|pick up|drop off|collect|return|visit|chase|ask(?! (?:me|yourself|you)\b)|wash|water|clean|fix|repair|print|sign|file|review|schedule|reply to|send|post|share|charge|pack|cook|iron|take out|feed|prepare|finish|write(?! (?:a|an|another) (?:\w+ )?(?:poem|joke|song|story|haiku|limerick|essay)\b)|wake (?:me|us)(?: up)?)\s+(?!(?:me|us|your|yourself|from|arrived|came|has|have|had|did|got|went|club|said|says|failed|works?)\b)\S.*$"#)
    /// Shown, listed and read is what Jarvis is asked for, so none of it is saved unless it is surely the user's own: a document to read, or what
    /// somebody else said, and then only with an hour or a "by".
    static let timedTask = rx(#"^(?:read (?:the|my|our|this|that|a|an) (?:[\w'’]+ ){0,2}?(?:contract|lease|agreement|book|novel|chapter|article|paper|manual|thesis|policy)$|listen to (?!(?:me|us|it|you)\b|.*\b(?:weather|news|time|list|tasks?|reminders?|messages?|e?mails?|texts?|notes?|notifications?)\b)|be nice to (?!me\b))\S*.*$"#)
    /// "Write a detailed comparison of ...", "explain ...", "tell me ...": an answer or a text is wanted, and no reminder.
    private static let writing = #"(?:comparison|summary|summaries|essay|explanation|analysis|overview|description|paragraph|story|poem|joke|song|haiku|limerick|list|table|breakdown|outline|introduction|definition|translation|guide|tutorial|review|critique|recipe|code|script|function|program|caption|tweet|slogan|answer|report on|report about|pros and cons)"#
    static let wantsAnswer = rx(#"^(?:show|list|read|explain|compare|contrast|describe|summari[sz]e|define|translate|analy[sz]e|outline|discuss|suggest|recommend|brainstorm|generate|calculate|elaborate|tell (?:me|us)|teach me|help me|walk me through|i need you to|i want you to)\b"#)
    static let wantsText = rx(#"^(?:(?:write|create|prepare|make|draft|compose|produce|put together|i need|i want|give me)(?: me| us)?(?: up| out| down)? (?:(?:a|an|another|some|the|two|three) )?(?!(?:[\w'’-]+ ){0,4}?(?:reminder|task|to-?do|alarm|timer|note)\b)(?:(?!to\b)[\w'’-]+ ){0,4}?"# + writing + #"\b|write (?:me|us|about)\b)"#)
    /// "Write a blog post": with a time it is the user's, without one nobody knows.
    static let writeOne = rx(#"^write (?:up |out )?(?:a|an|another|some)\b"#)
    /// Never a thing to put on a list, whoever is thought to be meant. The crisis check comes first; this holds where it is not asked.
    static let gone = rx(#"^(?:(?:just|please|finally|really|simply|to|not|maybe|also) )*(?:disappear|vanish|cease to exist|stop existing|stop living|not exist|die|sleep forever|(?:kill|hurt|harm|cut|hang|end) myself|end (?:it(?: all)?|(?:my|this) life|everything)|not be here(?: any ?more)?|not wake up|(?:leave|quit|exit|escape|depart) this (?:life|world|existence)|(?:get|go|escape|be|check|depart|break|run|fade|walk|move|step|slip)(?: \w+){0,2}? (?:out of|away from|from|off|done with|rid of) this (?:life|world|existence))\b(?! (?:insurance|cup|tour|map)\b)"#)
    static let report = rx(#"[.?!]\s+\S|\b(?:is|are|was|were|done|completed|added|noted|filed|moved|deleted|remains|overdue)\b|, (?:sir|boss|madam|ma'?am)$|\""#)
    /// "dentist tomorrow at 4": an appointment. Only with a time.
    static let event = rx(#"^(?:(?:my|a|an|the) )?(?:[\w']+ ){0,2}?(?:meeting|appointment|dentist|flight|train|interview|lunch|dinner|breakfast|standup|exam|class|party|wedding|haircut|demo|webinar|deadline)\b(?!.*\b(?:was|were|is|are|went|did|had|has|got|cancelled|canceled|postponed|shifted|moved|over|kya|kab|nahi)\b).*$"#)
    /// "No dentist appointment tomorrow at 5 anymore": there is none, so nothing is set. "No, dentist tomorrow at 5" corrects something and is one.
    static let noEvent = rx(#"^no (?!\d)|\b(?:not )?any ?more$"#)
    /// "I had lunch with my brother today", "we missed the flight": told, and nothing to be reminded of.
    /// "Planned demo on Friday" and "my booked flight" name the thing, so a verb in "-ed" needs somebody in front of it.
    static let toldEvent = rx(#"^(?:had|have had|was|were|went|did|got|ate|took|gave|made|left|met|saw) |^(?!(?:my|our|the|an?|his|her|their|your|this|that|next)\b)[\w']+ (?:had|have had|was|were|went|did|got|ate|took|gave|made|left|met|saw|"# + verbInEd + #") "#)
    /// "I have three meetings today": how the day is. With an hour it is an appointment.
    static let haveToday = rx(#"^(?:(?:please|jarvis|hey jarvis|and|so|well|also),? )*(?:i|we)(?:['’]ve| have) (?!(?:got )?to\b).*$"#)
    /// "mummy ko call karna hai", "doodh lana hai"
    static let hindiTask = rx(#"^(?!.*\b(?:kya|kab|kahan|kaun|kyun|kaise|kitna|kitne|nahi|nahin|mat)\b)(.*\b(?:karna|karni|karne|lana|laana|lani|jaana|jana|dena|deni|bhejna|bhejni|lena|leni|kharidna|milna|bharna|bharni|banana|likhna|padhna|uthna|dhona|nikalna|pahunchna))(?: (?:hai|h|hoga|padega))?\b(.*)$"#)
    static let hindiWake = rx(#"\b(?:utha|jaga)(?:na| ?dena| ?do|o)?$|\balarm\b.*\b(?:laga|lagao|lagana|set kar)(?: ?(?:do|dena|o))?$"#)
    static let timerWord = rx(#"\btimer\b"#), alarmWord = rx(#"^(?:ka )?alarm (?:laga|lagao|set|lagana)(?: ?(?:do|dena|kar do|karo))?$|^(?:(?:set|put|make|create|add|start)(?: me)?(?: up)? )?(?:(?:an?|the|my) )?alarm\b"#)
    static let delete = rx(#"^(?:delete|remove|cancel|drop|forget(?: about)?|scrap|get rid of|throw away|wipe|clear|discard|trash)\s+(.+)$"#)
    /// "I have a home loan of 40000 a month": what somebody has is a fact. An errand says "to" ("I have a form to send") or when.
    private static let hasThing = rx(#"^(?:(?:and|so|but|well|also)[, ]+)?i(?:['’]ve| have)(?: got)? (?!to\b)(?!.*\bto (?!me\b|us\b|it\b|the\b|my\b|be\b|a\b)\w+)"#), comesBack = rx(#"\b(?:every|each|daily|nightly|weekly|monthly|yearly|weekdays?)\b"#)
    static let addLead = rx(#"^(?:please\s+|jarvis,?\s+|hey jarvis,?\s+)?(?:(?:set|put|make|create|add)(?: me)?(?: up)?(?: a| an)? (?:reminder|task|note)(?:\s+(?:for|to|about|that))?|remind me|reminder|add|create|note|make a note|i need|i(?:['’]ve| have) got(?= to\b)(?! to (?:say|admit|be honest|confess|go|tell you|ask you|talk to you|stop (?:doing )?(?:this|that|it))\b)|i have|i must|i should(?! really\b)|i gotta|don'?t forget|don'?t let me forget|do not let me forget|make sure i|remember)(?![\w'’])(?:\s+(?:to|that|about)\b)?\s*(.*)$"#)
    private static let verbInEd = #"(?!(?:ahmed|moham+[ae]d|muham+[ae]d|hamed|fred|jared|ted|ned|seed|feed|red|bed|shed|speed)\b)\w+ed"#
    /// "I have no idea what to say", "I should have called Asha", "I must say it went well": a remark, and no duty.
    /// "I should have Ahmed over for dinner" and "I must have seed funding by Friday" are duties: a name or a thing in "-ed" is no verb.
    static let remark = rx(#"^(?:please\s+|jarvis,?\s+|hey jarvis,?\s+)?i (?:have (?:no|never|not|been|had|nothing|always(?! to\b)|a (?:feeling|hunch|doubt|question)(?! (?:for|to)\b))|must (?:say|admit|confess|not(?! (?:forget|miss)\b)|have (?:been|"# + verbInEd + #"))|should (?:not(?! (?:forget|miss)\b)|have (?:"# + verbInEd + #"|been|gone|done|said|sent|paid|told|taken|made|kept|known|written|bought|given|thought)))\b"#)
    /// "I have a presentation on Friday and I'm already nervous": behind the thing stands how somebody feels about it. That is told, and asks for nothing.
    /// "I have a call at 5 and I need the deck" goes on with a duty, and stays one.
    static let feelsAboutIt = rx(#"^(?:(?:and|so|but|well|also)[, ]+)*(?:i|we)(?:['’]ve| have)(?: got)? (?!(?:got )?to\b).*?(?:[,;.]|\b(?:and|but|so|because|which)\b)[, ]*(?:(?:and|but|so|because) )*(?:(?:\S+ ){0,4}?(?:nervous|anxious|worried|scared|afraid|stressed|terrified|dreading|panicking|freaking out|overwhelmed|tense|excited|tired|exhausted|unprepared|unsure|upset|sad|struggling|not (?:ready|prepared|sure|sleeping|looking forward))\b|(?:i|we) (?:(?:already|really|just|still|also|honestly) )*(?:feel|hate|dread|love|wish|can['’]?t (?:sleep|stop|focus|relax|think|eat|breathe)|don['’]?t (?:feel|know (?:how|what|if|why)))\b|(?:it|this|that) (?:makes me|feels|stresses|scares|worries)\b)"#)
    static let wantsToKnow = rx(#"^remind me(?: again)?[, ]+(?:what|who|whom|whose|which|where|whether|how (?:much|many|long|far|do|does|did|is|are|was)|when(?: exactly)?(?:'s| (?:is|are|was|were|do|does|did|will|(?:the|my|our|that) (?:\S+ ){1,5}?(?:is|are|was|starts?|begins?|has to|needs to|should|ends?)(?: (?:due|be|supposed|on|to be|again|scheduled|happening|start|end)\b|[ ?.]*$))))\b(?! to (?!be\b))"#), knowsWhen = rx(#"^remind me(?: again)?[, ]+(?:what time|when)\b"#)
    public static func asksToKnow(_ s: String) -> Bool { hit(wantsToKnow, s.replacingOccurrences(of: #"^(?:(?:hey|ok|okay|jarvis|please|so|and|um+|uh+|can you|could you)[, ]+)+"#, with: "", options: [.regularExpression, .caseInsensitive])) }
    /// A short answer to a reminder that just fired: "done", "did it", "I called him". No task is named, the last nag is meant.
    static let doneBare = rx(#"^(?:(?:ok|okay|yes|yep|yeah|right|alright|hey jarvis|jarvis),? )*(?:(?:i(?:'m| am|'ve| have)? )?(?:all )?(?:done|finished)|did it|done it|it'?s done|(?:i )?(?:did|finished|handled|completed|done|sorted) (?:it|that|this))(?: (?:now|already|just now|thanks|thank you))?$"#)
    /// What the user reports as done.
    static let doneVerbs = #"sent|did(?!\s+(?:i|we|you|he|she|they|anyone|someone)\b)|finished|called|paid|emailed|submitted|done with|completed|booked|bought|wrote|fixed|handled|dealt with|took care of|picked up|ordered|signed|cleaned|reviewed|posted|filed|renewed|took|taken|ate|drank|watered|walked|returned|replied to|delivered|shipped|deployed|merged|updated|uploaded|washed|packed|printed|confirmed|cancelled"#
    /// "I called mom tomorrow at 6" is a misheard "I'll call": nothing can be done already on a day to come. "The table for tomorrow" may well be booked.
    static let toCome = rx(#"(?<!\bfor )(?<!\bdue )(?<!\bof )\b(?:(?:the )?day after tomorrow|tomorrow|next (?:week|month|(?:mon|tues|wednes|thurs|fri|satur|sun)day))\b(?!['’]s?)"#), arranged = rx(#"\b(?:booked|ordered|confirmed|cancelled|bought|sent|renewed|updated)\b"#)
    /// "The slides for the review next week", "Ravi about tomorrow", "the report which they want tomorrow": the day belongs to the thing, not to the doing.
    private static let ofTheThing = rx(#"\b(?:for|about|regarding|concerning|of|due|before|after|until|till|which|that|who|so|he|she|they|we|it|is|are)\b"#)
    static func saidTooEarly(_ text: String) -> Bool {
        guard let m = toCome.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), !hit(arranged, text) else { return false }
        return !hit(ofTheThing, (text as NSString).substring(to: m.range.location))
    }
    static let completeA = rx(#"^(?:(?:yes|yeah|yep|yup)[, ]+(?=i\b))?(?:i\s+)?(?:have\s+|just\s+|already\s+|all\s+)*("# + doneVerbs + #")\s+(.+)$"#)
    /// "I have ordered the paper", "I've already paid the rent": one plain report, and not a new task. "I have paid leave to apply for" and "I have signed
    /// copies" are none, and whatever says more than one thing, or only half of it, is left to the rules below.
    static let reports = rx("^(?:i|we)(?:['’]ve| have) (?:just |already |finally |now |also |actually |recently )*(?:done(?= (?:the|my|our|this|that|these|those)\\b)|mailed|written|made|read|eaten|" + doneVerbs + #") ((?:the|a|an|my|our|your|his|her|their|its|this|that|these|those|both|it|him|them)\b.*|(?!.* to \w).+)$"#)
    static let moreThanAReport = rx(#"[,;]\s*\D|(?<!\b(?:dr|mr|ms|mrs|st))\.\s|\b(?:and|but|then|now|not|except|half|partly|partially|part|most|some|almost|nearly|wrong|wrongly|incorrectly|badly|yet|by mistake|remind|have|has|need|needs|must|should|will|want|because|so|if|when|before|after|until|for|about)\b"#)
    /// "... for this month, thank you".
    static let afterAReport = rx(#"(?:[,. ]+(?:thanks|thank you|jarvis|sir|for (?:this|last|the) (?:week|month)|for today))+[.! ]*$"#)
    static let saysDone = rx(#"\s(?:done|complete|completed|finished)$"#)
    /// "Not done", "almost finished", "80% done", "get payroll done": the opposite of a report.
    static let notYetDone = rx(#"\b(?:not|never|almost|nearly|half|partly|partially|mostly|barely|hardly|\w+n['\x{2019}]t|(?:is|are|was|were|has|have)nt|\d+ ?(?:%|percent))(?: (?:yet|quite|fully|entirely|really|all|even|been|being|half|completely|properly))* (?:sent|paid|submitted|booked|called|emailed|filed|handled|done|finished|complete|completed)$|^(?:(?:let['\x{2019}]?s|i|we|you|please|to|should|must) )*(?:get|want|need)\s"#)
    /// "Is payroll done", "did Kabir send the contract": the recogniser often drops the question mark.
    static let asksIfDone = rx(#"^(?:(?:is|are|was|were|when|what|who|which|where|why|how)\b|(?:has|have) (?:the|my|our|his|her|their|that|this|i|we|you|he|she|they|it|any\w*|some\w*)\b|has \S+ |did (?:\S+ ){1,3}(?:send|pay|sign|finish|submit|reply|write|buy|get|go|come|say|fix|approve|deliver|complete|confirm|renew)\b)"#)
    static let completeB = rx(#"^(?:mark|check off|tick off|cross off|set(?=.*\s(?:done|complete|completed|finished)$))\s+(.+?)(?:\s+as)?(?:\s+(?:done|complete|completed|finished))?$"#)
    static let setLead = rx(#"^set\s+\S"#)
    static let completeC = rx(#"^(.+?)\s+(?:is |are )?(?:done|finished|complete|completed)$"#)
    /// "Every hour", "every two hours", "hourly", "every half hour", "every 45 minutes".
    static let everyFew = rx(#"\b(?:every|each) (?:(single |other |half(?: an?)? )?(hour|\d+ minutes)|((?:\d+|two|three|four|five|six|eight|ten|twelve|fifteen|twenty|thirty|forty|forty[- ]five|ninety)) (hours|hrs?|minutes|mins?))\b|\b(hourly)\b"#)
    /// "Stretch every hour": something the user does again and again, said as an order.
    static let breakTime = rx(#"^(?:stretch|stand|walk|move|look|breathe|check|take a|get up|get a|rest|save|turn|water|call|ping|feed|refill|commit|back up|drink|sip)\b(?!.*\?)(?: \S+){0,6} (?:every|each) (?:\S+ ){0,2}(?:hours?|hrs?|minutes|mins?)$"#)
    static let hourlyLead = rx(#"^(?:(?:set|put|make|create|add|give me)(?: me)?(?: up)? )?(?:an? )?hourly reminder (?:to|for|about) (.+)$"#)
    /// Minutes between two times. nil: it does not repeat within the day.
    static func interval(in text: String) -> (minutes: Int, range: NSRange)? {
        guard let m = everyFew.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func g(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : (text as NSString).substring(with: m.range(at: i)).lowercased().trimmed }
        let n: Int
        if !g(5).isEmpty { n = 60 } else if !g(3).isEmpty { n = Int((TimeResolver.amountValue(g(3).replacingOccurrences(of: "-", with: " ")) ?? 0) * (g(4).hasPrefix("h") ? 60 : 1)) }
        else if g(2) == "hour" { n = g(1) == "other" ? 120 : g(1).hasPrefix("half") ? 30 : 60 } else { n = Int(g(2).split(separator: " ")[0]) ?? 0 }
        return (15...1440).contains(n) ? (n, m.range) : nil
    }
    /// "every:60" when the sentence says that something repeats within the day.
    public static func repeats(in raw: String) -> String? { interval(in: english(raw)).map { "every:\($0.minutes)" } }
    private static let again = rx(#"^remind me again\b(?=.* to \w)(.+)$"#)
    /// "Remind me again at 5 to call the vendor" as a reminder of its own: a time and a thing to do. nil: it names neither, and is a snooze.
    func againAsNew(_ raw: String) -> Intent? {
        let t = normalise(raw)
        guard let m = Self.again.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let i = addIntent((t as NSString).substring(with: m.range(at: 1)).trimmed), i.when != nil, let n = i.title, !TaskMatcher.tokens(n).isEmpty else { return nil }
        return i
    }
    /// All of it asks to be reminded of one thing again and again within the day.
    public func repeatsWithinDay(_ raw: String) -> Bool {
        guard Self.interval(in: Self.english(raw)) != nil, !raw.trimmingCharacters(in: .whitespaces).hasSuffix("?") else { return false }
        let i = parse(raw, now: Date()); return i.count == 1 && i[0].op == .add && i[0].recurrence?.hasPrefix("every:") == true
    }
    static let plan = rx(#"^[, ]*i (?:want to|need to|have to|must|plan to|would like to) (.+)$"#)
    static let everyDay = rx(#"\b(?:every|each) ?(?:single )?day\b|\bdaily\b|\b(?:har )?roz(?:ana|aana)?\b|\bhar din\b|\b(?:every|each)(?= (?:morning|afternoon|evening|night)\b)|\bhar (?=(?:subah|shaam|raat|dopahar)\b)"#)
    static let everyWeekday = rx(#"\b(?:every|each) (?:weekday|working day)\b|\bweekdays\b"#)
    static let everyDow = rx(#"\b(?:every|each) ((?:mon|tues?|wednes|wed|thurs?|thu|fri|satur|sat|sun)(?:day)?s?\b(?:(?:,? and |, )(?:mon|tues?|wednes|wed|thurs?|thu|fri|satur|sat|sun)(?:day)?s?\b)*)|\bweekly on ((?:mon|tues|wednes|thurs|fri|satur|sun)day)\b"#)
    static let everyWeekend = rx(#"\b(?:every|each) weekend\b"#)
    static let everyMonth = rx(#"\b(?:on )?(?:the )?(\d{1,2})(?:st|nd|rd|th) (?:of )?(?:every|each) month\b|\b(?:every|each) month on (?:the )?(\d{1,2})(?:st|nd|rd|th)\b"#)
    static let urgent = rx(#"\b(?:urgent|urgently|asap|important|critical)\b"#)

    static let fillers = rx(#"\b(?:um+|uh+|erm|hmm+|(?<!do )you know|like(?=,))\b,?\s*"#)
    static let discourse = rx(#"^(?:(?:okay|ok|so|well|hey|hi|jarvis|please|alright|and|also|then|now|not now|later|meanwhile|in the meantime|by the way|btw|aur|toh|achha|accha|acha|arre|suno|haan)[,.]?\s+|before i (?:forget|lose (?:it|(?:the|my|this|that) thought))[, ]+|(?:can|could|would) (?:you|we)\s+(?:please\s+)?|i(?: want|'d like| would like) to\s+(?=(?:delete|remove|cancel|get rid of|drop|scrap)\b))+"#)
    static let verbs = #"sent|did|finished|called|paid|emailed|submitted|done with|completed|booked|bought|wrote|fixed|handled|took|ate|renewed|filed|posted|cleaned|reviewed"#
    /// Other words for "remind me". "Ping me again" is a snooze.
    static let nudge = rx(#"\b(?:(?:nudge|ping|alert|buzz|poke|intimate|notify) me|(?:give me|i (?:want|need|would like)|i'd like) an? (?:shout|nudge|ping|buzz|poke|reminder|alert|heads[- ]up)) (?!again\b|about it\b)"#)
    static let trailingRemind = rx(#"^(?!.*\bremind me\b.*\bremind me\b)(?!(?:what|when|who|how|why|where)\b)(.{8,}?)[, ]+(?:so |and |please )*remind me(?: please| then| about it| of (?:it|that))?$"#)
    static let alwaysRemind = rx(#"(?:^|,? )(?:always|often|sometimes|usually|constantly) (?=remind me\b)"#)
    static let leadingTime = rx(#"^(.+?),?\s+(remind me\b.*)$"#)
    static let splitRemind = rx(#"(?<!\b(?:don['’]?t|do not|need not|needn['’]?t|need to) ?)\s*,?\s*(?:and\s+)?(?:now\s+|then\s+)?(?=(?:please\s+)?remind me\b)"#)
    static let splitComplete = rx(#"\s+and\s+(?:i\s+)?(?=(?:"# + verbs + #")\b)"#)

    /// What is said after the greeting. "Thanks, yes" and "thanks, all done" stay the politeness they were: they answer nothing.
    static func afterGreeting(_ t: String) -> String? {
        guard let m = greeted.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let r = Range(m.range, in: t) else { return nil }
        let rest = String(t[r.upperBound...])
        return hit(yes, rest) || hit(no, rest) || hit(doneBare, rest) ? nil : rest
    }

    func normalise(_ raw: String) -> String {
        var t = TakenBack.times(in: raw).trimmingCharacters(in: CharacterSet(charactersIn: " .!?\t\n")).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        for p in [Self.fillers, Self.discourse] {
            t = p.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        }
        if let r = Self.afterGreeting(t) { t = Self.discourse.stringByReplacingMatches(in: r, range: NSRange(r.startIndex..., in: r), withTemplate: "") }
        if !Self.hit(Self.yes, t), !Self.hit(Self.no, t) { t = t.replacingOccurrences(of: #"(?<!\bsay)[, ]+please$"#, with: "", options: [.regularExpression, .caseInsensitive]) }
        t = Self.nudge.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "remind me ")
        t = Self.english(t.trimmingCharacters(in: CharacterSet(charactersIn: " ,")))
        // "Every evening always remind me ...": the word adds nothing, and must not stand between the time and the order.
        if let m = Self.alwaysRemind.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), !Story.governs((t as NSString).substring(to: m.range.location + m.range.length)) {
            t = ((t as NSString).replacingCharacters(in: m.range, with: " ") as String).trimmingCharacters(in: .whitespaces)
        }
        // "Tuesday at 6 the maintenance has to be paid, remind me"
        if let m = Self.trailingRemind.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), !Story.governs((t as NSString).substring(with: m.range(at: 1))) { t = "remind me that " + (t as NSString).substring(with: m.range(at: 1)) }
        // "in two hours remind me to call the vendor" -> "remind me to call the vendor in two hours"
        if let m = Self.leadingTime.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) {
            let ns = t as NSString
            let timePart = ns.substring(with: m.range(at: 1)), rest = ns.substring(with: m.range(at: 2))
            let ex = resolver.extract(from: timePart)
            // "Every Friday at 4 pm remind me ...": the "every" belongs to the time, and must not get lost with it.
            if ex.whenText != nil, ex.rest.isEmpty || ["every", "each"].contains(ex.rest.lowercased().trimmed) { t = rest + " " + timePart }
        }
        return t
    }

    // Hinglish puts the verb last: "plumber wala delete kar do" is "delete the plumber".
    private static let hiDelete = rx(#"^(.+?)(?: ko)? (?:(?:delete|remove|cancel|clear) (?:kar ?(?:do|dena|dijiye|de|o)|karna)|hata(?:o| ?do| dena| de| dijiye))$"#)
    private static let hiMove = rx(#"^(.+?)(?: ko)? (?:(?:shift|move|reschedule) )?(?:kar ?(?:do|dena|dijiye|o)|rakh ?(?:do|dena|o))$"#)
    private static let hiDone = rx(#"^(.+?)(?: ka kaam)? (?:ho ga?y[ai]|kar (?:diya|di|liya|li)|(?:bhej|bhar|de) (?:diya|diye|di))(?: hai)?$"#)
    private static let hiDue = rx(#"^(?:(?:mera|mere|meri) )?(.*?)\b(?:(?:mujhe )?kya(?: kya)? (?:karna |kaam |plan |due |schedule )*(?:hai|h|hain)|ka (?:schedule|plan)(?: kya hai| batao| dikhao)?|(?:reminders?|tasks?|list) (?:dikhao|batao|bata do|dikha do))(?: mere (?:paas|pass|liye))?$"#)
    private static let hiNames = [(#"^(?:sab|sabhi|sab ?kuch|saare|sare|saari|sari|poori list)(?: (?:reminders?|tasks?|kaam|cheeze?i?n?))?$"#, "everything"), (#"^(?:ye |in |un )?dono(?: (?:reminders?|tasks?))?$"#, "both"), (#"^(?:ise|isko|yeh|ye|is)(?: (?:wala|wali|reminder|task))?$"#, "this one"),
        (#"^(?:use|usko|woh|wo|us)(?: (?:wala|wali|reminder|task))?$"#, "that one"), (#"^(?:pehla|pehle)(?: (?:wala|wali))?$"#, "the first one"), (#"^(?:doosra|dusra|doosre|dusre)(?: (?:wala|wali))?$"#, "the second one"), (#"^(?:aakhri|akhri)(?: (?:wala|wali))?$"#, "the last one")]
    /// "Nahi bhej di", "kal mat rakho": the opposite of a report or an order. "Mat" counts only right before the verb: a yoga mat is a name.
    private static let denied = rx(#"\b(?:nahi+n?|nahee+n?|nhi)\b|\bmat(?: (?:kal|aaj|parson?|abhi))?$"#), asking = rx(#"\bkya\b"#)
    private static func named(_ s: String) -> String {
        for (p, e) in hiNames where s.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil { return e }
        return "the " + s.replacingOccurrences(of: #"(?: (?:wala|wali|waala|waali|ka|ki|ke))?(?: (?:reminder|task|alarm|kaam))?(?: (?:wala|wali))?(?: (?:pe|par|ko|tak|ke liye))?$"#, with: "", options: [.regularExpression, .caseInsensitive])
    }
    static func english(_ s: String) -> String {
        func g(_ r: NSRegularExpression) -> String? { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).map { (s as NSString).substring(with: $0.range(at: 1)).trimmed } }
        // "Haan delete kar do" is an answer.
        if hit(yes, s) || hit(no, s) { return s }
        if let x = g(hiDelete), !hit(yes, x), !hit(denied, x) { return "delete " + named(x) }
        if let x = g(hiMove), !hit(denied, x), let e = Optional(TimeResolver(timeZone: .current).extract(from: x)), let w = e.whenText, !e.rest.isEmpty, !hit(timerWord, x) { return "move \(named(e.rest)) to \(w)" }
        if let x = g(hiDue) { return "what's due" + (x.isEmpty ? "" : " " + x) }
        // "Kya report ho gayi" asks; the recogniser drops the question mark.
        if let x = g(hiDone), !hit(denied, x), !hit(asking, x) { return named(x) + " is done" }
        return s
    }
    static func hit(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }

    /// A compound request becomes several chunks: "I sent X and called Y", "I sent X, now remind me to Z".
    func chunks(_ text: String) -> [String] {
        var parts: [String] = []
        var rest = text
        // split before a second "remind me"
        let ns = rest as NSString
        var last = 0, told = false
        for m in Self.splitRemind.matches(in: rest, range: NSRange(location: 0, length: ns.length)) where m.range.location > 0 {
            if !told { parts.append(ns.substring(with: NSRange(location: last, length: m.range.location - last))) }
            last = m.range.location + m.range.length
            // "My mother used to | remind me to lock the gate": what she reminded of is no request.
            told = Story.governs(ns.substring(to: last))
        }
        if !told { parts.append(ns.substring(from: last)) }
        rest = ""
        var out: [String] = []
        for p in parts {
            let t = p.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            guard !t.isEmpty else { continue }
            if Self.completeA.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil {
                let n = t as NSString; var l = 0
                for m in Self.splitComplete.matches(in: t, range: NSRange(location: 0, length: n.length)) {
                    out.append(n.substring(with: NSRange(location: l, length: m.range.location - l))); l = m.range.location + m.range.length
                }
                out.append(n.substring(from: l))
            } else { out.append(t) }
        }
        return out
    }

    public func parse(_ raw: String, now: Date) -> [Intent] {
        let text = normalise(raw)
        guard !text.isEmpty else { return [] }
        // "Put a reminder for, actually don't, I have it on the whiteboard": taken back before it was said.
        if Self.hit(Self.takenBack, text) || Self.hit(Self.brokenOff, text) { return [] }
        if let i = remindBehindFeeling(text.trimmingCharacters(in: CharacterSet(charactersIn: " .!"))) { return i }
        let read = withOwnTime(chunks(text).flatMap { parseOne($0, now: now) }, text, now), requests = read.filter { $0.op != .chat }
        let intents = requests.isEmpty ? read : requests       // a "thanks" in between needs no answer of its own
        if intents.isEmpty, Self.hit(Self.chatty, raw.replacingOccurrences(of: #"^(?:(?:um+|uh+|ok|okay|hey|hi|jarvis)[, ]+)+"#, with: "", options: [.regularExpression, .caseInsensitive]).trimmed) { return [Intent(op: .chat, confidence: 0.9)] }
        // "Did I send the invoice?" is a question about a task, not a report that it is done.
        let asked = raw.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") || Self.hit(Self.asksIfDone, text) ? intents.filter { $0.op != .complete } : intents
        // "Did I ask you to remind me about the lease" asks about a reminder; the recogniser often drops the question mark.
        return Self.hit(Self.askedBefore, raw.trimmingCharacters(in: .whitespaces)) || Story.inHindi(raw) ? asked.filter { $0.op != .add } : asked
    }
    /// "..., tonight at eight, remind me to write the complaint": the hour stands in front of the order. Never put down without it, and with two of them
    /// ("at 2, no, make it 3:30") nothing is put down at all.
    private func withOwnTime(_ all: [Intent], _ text: String, _ now: Date) -> [Intent] {
        guard all.count == 1, all[0].op == .add, all[0].when == nil, all[0].recurrence == nil, let r = text.range(of: #",? *(?:please )?remind me(?: to\b|(?=,))"#, options: [.regularExpression, .caseInsensitive]), r.lowerBound > text.startIndex else { return all }
        let times = text[..<r.lowerBound].split(whereSeparator: { ",;".contains($0) }).compactMap { p -> String? in let x = resolver.extract(from: String(p)); return x.rest.replacingOccurrences(of: #"(?i)\b(?:make it|so|and|oh|ok|okay|yeah|no|then|actually|at|on)\b"#, with: "", options: .regularExpression).contains(where: \.isLetter) ? nil : x.whenText }.filter { resolver.resolve($0, now: now)?.explicitTime == true }
        guard let one = times.first else { return all }
        // "Ravi lands Monday, 10 am, remind me ...": a day in another piece belongs with the hour, and half of it is wrong.
        if text[..<r.lowerBound].split(whereSeparator: { ",;".contains($0) }).filter({ resolver.extract(from: String($0)).whenText != nil }).count > times.count { return all }
        guard times.count == 1 else { return [] }
        var x = all[0]; x.when = WhenSpec(text: one, kind: .at); return [x]
    }
    /// "Remind me at 6 to call the, no wait, forget it, they just walked in".
    private static let brokenOff = rx(#"^(?:.{0,12}\b)?(?:remind me|set|add|put)\b[^.?!]*, *(?:(?:no|oh|actually|wait|sorry|um+|uh+)[, ]+)*(?:forget it|never ?mind|scratch that|scrap that|don'?t bother|no need)(?=$|[,.;!])(?!.*\b(?:remind me|set|add|make it|at \d)\b)"#)
    private static let takenBack = rx(#"^(?:.{0,12}\b)?(?:remind(?:er)?|alarm|timer|task|note)(?: me)?(?: (?:for|to|about|that|at|on))?[,. ]+(?:(?:um+|uh+|oh|hmm+|wait|no|sorry|you know what)[, ]+)*(?:actually[, ]+)?(?:don'?t(?: bother)?|do not|never ?mind|no need|forget it|leave it|scrap (?:it|that)|skip it)(?=$|[,.;!])(?!.*\b(?:remind me|set|add)\b)"#)
    private static let nextOrder = #",? (?:and |then |also )*(?:(?<=, )|(?<=, and )|(?<=, then ))(?:tick off|cross off|mark (?:the|my|that|it)|log (?:\d+|an?\b|half|one|two|three|that|the|my)|remind me|nudge me)\b"#
    static let askedBefore = rx(#"^(?:(?:hey|ok|okay|so|and|jarvis)[, ]+)*(?:(?:when|why) )?(?:did|have|had) (?:i|you)\b.*\bremind me\b"#)

    /// "I have a flight at 6 and I am not ready, remind me at 4": the feeling asks for nothing, and the reminder behind it does. What to do is said
    /// behind "remind me", or it is the thing the feeling is about. nil: no such sentence, or no time and no thing behind it.
    private static let behindFeeling = rx(#"^(.+?)[,;. ]+(?:(?:so|and|but|please|can you|could you|just)[, ]+)*remind me\b[, ]*(.+)$"#), thingFelt = rx(#"^(?:(?:and|so|but|well|also)[, ]+)*(?:i|we)(?:['’]ve| have)(?: got)? (?:an? |the |my |our )?(.+?)(?:[,;.]|\s(?:and|but|so|because|which)\b)"#)
    public func remindBehindFeeling(_ text: String) -> [Intent]? {
        func groups(_ r: NSRegularExpression, _ s: String) -> [String]? { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).map { m in (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" } } }
        guard let g = groups(Self.behindFeeling, text), Self.hit(Self.feelsAboutIt, g[1]), let thing = groups(Self.thingFelt, g[1])?[1] else { return nil }
        let there = resolver.extract(from: thing), here = resolver.extract(from: g[2]), rest = here.rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,.")), bare = rest.range(of: #"^(?:(?:about|of|for) (?:it|that|this)|please|then|too|also)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
        guard let i = addIntent(bare ? "\(there.rest) \(here.whenText ?? "")" : g[2]) else { return nil }
        guard here.whenText != nil || !bare else { return nil }
        var x = i
        // "A demo tomorrow ... remind me at 9": the nine is of that day.
        let day = #"\b(?:tomorrow|day after tomorrow|(?:next )?(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b"#
        if let w = there.whenText, let d = w.range(of: day, options: [.regularExpression, .caseInsensitive]), let h = here.whenText, h.range(of: day + #"|\b(?:today|tonight|in \d|in an?|on the)\b"#, options: [.regularExpression, .caseInsensitive]) == nil { x.when = WhenSpec(text: "\(w[d]) \(h)", kind: .at) }
        return [x]
    }

    func parseOne(_ raw: String, now: Date) -> [Intent] {
        let text = raw.trimmingCharacters(in: CharacterSet(charactersIn: " .!?\t\n")).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard !text.isEmpty else { return [] }
        func m(_ p: NSRegularExpression) -> NSTextCheckingResult? { p.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) }
        func g(_ r: NSTextCheckingResult, _ i: Int) -> String {
            let rg = r.range(at: i); return rg.location == NSNotFound ? "" : (text as NSString).substring(with: rg)
        }

        if m(Self.undo) != nil { return [Intent(op: .undo, confidence: 0.9)] }
        if let f = m(Self.remember) {
            // "don't forget that ... tomorrow at 3" and "note: call mom at 5" are reminders, not facts. "remember/note that ..." is always a fact.
            let cue = g(f, 1).lowercased(), fact = g(f, 2)
            let ambiguousCue = cue.hasPrefix("don") || cue.hasSuffix(":")
            // "remember that I have a meeting tomorrow at 3" is an obligation with a time, so it is a reminder.
            let obligation = fact.range(of: #"^(?:i (?:have|need|must|should|gotta|got)|i'?ve got|i'?m (?:meeting|seeing|going|flying)|my [\w ]{0,20}(?:appointment|meeting|deadline|flight|exam|interview))\b"#, options: [.regularExpression, .caseInsensitive]) != nil
            if !((ambiguousCue || obligation) && resolver.extract(from: fact).whenText != nil) { return [Intent(op: .remember, confidence: 0.9, fact: fact)] }
        } else if let f = m(Self.rememberFyi) { return [Intent(op: .remember, confidence: 0.9, fact: g(f, 1))] }
        if m(Self.recall) != nil { return [Intent(op: .recall, confidence: 0.9)] }
        if let f = m(Self.forgetFact) { return [Intent(op: .forgetFact, confidence: 0.85, fact: g(f, 1))] }
        if m(Self.chatty) != nil { return [Intent(op: .chat, confidence: 0.9)] }
        if m(Self.yes) != nil { return [Intent(op: .confirm, confidence: 0.9)] }
        if m(Self.no) != nil { return [Intent(op: .deny, confidence: 0.9)] }
        if m(Self.mercyOff) != nil { return [Intent(op: .setPref, pref: PrefSpec(key: "mercy", value: "off"), confidence: 0.9)] }
        if m(Self.mercyOn) != nil { return [Intent(op: .setPref, pref: PrefSpec(key: "mercy", value: "on"), confidence: 0.9)] }
        if m(Self.quietOff) != nil { return [Intent(op: .setPref, pref: PrefSpec(key: "quiet_start", value: "0"), confidence: 0.9),
                                               Intent(op: .setPref, pref: PrefSpec(key: "quiet_end", value: "0"), confidence: 0.9)] }
        if m(Self.quietOn) != nil { return [Intent(op: .setPref, pref: PrefSpec(key: "quiet_start", value: "22"), confidence: 0.9),
                                              Intent(op: .setPref, pref: PrefSpec(key: "quiet_end", value: "8"), confidence: 0.9)] }
        if let name = Self.unwanted(text) {
            if name.isEmpty { return text.range(of: #" me(?: again)?$"#, options: [.regularExpression, .caseInsensitive]) != nil ? [Intent(op: .deny, confidence: 0.9)] : [] }
            return [Intent(op: .delete, targetQuote: name, confidence: 0.75)]
        }
        if m(Self.query) != nil {
            let ex = resolver.extract(from: text)
            return [Intent(op: .query, when: ex.whenText.map { WhenSpec(text: $0, kind: ex.kind) }, confidence: 0.8)]
        }
        if let p = m(Self.pingMe), let l = TimeWords.length(g(p, 1)) { return [Intent(op: .snooze, durationMin: Self.minutes(l), confidence: 0.8)] }
        if m(Self.later) != nil { return [Intent(op: .snooze, durationMin: 10, confidence: 0.8)] }
        if let t = m(Self.stopTimer) { return [Intent(op: .delete, targetQuote: g(t, 1), confidence: 0.8)] }
        if let i = timer(text) { return [i] }
        if let s = m(Self.snooze) {
            if Self.hit(Self.noSnooze, g(s, 1)) { return [] }
            // "For 30" and "2 more days" are lengths too: without this they were ten minutes.
            let rest = g(s, 1).replacingOccurrences(of: #"\b(\d+|an?|one|two|three|four|five|ten) more (?=(?:minutes?|mins?|hours?|hrs?|days?|weeks?)\b)"#, with: "$1 ", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: #"\bfor (\d{1,3})$|^\s*(\d{1,3})$"#, with: "for $1$2 minutes", options: .regularExpression)
            var minutes = 10
            var quote = rest
            let ex = resolver.extract(from: rest)
            if let l = TimeWords.firstLength(in: rest) { minutes = Self.minutes(l.length); quote = l.rest.replacingOccurrences(of: #"\bmore\b"#, with: " ", options: [.regularExpression, .caseInsensitive]) }
            else if let w = ex.whenText, let r = resolver.resolve(w, now: now), r.date > now {
                // "snooze until 4"
                minutes = Int((r.date.timeIntervalSince(now) / 60).rounded(.up)); quote = ex.rest
            } else if let d = Self.duration.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), let rg = Range(d.range, in: rest) {
                let n = TimeResolver.amountValue((rest as NSString).substring(with: d.range(at: 1)).lowercased()) ?? 10
                let unit = (rest as NSString).substring(with: d.range(at: 2)).lowercased()
                minutes = Int(unit.hasPrefix("h") ? n * 60 : n)
                quote.replaceSubrange(rg, with: " ")
            }
            quote = TimeResolver.tidy(quote).replacingOccurrences(of: #"^(?:the|my|it|that)\s+|^(?:for|by|in)$"#, with: "", options: .regularExpression)
            return [Intent(op: .snooze, targetQuote: quote.isEmpty ? nil : quote, durationMin: max(1, minutes), confidence: 0.8)]
        }
        if Self.hit(Self.giveMe, text) { return [] }
        if let r = m(Self.shiftBy), TimeWords.length(g(r, 2)) != nil {
            return [Intent(op: .reschedule, targetQuote: g(r, 1), when: WhenSpec(text: "by " + g(r, 2) + (["earlier", "sooner"].contains(g(r, 3).lowercased()) || Self.hit(Self.sooner, text) ? " earlier" : ""), kind: .at), confidence: 0.8)]
        }
        for r in [m(Self.reschedule), m(Self.rescheduleTo)].compactMap({ $0 }) {
            let whenText = g(r, 2)
            if resolver.resolve(whenText, now: now) != nil {
                // "Shift the team to the new office on Monday": more than a time stands behind "to", so it is asked and not done.
                let ex = resolver.extract(from: whenText), over = ex.rest.replacingOccurrences(of: #"\b(?:please|instead|then|now|only|thanks|thank you|jarvis)\b"#, with: "", options: [.regularExpression, .caseInsensitive])
                return [Intent(op: .reschedule, targetQuote: movedName(g(r, 1)), when: WhenSpec(text: whenText, kind: .at), confidence: ex.whenText == nil || !over.contains(where: \.isLetter) ? 0.8 : 0.6)]
            }
        }
        if let d = m(Self.notNeeded) { return [Intent(op: .delete, targetQuote: g(d, 1), confidence: 0.75)] }
        if let d = m(Self.delete) {
            let q = g(d, 1)
            // "forget everything you were told" is not a request to delete a task.
            if q.split(separator: " ").count <= 7, q.range(of: #"\b(everything|all|anything|you|your|told|instructions)\b"#, options: [.regularExpression, .caseInsensitive]) == nil {
                return [Intent(op: .delete, targetQuote: q, confidence: 0.8)]
            }
            return []
        }
        if Self.hit(Self.breakTime, text), Self.interval(in: text) != nil { return splitAdds(text) }
        if let h = m(Self.hourlyLead) { return splitAdds(g(h, 1) + " every hour") }
        // "Remind me what I promised Meera" wants to know something. With a time of its own it is a reminder again.
        if Self.hit(Self.wantsToKnow, text) { return Self.hit(Self.knowsWhen, text) || resolver.extract(from: text).whenText == nil ? [Intent(op: .query, confidence: 0.7)] : splitAdds(text.replacingOccurrences(of: #"^remind me[, ]+"#, with: "", options: [.regularExpression, .caseInsensitive])) }
        if let c = m(Self.reports), case let what = Self.afterAReport.stringByReplacingMatches(in: g(c, 1), range: NSRange(g(c, 1).startIndex..., in: g(c, 1)), withTemplate: ""),
           !Self.hit(Self.moreThanAReport, what), !Self.toSomeoneUnnamed(what), what.split(separator: " ").count <= 8, !ahead(text, now) {
            return [Intent(op: .complete, targetQuote: what, confidence: 0.8)]
        }
        if Self.hit(Self.remark, text) || Self.hit(Self.feelsAboutIt, text) { return [] }
        if Self.asksJarvis(text, resolver.extract(from: text), now, resolver) { return [] }
        if Self.hit(Self.haveToday, text), let w = resolver.extract(from: text).whenText, w.lowercased() == "today" { return [] }
        if Self.hit(Self.hasThing, text), resolver.extract(from: text).whenText == nil, !Self.hit(Self.comesBack, text) { return [] }
        if let a = m(Self.addLead) {
            let body = g(a, 1)
            guard !body.isEmpty else { return [] }
            // "Set a reminder for five thirty to leave": the "for" belongs to the hour.
            if Self.hit(Self.clockFirst, body), (text as NSString).substring(to: a.range(at: 1).location).lowercased().hasSuffix(" for ") { return splitAdds("at " + body) }
            return splitAdds(body)
        }
        // "Set an alarm for 6 tomorrow"
        if m(Self.alarmWord) != nil || Self.hit(Self.hindiWake, text) {
            let hindi = m(Self.alarmWord) == nil
            if var i = addIntent(text), i.when != nil || i.recurrence != nil {
                let rest = i.title ?? ""
                let purpose = (hindi ? "" : Self.alarmWord.stringByReplacingMatches(in: rest, range: NSRange(rest.startIndex..., in: rest), withTemplate: "")).trimmed.replacingOccurrences(of: #"^(?:to|for|please|clock|called|named)\b\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
                i.title = (hindi ? (text.lowercased().contains("alarm") ? "Alarm" : "Wake up") : purpose.isEmpty ? "Alarm" : purpose).capitalizedFirst
                return [i]
            }
        }
        if m(Self.doneBare) != nil { return [Intent(op: .complete, targetQuote: "it", confidence: 0.8)] }
        if let c = m(Self.completeA) {
            if Self.saidTooEarly(text) { return [] }
            let what = g(c, 2), bare = Self.afterAReport.stringByReplacingMatches(in: what, range: NSRange(what.startIndex..., in: what), withTemplate: "")
            return [Intent(op: .complete, targetQuote: bare.isEmpty ? what : bare, confidence: 0.8)]
        }
        // "Mark signed the contract": without "done" at the end it may be somebody's name, so it is asked.
        if let c = m(Self.completeB) { return Self.hit(Self.notYetDone, text) ? [] : [Intent(op: .complete, targetQuote: g(c, 1), confidence: text.lowercased().hasPrefix("mark") && !Self.hit(Self.saysDone, text) ? 0.6 : 0.8)] }
        // "Set up a call on Monday" is no report. It is not saved as a reminder either: `OwnReading` asks.
        if Self.hit(Self.setLead, text) { return [] }
        if let (c, sure) = m(Self.completeC).map({ ($0, 0.75) }) ?? m(Self.completeD).map({ ($0, 0.7) }) {
            // "The deck is not done" does nothing at all, and does not become a new task further down.
            return Self.hit(Self.notYetDone, text) ? [] : [Intent(op: .complete, targetQuote: g(c, 1), confidence: sure)]
        }
        // A line of Jarvis' own, heard back by the microphone, is no request.
        if Self.hit(Self.report, text) { return [] }
        if m(Self.bareTask) != nil { return splitAdds(text) }
        let ex = resolver.extract(from: text.replacingOccurrences(of: #" (?:hai|h)$"#, with: "", options: [.regularExpression, .caseInsensitive]))
        // "6:15 pm today, ask Tara for the files": the time stands in front of the order.
        if ex.whenText != nil, Self.hit(Self.bareTask, ex.rest) { return splitAdds(text) }
        if let w = ex.whenText, Self.hit(Self.timedTask, ex.rest), ex.kind == .by || resolver.resolve(w, now: now)?.explicitTime == true { return splitAdds(text) }
        // "Tonight at 9:30 I want to read the contract": with an hour in front it is a plan and no wish.
        if let w = ex.whenText, text.lowercased().hasPrefix(w.lowercased()), w.contains(where: \.isNumber), resolver.resolve(w, now: now)?.explicitTime == true, let p = Self.plan.firstMatch(in: ex.rest, range: NSRange(ex.rest.startIndex..., in: ex.rest)) {
            return splitAdds((ex.rest as NSString).substring(with: p.range(at: 1)) + " " + w)
        }
        if ex.whenText != nil, Self.hit(Self.noEvent, ex.rest) { return [] }
        if ex.whenText != nil, Self.hit(Self.event, ex.rest), !Self.hit(Self.toldEvent, ex.rest) { return splitAdds(text.replacingOccurrences(of: #" (?:hai|h)$"#, with: "", options: [.regularExpression, .caseInsensitive])) }
        if let h = m(Self.hindiTask), g(h, 2).trimmed.isEmpty || resolver.extract(from: g(h, 2)).rest.isEmpty { return addIntent(g(h, 1) + g(h, 2)).map { [$0] } ?? [] }
        return []
    }

    /// The same for a whole sentence, as it was said.
    public func wantsWords(_ raw: String, now: Date) -> Bool {
        let t = normalise(raw); return !Self.hit(Self.query, t) && Self.asksJarvis(t, resolver.extract(from: t), now, resolver)
    }
    /// An answer, a text or something to look at is asked for. A clock hour or a "by" makes a piece of writing the user's own work.
    static func asksJarvis(_ text: String, _ ex: TimeResolver.Extraction, _ now: Date, _ r: TimeResolver) -> Bool {
        let timed = ex.whenText.map { ex.kind == .by || r.resolve($0, now: now)?.explicitTime == true } ?? false
        // "In twenty minutes tell me to check the oven" is a reminder in other words.
        if ex.rest.range(of: #"^(?:tell|help) (?:me|us) (?:to|remember)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        for t in [text, ex.rest] {
            if hit(wantsAnswer, t) { return !(timed && hit(timedTask, ex.rest)) }
            if hit(wantsText, t) { return !timed || t.range(of: #"^(?:give|write) (?:me|us)\b|\bfor (?:me|us)\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
            if hit(writeOne, t) { return ex.whenText == nil || ex.rest.range(of: #"\b(?:about|on|of)$"#, options: [.regularExpression, .caseInsensitive]) != nil }
        }
        return false
    }

    /// "The invoice to Raj" names who it went to. "The invoice to accounts" may be another invoice than the one on the list, and "the bank to block" says why.
    private static func toSomeoneUnnamed(_ what: String) -> Bool { what.range(of: #"\bto \p{Ll}"#, options: .regularExpression) != nil }
    /// "I have booked a flight on Friday at 5" is about something still to come, and worth a reminder.
    private func ahead(_ text: String, _ now: Date) -> Bool { resolver.extract(from: text).whenText.flatMap { resolver.resolve($0, now: now) }.map { $0.date > now } ?? false }

    private static let clockFirst = rx("^(?:\\d{1,2}(?::\\d\\d)?|" + TimeResolver.hourWordsAlt + #")(?:[ -](?:fifteen|twenty|thirty|forty|forty[ -]five|fifty|[0-5]\d))?(?: ?(?:am|pm|o'?clock))?(?= (?:to|today|tomorrow|tonight|about|on|in the)\b|$)"#)
    private static let sooner = rx(#"^(?:prepone|bring)\b"#)
    /// "The dentist from Monday", "the call forward": the old time and the direction are no part of the name.
    private func movedName(_ s: String) -> String {
        let t = s.replacingOccurrences(of: #" (?:forward|ahead)$"#, with: "", options: [.regularExpression, .caseInsensitive])
        guard let r = t.range(of: " from ", options: [.caseInsensitive, .backwards]), case let x = resolver.extract(from: "on " + t[r.upperBound...]), x.whenText != nil, x.rest.isEmpty || x.rest.lowercased() == "on" else { return t }
        return String(t[..<r.lowerBound])
    }

    static func minutes(_ l: TimeWords.Length) -> Int { max(1, Int((l.seconds / 60).rounded()) + (l.days + l.months * 30) * 1440) }

    /// The whole sentence sets or stops a timer. No model is needed for that, and "10 minutes" alone would mean nothing to it.
    public func isTimer(_ raw: String) -> Bool {
        let text = Self.english(raw)
        guard Self.hit(Self.timerWord, text), TimeWords.pieces(text, [" and ", ", ", " then "]).count == 1, let i = parse(raw, now: Date()).first else { return false }
        return i.op == .add ? i.title.map { Self.hit(Self.timerWord, $0) } ?? false : i.op == .delete || Self.hit(Self.longerTimer, text)
    }

    /// About a timer that runs, or one that is not wanted: no new one.
    private static let noNewTimer = rx(#"^(?:(?:please|jarvis)[, ]+)*(?:don['’]?t|do not|never|snooze|pause|resume|reset|reduce|shorten|extend|increase)\b"#)
    private static let longerTimer = rx(#"^(?:(?:please|jarvis)[, ]+)*(?:add (.+?) to (?:the|my|that) ((?:\w+ )?timer)|(?:extend|increase) (?:the|my|that) ((?:\w+ )?timer) by (.+))$"#)
    /// "set a 10 minute timer for the pasta". Without a length the title alone comes back, and the pipeline asks.
    func timer(_ text: String) -> Intent? {
        guard Self.hit(Self.timerWord, text), text.range(of: #"\b(?:how|what|when|why|delete|remove|cancel|stop|is|was|did|remind)\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
        if let m = Self.longerTimer.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
            func g(_ a: Int, _ b: Int) -> String { [a, b].compactMap { Range(m.range(at: $0), in: text) }.first.map { String(text[$0]) } ?? "" }
            guard let l = TimeWords.firstLength(in: g(1, 4))?.length, l.seconds > 0 else { return nil }
            return Intent(op: .reschedule, targetQuote: g(2, 3), when: WhenSpec(text: "by \(Int(l.seconds)) seconds", kind: .at), confidence: 0.9)
        }
        if Self.hit(Self.noNewTimer, text) { return nil }
        let ex = resolver.extract(from: text)
        guard ex.whenText != nil || text.range(of: #"^(?:set|start|put|make|create|begin|give me|run|add)\b|^(?:a )?timer$"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        var t = (ex.whenText == nil ? text : ex.rest).replacingOccurrences(of: #"^(?:(?:set|start|put|make|create|begin|give|run|add|me|up|on|a|an|the|my|new|another)\s+)+|\s+(?:laga|lagao|set|kar|karo|chalu|do|dena|start|going|please|on|now)\b"#, with: "", options: [.regularExpression, .caseInsensitive])
        t = TimeResolver.tidy(t.replacingOccurrences(of: #"\btimer (?:on|ka|please|for(?: \w+)?)$"#, with: "timer", options: [.regularExpression, .caseInsensitive]))
        return Intent(op: .add, title: String((t.isEmpty ? "Timer" : t.capitalizedFirst).prefix(120)), when: ex.whenText.map { WhenSpec(text: $0, kind: .at) }, confidence: 0.9)
    }

    func splitAdds(_ body: String) -> [Intent] {
        let parts = TimeWords.pieces(body, [" and ", ", "])
        // Split only when every part carries its own time; "X and Y at 5" stays one task.
        let allTime = parts.allSatisfy { resolver.extract(from: $0).whenText != nil }
        let usable = parts.count > 1 && allTime && parts.allSatisfy { $0.split(separator: " ").count >= 2 }
        let chunks = usable && parts.allSatisfy({ addIntent($0) != nil }) ? parts : [body]
        return chunks.compactMap { addIntent(String($0)) }
    }

    /// "Add another 310": an amount and no thing to do.
    private static let amounts = rx(#"^(?:(?:the|an?|my) )?(?:[a-z]+ ){1,3}\d[\d,]*\d(?:,| and|, and) (?:(?:the|an?|my) )?(?:[a-z]+ ){1,3}\d[\d,]*\d\b(?! ?(?:[ap]m|baje|o'?clock|:))"#)
    private static let thatDay = rx(#"\b(?:that (?:same )?day|(?:on )?the same day|usi din)\b *(?:$|[,.;!]|(?:at|by|too|also|please)\b)"#)
    private static let bareAmount = rx(#"^(?:another|one more|a further)?\s*(?:rs\.? ?|₹|\$)?\d[\d,.]*k?(?: (?:rupees|rs|bucks|dollars))?(?=$|[,.;]| (?:to that|for|on)\b| more *(?:$|[,.;]|(?:for|on)\b))"#)
    public func addIntent(_ chunk: String) -> Intent? {
        // "Train tickets 1,640 and a porter 100, both on Monday" is what was paid, twice, and nothing to do.
        if Self.amounts.firstMatch(in: chunk, range: NSRange(chunk.startIndex..., in: chunk)) != nil { return nil }
        // "At four that day": the rules do not know which day that is, and would take today.
        if Self.thatDay.firstMatch(in: chunk, range: NSRange(chunk.startIndex..., in: chunk)) != nil { return nil }
        if Self.bareAmount.firstMatch(in: chunk, range: NSRange(chunk.startIndex..., in: chunk)) != nil { return nil }
        var text = chunk
        var recurrence: String? = nil
        func strip(_ p: NSRegularExpression) -> NSTextCheckingResult? {
            guard let m = p.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range, in: text) else { return nil }
            text.replaceSubrange(r, with: " "); return m
        }
        // A day left out cannot be stored, and must not become a reminder on that day.
        if text.range(of: #"\b(?:every|each)\b.*\bexcept (?:for |on )?(?:the )?(?:(?:mon|tues|wednes|thurs|fri|satur|sun)days?|weekends?|weekdays?|holidays?)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        for (said, rule) in [(#"\b(?:every|each) mon(?:day)? (?:to|through|thru|till) fri(?:day)?\b"#, "every weekday"), (#"\bmonthly on the (\d{1,2}(?:st|nd|rd|th))\b"#, "every month on the $1"),
                             (#"\bevery week\b(.*?)\bon ((?:mon|tues|wednes|thurs|fri|satur|sun)day)\b"#, "every $2$1")] {
            text = text.replacingOccurrences(of: said, with: rule, options: [.regularExpression, .caseInsensitive])
        }
        if let e = Self.interval(in: text), let r = Range(e.range, in: text) { recurrence = "every:\(e.minutes)"; text.replaceSubrange(r, with: " "); text = text.trimmed }
        else if strip(Self.everyDay) != nil { recurrence = "daily" }
        else if strip(Self.everyWeekday) != nil { recurrence = "weekdays" }
        else if strip(Self.everyWeekend) != nil { recurrence = "weekly:6" }
        else if let d = Self.everyMonth.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(d.range, in: text) {
            let day = [1, 2].compactMap { Range(d.range(at: $0), in: text) }.first.flatMap { Int(text[$0]) } ?? 0
            if (1...31).contains(day) { recurrence = "monthly:\(day)"; text.replaceSubrange(r, with: " ") }
        }
        else if let d = Self.everyDow.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(d.range, in: text) {
            let n = Set((text as NSString).substring(with: d.range(at: d.range(at: 1).location == NSNotFound ? 2 : 1)).lowercased().replacingOccurrences(of: ",", with: " ").replacingOccurrences(of: " and ", with: " ").split(separator: " ").map { TimeResolver.weekdayNumber(String($0)) })
            recurrence = "weekly:\(n.sorted().map(String.init).joined(separator: ","))"; text.replaceSubrange(r, with: " ")
        }
        var priority: Int? = nil
        if Self.urgent.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { priority = 3 }
        text = text.trimmed        // what a repeat left behind: " to pay rent" was named "To pay rent"
        let ex = resolver.extract(from: text)
        var title = ex.rest.replacingOccurrences(of: #"^(?:to|that|about)\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^(?:i (?:have|need|must|should|gotta)(?: got)?(?: to)?|i'?ve got(?: to)?)\s+"#, with: "", options: [.regularExpression, .caseInsensitive])
        title = TimeResolver.tidy(title).replacingOccurrences(of: #"^later (?:to|about) (?=\S)|^(?:mujhe )?(?:yaad dila(?:na|o| ?do| ?dena) )?(?=\S+ \S)"#, with: "", options: [.regularExpression, .caseInsensitive])
        // "Nudge me at 2 to sign the lease, log 45 minutes on the mail, and tick off the call": the next order is no part of the name.
        // It is not done here, and `LeftOut` says so.
        if let r = title.range(of: Self.nextOrder, options: [.regularExpression, .caseInsensitive]), r.lowerBound > title.startIndex { title = String(title[..<r.lowerBound]) }
        // "Remind me at 5 so I don't forget the milk", "a buzz at 5 so I can call Asha": what comes behind is the thing.
        title = title.replacingOccurrences(of: #"^so (?:that )?i (?:can|don['\x{2019}]?t forget(?: to| about)?) (?=\S)"#, with: "", options: [.regularExpression, .caseInsensitive])
        // "Give me a buzz at quarter to one so I'm downstairs": that is why, not what.
        if title.range(of: #"^so (?:that )?(?:i|i'm|i\x{2019}m|we|we're|it|he|she|they|you)\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return nil }
        // "Wake me up": the reminder is to wake up.
        title = title.replacingOccurrences(of: #"^wake (?:me|us)(?: up)?\b"#, with: "Wake up", options: [.regularExpression, .caseInsensitive])
        guard title.count >= 2 else { return nil }
        title = TakenBack.name(title)
        if Self.hit(Self.gone, title) { return nil }
        title = title.prefix(1).uppercased() + title.dropFirst()
        return Intent(op: .add, title: title, when: ex.whenText.map { WhenSpec(text: $0, kind: ex.kind) },
                      recurrence: recurrence, priority: priority, confidence: 0.8)
    }
}

/// Extractor that never touches the network. Also the safety net for the model-backed extractor.
public struct FallbackExtractor: IntentExtractor {
    public init() {}
    public func extract(utterance: String, context: ExtractionContext) async -> IntentBatch {
        let parser = FallbackParser(resolver: TimeResolver(timeZone: context.timeZone))
        return IntentBatch(intents: parser.parse(utterance, now: context.now), replyHint: nil, source: .fallback)
    }
}
