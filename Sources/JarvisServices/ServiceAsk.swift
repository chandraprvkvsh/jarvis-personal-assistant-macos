import Foundation

/// Which service a sentence belongs to, by rules: the model that leads may not read personal sentences, so it cannot choose for them.
/// A sentence names the service ("ask Momentum ..."), or it asks for advice in so many words about a personal or a career matter.
/// Statements, reminders, facts and questions about today's work are none of these and go on as before.
public enum ServiceAsk: Equatable, Sendable {
    case advice(ServiceKind, String, named: Bool)
    case record(ServiceKind, String)
    /// "Delete that from Wellbeing": the last thing kept there in this run.
    case takeBack
    case today
    case running(ServiceKind)

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let polite = #"^(?:(?:please|hey|ok(?:ay)?|jarvis|so|and|well|now|(?:can|could|would|will) you(?: please)?|i want (?:you )?to|i(?:'d| would) like (?:you )?to)[ ,]+)*"#
    private static let which = #"(?:my |the )?(?:project )?(well-?being|well being|momentum)(?: (?:app|project|service|coach|assistant))?"#
    private static let ask = rx(polite + #"(?:ask|check with|consult|talk to|get advice from) "# + which + #"[ ,:]+(?:(?:about|for advice on|for|whether|if|on) )?(.+)$"#)
    private static let askLast = rx(polite + #"(.+?),? (?:using|with|according to|from|in) "# + which + "$")
    private static let tell = rx(polite + #"(?:tell|let) "# + which + #"(?: know)?[ ,:]+(?:that )?(.+)$"#)
    private static let keep = rx(polite + #"(?:save|record|log|note|store|keep|add|put|write)(?: (?:down|this|it))* (?:in|into|to|with) "# + which + #"[ ,:]+(?:that )?(.+)$"#)
    private static let keepLast = rx(polite + #"(?:save|record|log|note|store|keep|add|put|write)(?: down)?(?: that)? (.+?),? (?:in|into|to) "# + which + "$")
    /// "Add a task in Momentum to draft the deck": the name says where it goes, and is no part of the task.
    private static let keepTask = rx(polite + #"(?:add|create|make|set|put|write|save|record|log|note)(?: down| up)? (?:a |an |another |one )?(?:new )?(task|to-?do|goal|reminder)(?: item)? (?:in|into|to|on|for|with) (?:my |the )?momentum(?: app)?(?:[ ,:]+(to )?(?:(?:called|named|titled|saying|that says)[ ,:]+)?(.+))?$"#)
    private static let back = rx(polite + #"(?:delete|remove|forget|undo|take back|erase) (?:that|it|this|the last (?:one|thing|note)) (?:from|in) (?:my |the )?(?:project )?well[- ]?being(?: (?:app|project|service))?$"#)
    private static let todayAsk = rx(polite + #"(?:tell me )?(?:what (?:does|do) momentum (?:say|have|show)(?: (?:for|about|on) today)?|what(?:'s| is) (?:in|on|up in|next in|today in) momentum(?: today)?|(?:check|open|show(?: me)?) momentum)$"#)
    private static let up = rx(polite + #"(?:(?:check|see|tell me|know) (?:if|whether) |(?:is|are) )"# + which + #"(?: is)?(?: (?:still|currently|actually|even|already))? (?:(?:up and |not )?running|up|down|on|off|online|offline|alive|reachable|working|there|ok(?:ay)?)(?: (?:now|right now|today|again|at the moment|on (?:this|my) mac))?$"#)

    /// The forms in which people ask for advice. "What is", "when" and "who" ask for facts.
    private static let form = rx(#"^(?:how (?:can|could|do|should|would|might|to)\b|should (?:i|we)\b|what (?:should|can|could|do) (?:i|we) (?:do|say|tell|try|change)\b|what(?:'s| is| would be) (?:the|a) (?:best|good|better|right|healthy|kind) way\b|why (?:do|am|can't|cannot|don't) i\b|(?:please )?(?:help me|advise me|coach me)\b|(?:i (?:need|want|would like|could use) |give me |any |do you have (?:any )?)(?:some |any )?(?:advice|help|guidance|tips|suggestions)\b|(?:advice|tips) (?:on|for|about)\b|.+\b(?:what (?:would|do) you (?:change|suggest|recommend|advise)|what (?:should|can) i do|how (?:do|can|should|could) i (?:start|begin|get there|do (?:that|it)|change (?:that|it)|(?:handle|deal with) (?:that|it|this))|(?:any|some) (?:advice|tips|ideas|suggestions))$|.*\b(?:kya|kaise|kaisa) (?:kar\w*|bolu+n?|sambhal\w*|samjha\w*|theek kar\w*|sudhar\w*)\b|.*\bsamajh (?:nahi+n?|mein nahi+n?) aa\w*)"#)
    /// Said without a question: trouble with somebody close, or a feeling that has lasted. What is only mentioned ("had lunch with my sister") is not this.
    private static let trouble = rx(#"\b(?:argu\w*|fight(?:ing|s)?|fought|had a fight|fell out|falling out|not (?:talking|speaking) to me|stopped (?:talking|speaking)|snap\w* at each other|bicker\w*|at each other's throats|(?:barely|hardly|rarely|don't really) (?:talk|speak|see each other)|(?:hasn't|haven't|won't|doesn't|don't|didn't|never) (?:called|calls?|talk(?:ed)?|spoken|speak|listens?|understand|repl(?:y|ied)|text(?:ed)?|care)|ignor(?:es|ed|ing) me|hurts?|broke up|breaking up|drifting apart|grown apart|let me down|lied to me|can't (?:seem to )?(?:fix|forgive|talk|get along)|jhagd\w*|naraz|nara?az|baat nahi+n?|baat karn\w+)\b"#)
    private static let mood = rx(#"^(?:.*\b)?(?:(?:i'm|i am|i've been|i have been|i feel|i've felt|i keep|i've been feeling|i have been feeling|feeling|main|mujhe) (?:\w+ ){0,3}?(?:alone|lonely|empty|numb|lost|burn(?:ed|t)[- ]?out|hopeful|unmotivated|heartbroken|homesick|left out|ashamed|guilty|jealous)|nothing (?:is|feels?|excites|interests|makes) (?:me |fun |any )?(?:fun|exciting|good|happy|worth it|these days|any ?more|me))\b"#)
    /// It goes on, or they do not know what to do about it. A bare "my wife and I argued" or "feeling burnt out" is a remark or a mood to log.
    private static let lasts = rx(#"\b(?:lately|these days|nowadays|since|for (?:\w+ )?(?:days|weeks|months|years|ages)|in (?:\w+ )?(?:weeks|months|years|ages)|again|always|every (?:day|time|night)|keeps?|constantly|any ?more|nothing|don't (?:enjoy|know|want)|(?:can't|cannot) (?:seem|stop|shake|cope|fix)|never|stuck|how to|roz|hamesha|samajh|kya kar\w*|kaise)\b"#)
    private static let lead = rx(#"^(?:(?:hey|hi|ok|okay|so|and|well|please|jarvis|(?:can|could) you|tell me|i (?:want|need|would like) to know)[, ]+)+"#)

    private static let kin = #"(?:partner|spouse|wife|husband|girlfriend|boyfriend|fianc[eé]e?|marriage|parents?|mother|father|mom|mum|mummy|papa|dad|bhai|behe?n|didi|bhaiya|biwi|pati|patni|dost|maa|brother|sister|siblings?|sons?|daughters?|kids?|child|children|in-?laws?|mother-in-law|father-in-law|cousins?|uncle|aunt|grand(?:mother|father|parents|ma|pa)|famil(?:y|ies)|friends?|friendships?|best friend|roommates?|neighbou?rs?|my ex)"#
    private static let life = rx(#"\b(?:"# + kin + #"|married|dating|a date|break-?ups?|breaking up|divorc\w*|relationships?|love life|lonel(?:y|iness)|grie(?:f|ve|ving)|self[- ](?:esteem|confidence|worth|doubt|respect|compassion|care)|confiden(?:t|ce)|anxi(?:ous|ety)|stress(?:ed|ful)?|overwhelm\w*|angry|anger|jealous\w*|guilt\w*|shame|asham\w*|forgiv\w*|boundar(?:y|ies)|happ(?:y|ier|iness)|emotion\w*|feelings?|insecur\w*|unmotivated|calm(?:er)?|resentment|regrets?|purpose in life|meaning in life|personal growth|self[- ]improvement|patience|(?:better|kinder|nicer|more patient|calmer) (?:person|listener|friend)|say(?:ing)? no|people[- ]pleas\w*|social life|make (?:new )?friends)\b"#)
    private static let career = rx(#"\b(?:careers?|promotions?|promoted|(?:a|pay|salary) raise|(?:my|a new|change|quit|switch|leave|leaving) (?:\w+ )?jobs?|salary|my (?:manager|boss|team ?mates?|colleagues?|co-?workers?|cto|lead)|engineering manager|become a manager|job (?:offer|interview|search|change)s?|my resume|my cv|ambitio(?:n|ns|us)|work[- ]life balance|burn(?:ed|t|ing)?[- ]?out|networking|find a mentor|my skills)\b"#)
    /// Getting work done: for Momentum.
    private static let output = rx(#"\b(?:productiv\w*|procrastinat\w*|deep work|(?:focus|concentrate) (?:better|more|longer|at work|for longer)|stay(?:ing)? focused|time management|manage my time|manage my energy|workload|swamped|too much work|behind (?:at|on) work|(?:build|keep|stick to|make|form) (?:\w+ ){0,3}(?:habits?|routines?)|(?:reach|set|achieve|hit) (?:my|better|a) goals?|delegat\w*|prioriti[sz]e better|say no to meetings|learn (?:faster|better))\b"#)
    /// Getting better at something takes weeks of practice: for the coach, and nothing about today's tasks.
    private static let wish = #"^(?:i(?:'d| would)? (?:(?:really|just|also) )*(?:want|like|love|need|hope) to|i(?:'m| am) trying to|how (?:do|can|could|should|would) i|how to|help me) "#
    private static let skill = rx(wish + #"(?:(?:really|finally|be|become|get|feel) )*(?:(?:much|a lot|a bit|way|more) )*(?:better|good|confident|comfortable|fluent) (?:at|in|with) \w"#), improve = rx(wish + #"(?:\w+ )?improve (?:at|in|my) \w"#)
    private static let kinOnly = rx(#"\b"# + kin + #"\b"#)
    /// A sentence about people that is really an errand or about today's list.
    private static let errand = rx(#"\b(?:today|tonight|tomorrow|right now|next|first|this (?:morning|afternoon|evening|week)|remind\w*|reminders?|tasks?|to-?do|list|book|order|buy|pay|send|email|flights?|tickets?|visa|birthday|gift|present|invoice|contract|client|customers?|investors?|deals?|pitch|pricing)\b"#)
    /// Lying awake with a worry, or a slight that will not go away: not a mood to log, and somebody should answer.
    private static let worries = rx(#"\beating (?:me (?:up|alive)|away at me)\b|\b(?:lie|lying|lay) (?:there|awake)\b.*\bworr\w*|\bworr\w* (?:that )?i(?:'m| am) letting \w+ down\b|\b(?:keep|can't stop) (?:chewing on|thinking about|going over|replaying) (?:it|that|this)(?= *(?:$|[,.;!]))"#)
    private static let notWorry = rx(#"\b(?:remind\w*|add|note|write|set|put|book|make a|create|schedule)\b|\b(?:to myself|be here|make it to|(?:i'd|i would|i'll|i could) do it|ending|gone|disappear\w*|peaceful|lump)\b"#)
    /// Somebody close did or got something that hurts: only together with a person.
    private static let hurtful = rx(#"\b(?:said (?:something|some things|things) (?:so |really |very |quite )?(?:cruel|mean|awful|horrible|terrible|nasty|hurtful|unkind|stupid)|i regret (?:what|how|being)|(?:is |are |it's |keeps? )?wear(?:s|ing) me (?:out|down)|takes? me for granted|taking (?:me for granted|advantage of me)|only (?:calls?|texts?|writes?|visits?|talks?) (?:me )?when|(?:hardly|barely|never) (?:talk|speak) (?:any ?more|at home|to each other))\b"#)
    /// Told of oneself, in any sentence: measuring oneself against others, no end to the working day, a choice that has to be made.
    private static let told = rx(#"\b(?:further|farther) (?:along|ahead) (?:in life )?(?:than|of) me\b|\b(?:everyone|everybody|all my friends|my friends|my peers) (?:\w+ ){0,3}?(?:is|are|seems?) (?:\w+ ){0,2}?(?:ahead|doing better|more successful)\b|\bcompar(?:e|ing) myself\b|\b(?:can't|cannot|can not|never|don't) (?:seem to |really |ever )?(?:switch off|unwind) (?:from|after) work\b|^i(?:'ve| have| need|'ve got| have got) to (?:choose|decide) (?:between|whether|if)\b|^i(?:'m| am) torn between\b|\bi (?:keep|kept) going back and forth (?:on|about|over|between)\b|\bwe (?:hardly|barely|never) (?:talk|speak) any ?more\b|\bi (?:still |really |just )*have (?:nobody|no one|no-one|no friends)(?: (?:here|left|around))*(?: to\b| i can\b|$)|\bi(?:'m| am| feel) (?:so |really |deeply |a bit )?ashamed of\b"#
        + #"|\bmy (?:\w+ )?"# + kin + #" (?:\w+ ){0,2}?borrowed\b.*\b(?:will not|won't|refuses? to|never|has not|hasn't|does not|doesn't|did not|didn't) (?:\w+ )?(?:return|pay|paid|give|gave|bring|brought)"#)
    /// The same for work: the day goes and the one big thing does not move.
    private static let toldWork = rx(#"\bmy (?:whole |entire )?(?:days?|weeks?|mornings?|afternoons?|time) (?:just |always |all )?(?:disappears?|vanish(?:es)?|slips? away|gets? eaten|(?:is|are) gone)\b|\bi (?:never|can't|cannot|don't|hardly) (?:seem to )?(?:ever )?(?:get|find time|come) (?:to|round to|around to|for) (?:do )?(?:the |my )?(?:big|important|real|deep|hard)\b|\bthe (?:big|important|hard) (?:one|task|thing|project|stuff)s? (?:never|doesn't|does not|won't|don't) (?:move|get|happen)"#)
    private static let strained = rx(#"\b(?:things?|it(?:'s| is| has been|'s been)?)\b(?: \w+){0,4}? (?:tense|strained|rough|awkward|frosty|not (?:good|great|okay)|toxic) (?:with|between me and) my\b|\btensions? (?:with|at home)\b"#)
    private static let between2 = rx(#"\b(?:barely|hardly|rarely|snap\w*|bicker\w*|fight\w*|fought|argu\w*|fell out|falling out|drifting|not (?:talking|speaking))\b"#)
    private static let partner = rx(#"\bmy co-?founder\b"#), missing = rx(#"\bi (?:really |just |still |do )?miss (?:my|our) "# + kin + #"\b"#)
    private static let between = rx(#"\b(?:argu\w*|fight\w*|conflict|disagree\w*|apolog\w*|trust\w*|support\w*|understand\w*|listen\w*|distan\w*|clos(?:e|er)|connect\w*|relationship|get along|forgiv\w*|hurt\w*|upset|angry|ignor\w*|honest\w*|(?:talk|speak|open up) to|deal with|cope|handle|say no|boundar\w*|feel\w*|love[sd]?|jealous\w*|move on|time (?:with|for))\b"#)
    /// The user's business, which the advice over their own data answers.
    private static let business = rx(#"\b(?:clients?|customers?|investors?|deals?|pipeline|pitch|pricing|launch|startup|runway|fundrais\w*|seed round|contract|invoice|vendor)\b"#)

    public static func parse(_ raw: String) -> ServiceAsk? {
        guard raw.count <= 2000 else { return nil }
        let t = raw.replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let s = t.trimmingCharacters(in: CharacterSet(charactersIn: " .!?,"))
        func kind(_ x: String) -> ServiceKind { x.lowercased().hasPrefix("w") ? .wellbeing : .momentum }
        if has(back, s) { return .takeBack }
        if has(todayAsk, s) { return .today }
        if let g = groups(up, s) { return .running(kind(g[1])) }
        if let g = groups(ask, s) { return .advice(kind(g[1]), g[2], named: true) }
        if let g = groups(tell, s) { return .record(kind(g[1]), g[2]) }
        if let g = groups(keepTask, s) {
            // Momentum has tasks and goals. What it understood is read back before anything is kept.
            let noun = g[1].lowercased() == "goal" ? "goal" : "task"
            return .record(.momentum, g[3].isEmpty ? "it" : "a \(noun)\(g[2].isEmpty ? ":" : " to") \(g[3])")
        }
        if let g = groups(keep, s) { return .record(kind(g[1]), g[2]) }
        if let g = groups(keepLast, s) { return .record(kind(g[2]), g[1]) }
        if let g = groups(askLast, s), has(form, bare(g[1])) { return .advice(kind(g[2]), g[1], named: true) }
        return topic(s).map { .advice($0, t, named: false) }
    }
    private static func bare(_ s: String) -> String { lead.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "") }

    /// Too much at once, said of oneself. Today is enough: it need not have lasted.
    private static let swamped = rx(#"^(?:(?:honestly|god|ugh|man|today|right now|lately)[, ]+)*(?:"#
        + #"(?:(?:i(?:'m| am| feel|'ve been| have been)|feeling)(?: just| feeling| getting)? (?:(?:so|really|very|completely|totally|quite|pretty|too|a bit|just|all|super|extremely) )*(?:overwhelmed|stressed(?: out)?|under (?:so much|too much|a lot of) (?:stress|pressure)|drowning in (?:work|everything|all (?:this|of this|of it))))"#
        + #"|i (?:(?:really|just|simply|honestly) )*(?:can't|cannot|can not|can barely|can hardly|don't know how to|do not know how to) (?:(?:really|even|seem to) )?(?:cope|(?:handle|manage|deal with|keep up with) (?:it all|everything|all (?:this|of this|of it)|(?:my )?(?:work|job|life)))"#
        + #"|(?:everything|it(?:'s| is) all|it all|all of (?:this|it)|(?:my )?(?:life|work|job))(?:'s| is| feels| has become)?(?: (?:just|simply|getting|becoming|a bit|really|all))* too much)"#
        // Only what still says the same may follow: "too much money" is about money.
        + #"(?= *(?:$|[,.;!]|(?:right now|today|tonight|now|lately|these days|at (?:the moment|once|work|home)|any ?more|for me|this (?:week|month)|with|about|by|because|and|again|to (?:handle|take|bear)|all the time)\b))"#)

    /// "Things are tense with my parents": nothing in it is time spent with them.
    public static func isStrained(_ s: String) -> Bool { let q = bare(s); return has(kinOnly, q) && has(strained, q) || has(worries, q) || has(swamped, q) }
    static func topic(_ s: String) -> ServiceKind? {
        let q = bare(s), work = has(output, q), job = has(career, q)
        let people = has(kinOnly, q)
        if !has(form, q), !has(business, q), !q.contains("?"), has(lasts, q), (people || has(partner, q) && has(between2, q)) && has(trouble, q) && !has(errand, q) || people && has(missing, q) && !has(errand, q) || has(mood, q) { return .wellbeing }
        if people, has(strained, q), !has(business, q), !has(errand, q), !q.contains("?") { return .wellbeing }
        if has(worries, q), !has(business, q), !has(notWorry, q) { return .wellbeing }
        if people && has(hurtful, q) && !has(errand, q) || has(told, q), !has(business, q), !q.contains("?") { return .wellbeing }
        if has(swamped, q), !q.contains("?") { return .wellbeing }
        if has(toldWork, q), !has(business, q), !q.contains("?") { return .momentum }
        if !work, has(skill, q) || has(improve, q) && !has(business, q) && !has(errand, q) { return .wellbeing }
        guard has(form, q), !has(business, q) else { return nil }
        if people, has(errand, q), !has(between, q) { return nil }
        if people { return .wellbeing }
        if has(errand, q), !work, !job, !has(life, q) { return nil }
        if work { return .momentum }
        return job || has(life, q) ? .wellbeing : nil
    }

    /// About a job or a career, and not about getting work done.
    public static func isCareer(_ s: String) -> Bool { has(career, s) && !has(output, s) }

    // MARK: the day's work
    public enum Day: Equatable, Sendable { case track, done, goals, week, pending
        /// "What's due tomorrow": the list's name for it, and the days from today.
        case due(String, ClosedRange<Int>)
    }
    private static let track = rx(#"^(?:am i|are we) (?:still )?(?:on track|on schedule|on top of (?:things|it|my work|everything)|(?:falling |running )?behind|running late(?= (?:on|with|for) )|keeping up)(?: (?:with|on|for) (?:my |the |this )?(?:\w+ )?(?:goals?|work|plans?|day|week|things|everything|anything|tasks))?(?: (?:today|this week|right now|so far))*$|^how am i (?:doing|getting on|tracking) (?:with|on|against) (?:my |the )?(?:work|plans?|tasks)$|^(?:what(?:'s| is)|is anything) (?:slipping|stuck|falling behind)$"#)
    private static let done = rx(#"^what (?:did|have) i (?:(?:get|got|gotten) done|do|done|finish(?:ed)?|complete[d]?|accomplish(?:ed)?|achieved?)(?: (?:today|so far|this morning|this afternoon))*$"#)
    private static let goals = rx(#"^(?:how am i (?:doing|getting on|tracking|progressing) (?:with|on|against|towards?) (?:my |the )?goals?|how (?:are|is) my goals? (?:going|doing|coming along|looking|progressing)|how close am i to (?:my|the) goals?|(?:am i|are we) (?:still )?on track (?:with|on|for|to (?:reach|hit|meet)) (?:my |the )?goals?|what(?:'s| is| are|'re) (?:all )?(?:of )?my (?:current )?goals?|(?:(?:show|read|list|tell|give)(?: me)? )?(?:all )?(?:of )?my (?:current )?goals(?: out)?|(?:any|what) progress on my goals?)(?: (?:today|this week|right now|now|at the moment|so far))*$"#)
    private static let week = rx(#"^(?:(?:help me )?(?:to )?(?:plan|organi[sz]e|prioriti[sz]e) (?:my|the|this|our) (?:week|work ?week|week ahead)|what should i (?:do|focus on|work on|get done|prioriti[sz]e|finish) this week|(?:help me )?(?:plan|organi[sz]e) (?:my )?work (?:for )?this week)$"#)
    private static let pending = rx(#"^(?:what(?:'s| is| all is)|is there anything|anything|what do i (?:still )?have|what have i got) (?:still )?(?:pending|open|outstanding|left(?: to do)?|to do|due) (?:in|at|for|on|with) (?:my )?(?:work|job|momentum)$|^(?:what|how much|which) work (?:is|do i have|have i got) (?:still )?(?:pending|open|outstanding|left(?: to do)?|to do)$|^(?:what(?:'s| is| are)|show(?: me)?|list|read) my (?:pending|open|outstanding|unfinished) work(?: tasks| items)?$"#)
    private static let dueAsk = rx(#"^(?:what(?:'s| is| do i have| have i got| tasks are| work is)|which tasks are|(?:is )?(?:there )?anything|do i have anything) (?:(?:due|coming up) (today|tomorrow|this week|in the next seven days)|(overdue|late))$"#)
    private static let plate = rx(#"^what(?:'s| is| all is| do i have| have i got| do i (?:still )?have)? (?:still )?on my plate(?: (?:for )?(today|tomorrow|this week))?$|^what(?:'s| is) due$"#)
    /// Only the whole sentence: "remind me to check if I am on track" is a reminder.
    public static func day(_ raw: String) -> Day? {
        let q = bare(raw.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,")))
        if let g = groups(dueAsk, q) ?? groups(plate, q) {
            switch g.dropFirst().joined().lowercased() {
            case "today", "": return .due("today", -3650...0)
            case "tomorrow": return .due("tomorrow", 1...1)
            case "overdue", "late": return .due("overdue", -3650...(-1))
            default: return .due("week", -3650...6)
            }
        }
        return has(goals, q) ? .goals : has(track, q) ? .track : has(done, q) ? .done : has(week, q) ? .week : has(pending, q) ? .pending : nil
    }

    // MARK: health
    private static let asksSomething = rx(#"^(?:is|are|am|can|could|does|do|will|would|which|what|why|how|should|when should)\b|\?\s*$"#)
    /// "How long did I sleep", "what was my blood pressure": the answer is in the user's records, not with a coach.
    private static let looksUp = rx(#"^(?:how (?:much|many|long|often|well|did|was|has|have)|when (?:did|was|is)|what (?:was|were|did|is my|are my|have)|what's my|did i|have i|was i|do i have|show|list|read)\b(?!.*\b(?:should|shall|can|could|need to|safe|healthy|normal|too (?:much|little|many))\b)"#)
    public static func wantsHealthAdvice(_ raw: String) -> Bool {
        let q = bare(raw.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!,")))
        if has(looksUp, q) { return false }
        return has(form, q.trimmingCharacters(in: CharacterSet(charactersIn: "?"))) || has(asksSomething, q) || has(lasts, q) && has(first, q)
    }

    // MARK: somebody who needs an answer
    /// "I feel terrible", "I am so worried", "mera mood kharab hai". Good moods are none of these.
    private static let feels = rx(#"\b(?:i feel|i felt|i(?:'m| am| was)|i(?:'ve| have) been|feeling|feels|makes me|made me|left me)(?: feeling)?(?: (?:so|really|very|pretty|quite|just|all|completely|totally|absolutely|a bit|a little|kind of|extremely|too|still|also))*(?: (?:terrible|awful|horrible|miserable|down(?! (?:for|to|by|with|at|in|the)\b)|low(?! on\b)|sad|anxious|stress(?:ed)?(?: out)?|worried|scared|afraid|terrified|overwhelmed|exhausted|drained|worn out|tired|hopeless|helpless|lonely|alone|hurt|upset|angry|furious|frustrated|nervous|panick(?:y|ing)|sick|unwell|ill|guilty|ashamed|embarrassed|humiliated|numb|empty|lost|broken|devastated|heartbroken|burn(?:t|ed)[- ]?out|like (?:crying|giving up|a failure)|struggling|not (?:okay|ok|well|good|fine|doing (?:well|good|great))))\b|\b(?:bahut|bohot|bahot|kaafi|itna|itni|thoda|main|mai|mujhe|mera|dil)\b.*\b(?:thak|thaka|thaki|pareshan|udaas|udas|dukhi|akel[ai]|tension|bura lag|ghabra\w*|dar lag|rona|toot)\b|\b(?:mood|mann|man) (?:\w+ ){0,2}(?:kharab|kharaab|off|down|bura)\b|\b(?:kuch|kuchh|kisi) (?:\w+ ){0,3}(?:ka|ki|mein|me) (?:mann|man) (?:hi )?nahi+n?\b"#)
    private static let symptom = rx(#"\b(?:headaches?|migraine|fever|sore throat|cough(?:ing)?|nause\w+|dizzy|cramps?|(?:stomach|back|neck|tooth|body|head)[- ]?(?:ache|pain)s?|(?:head|back|neck|stomach|body|throat) (?:hurts?|aches?|is killing me)|(?:barely|hardly|didn't|couldn't|can't|cannot|not|never) (?:sle(?:ep|pt)|sleeping|get(?:ting)? (?:any|enough) sleep)|(?:slept|sleeping) (?:badly|terribly|poorly)|no sleep|sleepless|neend nahi+n?|dard)\b"#
        + #"|\b(?:my|both) (?:\w+ ){0,2}?(?:knees?|shoulders?|ankles?|hips?|wrists?|elbows?|foot|feet|legs?|hands?|heels?|joints?|back|neck) (?:(?:is|are|has|have|been|feels?|keeps?|really|still|so|a bit|always) )*(?:hurt(?:s|ing)?|ach(?:es?|ing)|sore|stiff|swollen|painful)\b|\bslept (?:(?:only|just|barely|maybe|about|for) )*(?:[1-4]|one|two|three|four|an) hours?\b"#)
    /// Something that happened and hurts, or money that does not reach.
    private static let harsh = rx(#"\b(?:(?:shout|yell|scream|laugh)(?:ed|s|ing) at (?:me|us)|(?:insulted|humiliated|blamed|belittled|bullied|threatened|cheated on|fired|dumped) (?:me|us)|(?:is|was|were|been|has been|have been|had|having) (?:just |really |so |such |a |an |absolutely )*(?:awful|terrible|horrible|hell|a nightmare|rough|brutal|bad (?:day|week|month|time))|tore (?:apart|into)|(?:i|i've|i have) (?:just )?(?:lost my job|got(?:ten)? fired|been (?:fired|laid off))|(?:don't|do not|won't|not) have (?:enough )?(?:money|cash)\b.*\b(?:rent|food|bills?|month|emi|fees|loan)|can(?:'t|not) (?:afford|pay)|(?:money|cash)(?:'s| is| has been) (?:\w+ )?(?:tight|short|running out))\b"#)
    /// A value to keep: "headache 6 out of 10", "128 over 82".
    private static let measured = rx(#"\b\d+(?:\.\d+)? ?(?:/ ?\d+|over \d+|out of|mg|ml|kgs?|lbs?|bpm|percent|%|degrees|steps|kms?|°)"#)
    private static func said(_ raw: String) -> String { bare(raw.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!,"))) }
    /// The user tells how bad it is, without a question: somebody should answer, not only write it down. "I slept seven hours" is a record.
    public static func needsCare(_ raw: String) -> Bool {
        let q = said(raw)
        guard raw.count <= 1000, !has(order, q), !has(looksUp, q) else { return false }
        return has(feels, q) || has(symptom, q) && has(first, q) && !has(measured, q) || has(harsh, q)
    }
    /// The other half of such a sentence tells what happened ("my partner and I had a fight"), and is no work of its own.
    public static func tellsTrouble(_ raw: String) -> Bool {
        let q = said(raw)
        return !has(order, q) && !has(errand, q) && (needsCare(raw) || has(trouble, q) && (has(kinOnly, q) || has(career, q)) || has(hurtful, q) || has(strained, q))
    }

    // MARK: something they used to do
    private static let sport = #"(?:badminton|tennis|table tennis|football|cricket|squash|basketball|volleyball|chess|golf|hockey|(?:the )?(?:guitar|piano|violin|drums|flute|keyboard|sitar|tabla))"#
    /// "I stopped running the server" is no sport, and "I stopped reading the report" no hobby.
    private static let pastime = #"(?:going to (?:the |my )?(?:gym|pool|park|yoga|dance|classes|class|club|\w+ class(?:es)?)|(?:exercis|work|train|runn|jogg|swimm|cycl|walk|danc|paint|draw|read|writ|journal|meditat|sing|garden|cook|climb|hik|trekk|stretch|practis|practic|knitt|bak)ing(?! (?:the|that|this|it|them|with|on|at|for|to|down|off|from)\b)|playing(?: \#(sport)| (?:sports|music))?(?= *(?:$|[,.;!]|\w))(?! (?:the|that|this|it) (?!guitar|piano|violin|drums|flute|keyboard|sitar|tabla))|(?:the |my )?(?:gym|yoga|guitar|piano|violin|dance|dancing|painting|badminton|tennis|swimming|running|cycling|chess|cricket|football|journaling|meditation)(?= *(?:$|[,.;!]|\b(?:last|this|a|in|after|when|because|since|and|but|some|years?|months?|weeks?)\b)))"#
    private static let usedTo = rx(#"\bi used to (?!work\b|live\b|smoke\b|drink\b|take\b|be\b|have\b)(?:\w+ ){1,8}?(?:\w+)?[,.;]? *(?:but|and|until|till|before|then|now)\b.*\b(?:stopped|quit|gave (?:it |that )?up|given (?:it |that )?up|dropped it|(?:don't|do not|can't|haven't|have not|never|no longer|hardly|barely)\b|not any ?more|life got|no time)"#)
    private static let gaveUp = rx(#"\b(?:i|i've|i have) (?:have |just |kind of |sort of |sadly |recently )*(?:stopped|quit|gave up|given up|dropped|fell out of|got out of) (?:the habit of )?\#(pastime)"#)
    private static let notLately = rx(#"\bi (?:haven't|have not|never|don't|do not|no longer|hardly|barely) (?:really |even )?(?:(?:played|play) \#(sport)|(?:been|go|gone|went) to (?:the |my )?(?:gym|pool|yoga|dance|\w+ class(?:es)?)|(?:exercise|exercised|run|swim|cycle|cycled|paint|painted|draw|drawn|dance|danced|meditate|meditated)) ?(?:.*\b(?:any ?more|in (?:\w+ ){0,2}(?:weeks|months|years|ages)|for (?:\w+ ){0,2}(?:weeks|months|years|ages)|since)\b)"#)
    /// Medicine and treatment are for a doctor, and the end of a bad habit is no loss.
    private static let notPastime = rx(#"\b(?:medicines?|medication|meds|pills?|tablets?|dose|insulin|treatment|therapy|physio\w*|injections?|smok\w*|drinking|vaping|alcohol|cigarettes?)\b"#)
    /// The user tells that they gave up a hobby or a habit that was good for them. That asks for a word on how to begin again, not only for a record.
    public static func lapsed(_ raw: String) -> Bool {
        let q = said(raw)
        return raw.count <= 600 && !q.contains("?") && !has(order, q) && !has(measured, q) && !has(notPastime, q) && !has(business, q) && (has(usedTo, q) || has(gaveUp, q) || has(notLately, q))
    }
    /// A quarrel or a hard word at work and how that feels, with nothing about the body in it: talk about people, and no entry for a health log.
    public static func isAboutPeople(_ raw: String) -> Bool {
        let q = said(raw)
        return (has(kinOnly, q) || has(partner, q) || has(career, q)) && (has(trouble, q) || has(hurtful, q) || has(strained, q) || has(harsh, q)) && !has(symptom, q) && !has(measured, q) && !has(bodily, q)
    }
    private static let bodily = rx(#"\b(?:sle(?:ep|pt)\w*|insomnia|pain\w*|ache\w*|sick|unwell|ill|panic\w*|eat\w*|food|appetite|drink\w*|drunk|weight|breath\w*|chest|heart|stomach|head|exhausted|tired|tablets?|pills?|medicines?|medication|doctor|hospital|therap\w*|depress\w*|hit|slapped|injur\w*|bleed\w*|bruis\w*)\b"#)

    // MARK: going on
    /// A sentence that means nothing without what was said before it, and asks for more of that.
    private static let goesOn = rx(#"^(?:(?:hey|hi|ok|okay|so|and|but|well|please|jarvis|hmm|no|yes|yeah|sorry|(?:can|could) you)[, ]+)*(?:"#
        + #"why(?: not| so)?|why (?:do|did|would) (?:you|u) (?:say|think|suggest) (?:that|so|this|it)|why (?:is )?(?:that|this|it|them)(?: one| first)?|why (?:the )?(?:first|second|third|last|other) one(?: first)?|how come|how so|how|but how|like what|such as|for example|(?:(?:can you )?(?:give|tell) me |any )?(?:an? |another |more )?examples?"#
        + #"|(?:(?:tell me|say|a (?:bit|little)|go on|some) )?more(?: (?:about|on) (?:that|it|this))?(?: please)?|go on|continue|explain(?: (?:that|it|this|why|more|a bit more))*|what do you mean(?: by (?:that|this|it))?|what does that mean|are you sure|and then(?: what)?|then what|what (?:else|next|now|then)|now what|what about (?:that|it|this|them)"#
        + #"|what would you (?:do|say|choose|pick|suggest|recommend)(?: (?:in my (?:place|shoes|position|situation)|if you were me|then|instead|first))?|(?:give|tell) me (?:the|a|one) (?:first|next|small|single)(?: \w+)? (?:step|thing)|what(?:'s| is) the (?:first|next) step|where do i (?:start|begin)"#
        + #"|what (?:should|do|can|could|must) i do(?: (?:now|then|tonight|first|next|about (?:it|that|this|them)|with (?:it|that|this)))*|how (?:do|can|should|could) i (?:do|say|start|fix|handle|change|bring up|put) (?:that|it|this)(?: \w+)?"#
        + #"|(?:tell me )?what (?:should|do|can|could) i (?:say|text|write|tell)(?: (?:to )?(?:them|him|her|it))?(?: (?:now|then|tonight|tomorrow|first))?|tell me what to (?:say|do|text|write)(?: (?:to )?(?:them|him|her))?(?: (?:now|then|tonight|tomorrow|first))?"#
        + #"|(?:toh?|ab|phir|aur) (?:(?:main|mai|mujhe|ab) )?kya (?:kar\w+|bol\w+)(?: (?:chahiye|ab))?|kyu+n?|aur (?:batao|bolo)|kaise|pata nahi+n?(?: kyu+n?)?|i (?:don't|do not) (?:really )?know(?: why)?|not sure why|what (?:would|could) (?:change|make you change) your (?:mind|answer|advice))$"#)
    public static func goesOn(_ raw: String) -> Bool {
        has(goesOn, raw.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!?,")))
    }

    // MARK: unsure
    private static let first = rx(#"\b(?:i|i'm|i've|i'd|i'll|me|my|myself|we|our|us|main|mai|mujhe|mera|meri|mere|hum|humara|hamara)\b"#)
    private static let order = rx(#"^(?:remind|add|set|delete|remove|cancel|move|call|text|email|send|book|buy|order|pay|open|close|show|list|read|play|stop|start|pause|mark|note|write|put|search|google|look up|find|undo|restore|mute|turn|switch|snooze|schedule|create|make a|log|record|save|remember|forget|translate|calculate|repeat|wake|tell me (?:the|a)|what time|what day)\b"#)
    public static func mayBePersonal(_ raw: String) -> Bool {
        let q = bare(raw.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!,")))
        return raw.count <= 600 && q.split(separator: " ").count >= 4 && has(first, q) && !has(order, q)
    }

    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool { r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
    private static func groups(_ r: NSRegularExpression, _ s: String) -> [String]? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
    }
}
