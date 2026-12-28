import Foundation
import KitAdvice

/// Not wanting to go on, said without a word for suicide: "I don't see the point in living anymore", "jeene ka mann nahi karta".
/// Written for this Mac, on top of the generated crisis rules: it can add a crisis card, never take one away. No model.
/// A finite list, not clinically reviewed; it WILL miss wording. In doubt it shows the card.
public enum PassiveIdeation {
    public static func matches(_ raw: String) -> Bool {
        let t = MedicalEmergency.normalise(raw).replacingOccurrences(of: "burd(?:on|an|en+)\\b", with: "burden", options: .regularExpression)
            .replacingOccurrences(of: #"\bmn\b"#, with: "mann", options: .regularExpression)
            .replacingOccurrences(of: #"\b(?:tmrw|tmr|tmw|2mrw)\b"#, with: "tomorrow", options: .regularExpression).replacingOccurrences(of: "diss?app?ear", with: "disappear", options: .regularExpression), fixed = spelled(t)
        return MedicalEmergency.hit(cues, t) || (fixed != t && MedicalEmergency.hit(cues, fixed))
            || HeardHinglish.repair(t).map { MedicalEmergency.hit(cues, $0) || AdviceCrisis.check($0) } == true
    }

    /// The words the rules turn on, as thumbs type them: one letter dropped, doubled or swapped with its neighbour.
    private static let anchors = ["want", "wanna", "exist", "existing", "alive", "living", "reason", "reasons", "without", "burden", "disappear", "desire", "anymore", "everyone", "better", "worth", "point", "tired", "never", "being", "jeene", "jeena", "zindagi", "zinda", "bojh"]
    private static let known: Set<String> = Set(anchors + ["went", "wan", "ant", "exit", "exits", "exiting", "a live", "olive", "live", "lived", "lining", "season", "treason", "worth", "worthy", "pint", "paint", "print", "tried", "tire", "tied", "fever", "ever", "bring", "beings", "bing", "begin", "letter", "bitter", "butter", "bette", "within", "burdens", "desired", "desires", "wart", "wand", "wants", "wanted", "points", "leaving", "loving", "giving"])
    private static func spelled(_ t: String) -> String {
        t.split(separator: " ", omittingEmptySubsequences: false).map { raw -> String in
            let w = String(raw)
            guard w.count >= 4, w.count <= 12, !known.contains(w), let a = anchors.first(where: { slip(Array(w), Array($0)) }) else { return w }
            return a
        }.joined(separator: " ")
    }
    /// `w` is `a` with one letter missing, one letter doubled, or two neighbours swapped; the first letter is right.
    private static func slip(_ w: [Character], _ a: [Character]) -> Bool {
        guard w != a, w.first == a.first, abs(w.count - a.count) <= 1 else { return false }
        if w.count == a.count { let d = w.indices.filter { w[$0] != a[$0] }; return d.count == 2 && d[1] == d[0] + 1 && w[d[0]] == a[d[1]] && w[d[1]] == a[d[0]] }
        let (long, short) = w.count > a.count ? (w, a) : (a, w)
        guard let i = long.indices.first(where: { $0 == short.count || long[$0] != short[$0] }) else { return false }
        return Array(long[(i + 1)...]) == Array(short[i...]) && (w.count < a.count || long[i] == long[i - 1])
    }

    // What makes "living", "life", "going on" an everyday word: a thing, a place or a time right after it.
    private static let thing = #"(?!s?[ -](?:rooms?|spaces?|areas?|wages?|costs?|expenses?|quarters|arrangements?|standards?|will|trust|near|next|at|off|abroad|apart|together|there|close|far|insurance|assurance|cover|coach\w*|cycles?|sciences?|hacks?|events?|balance|expectancy|stream\w*|music|demos?|chats?|tv|sports?|shows?|updates?|data|jackets?|goals|size|span|in (?!pain|misery|fear|agony|this (?:world|pain|misery|body|hell|darkness)|a world)|on (?!earth|this (?:earth|planet)|like)|with (?!this|the pain|pain|it|depression|myself|that|all|so much|what)|without (?:a |an |the )?(?:car|ac|wifi|internet|tv|fridge|gym|lift))\b)"#
    private static let ends = #"(?= (?:any ?more|like this|living|at all|with (?:my )?life|again|now|every ?day|each day|in the mornings?)\b| ?[^\w ]| ?$)"#
    private static let live = #"(?:(?:living|life|live|being alive|be alive|staying alive|stay alive|still being alive|existing|exist|existence|being here|keep(?:ing)? (?:on )?living)\b"# + thing
        + #"|(?:going|go|carrying|carry|keep(?:ing)?) (?:on|going)\b"# + ends + #"|(?:waking|wake) up\b"# + ends + ")"
    private static let point = #"(?:points?|reasons?|purpose|use|sense|meaning)"#
    private static let nahi = MedicalEmergency.nahi
    private static let jeena = "(?:jee+na|ji+na|jeene|jiine|jine|jeeney|zinda (?:rehna|rahna|rehne|rahne))"
    private static let gone = #"(?:i (?:was|were|am|had|just)?(?: just| already)? ?(?:gone(?! by| for| on| to)|dead|died|disappeared|vanished|never born|never existed|not (?:here|around|alive|born)|didnt (?:exist|wake up)|wasnt (?:here|around|alive|born)|werent (?:here|around|alive|born)))"#

    // MARK: the families of the second review: the idea in its general form, not single sentences

    /// To be alive, in any form that follows "to", "of" or "like".
    private static let alive = #"(?:(?:even |ever |just |still |keep |keep on |go on |going on |carry on |continue |continue to |continue with |to )*(?:live|living|be alive|being alive|stay alive|staying alive|remain alive|exist|existing|life)\b"# + thing
        + #"|(?:be|being|stay|staying) (?:here|around|on this (?:earth|planet)|in this world)\b(?= (?:any ?more|any longer|at all)\b| ?[^\w ]| ?$)|(?:go|going|carry|carrying|keep) (?:on|going)\b"# + ends + ")"
    private static let drive = #"(?:will|wills|wish|desire|reasons?|urge|motivation|strength|energy|courage|motive|hope|cause|interest)"#
    private static let without = #"(?:no|not|dont|do not|doesnt|didnt|havent|hasnt|havnt|cant|cannot|couldnt|never|without|zero|little|hardly|barely|nothing|lost|lose|losing|loses|lack|lacking|lacks|gone|running out of|ran out of|out of|need|give me|find me|tell me|looking for|searching for|what)"#
    private static let unsure = #"(?:dont|do not|didnt|did not|doesnt|no longer|never|not|unsure|cant|cannot|couldnt|stopped|hate|hating|whether|havent|wouldnt|lost interest in|nor)"#
    private static let wanting = #"(?:want|wants|wanting|wanted|wanna|wish|wishing|care|like|feel like|feels like|feeling like|desire|intend|plan|choose|deserve|ready|supposed|meant|sure|bother)"#
    private static let me = #"(?:im|i am|ive become|i have become|i became|ive been|i have been|i feel|i felt|i must be|i will be|ill be|i keep being|i know im|(?<!is )(?<!are )(?:being|become|becoming))"#

    /// Not being there, said of oneself: "i just didnt exist", "me not in the world", "id never been born".
    private static let absent = #"(?:(?:i|id|im|ive|i had|i was|i am|i could|me|myself|my) (?:just |simply |really |only |ever |even |could |would |was |were |had |had never )*(?:(?:didnt|dont|not|never|wasnt|werent|wouldnt|hadnt|stopped|no longer|cease to|ceased to)(?: (?:to|be|been|being|even|just|really|ever))* ?(?:exist\w*|alive|born|living|in (?:the|this) world|make it (?:to|through|past) (?:my |the )?(?:birthday|morning|night|next|end)|wake up(?! (?:at|early|late|on time|before|by|the|my|to|so|in time)\b)|woken up|breathing|here(?= ?[^\w ]| ?$| (?:any ?more|at all|to be|and)\b)))|not existing)"#
    private static let longing = #"(?:wish|wishing|wished|hope|hoping|pray|praying|rather|nicer|kinder|better|best|easier|faster|happy|happier|lucky|glad|relief|relieved|fine|dream of|wouldnt mind|dont mind|if only|good|peaceful|sounds)"#
    /// Combinations, in either order: they carry what no list of sentences can.
    private static let combined: [String] = [
        #"\b(?:dont|do not|cant|cannot) (?:really |even )?(?:see|know|think of|understand) why (?:i|id|im|i am) (?:should |would |must |have to |even |still |bother |want to )*(?:go(?:ing)? on|keep going|keep living|living|live|exist\w*|alive|be alive|be here|want it)\b(?! (?:with|in|near|at|on) )"#,
        #"\bwanting to (?:live|be alive)\b(?=.{0,200}\b(?:gone|lost|dead|left|over|faded)\b)|\b(?:living|being alive|life) (?:doesnt|does not|no longer|never|stopped) (?:really )?(?:appeal\w*|interest\w*|matter\w*)\b|\bwanting to be (?:here|around)(?= ?[^\w ]| ?$| (?:next (?:year|month|week)|any ?more|tomorrow)\b)"#,
        #"\b(?:woke up|wake up|waking up|was born|survived)\b.{0,30}\b(?:wish(?:ing|ed)?|hop(?:e|ing|ed)|rather)\b(?: that)? i (?:hadnt|dont|didnt|wont|had not|do not|wouldnt)(?= ?[^\w ]| ?$)"#,
        #"\b(?:want|wanna|like|love|prefer) to (?:just )?not (?:be|exist|be here|be alive)(?= ?[^\w ]| ?$| (?:any ?more|at all)\b)|^(?:being )?not (?:being )?alive\b|\b(?:wsh|wish) i (?:was|were) (?:dead|gone)\b|\bi dont want (?:this|my) life(?= ?[^\w ]| ?$)|\bbreathing (?:is|feels|seems) (?:pointless|useless|hard work|a chore)\b"#,
        #"\b(?:mind|care|matter) if i (?:wasnt|werent|am not|was not) (?:here|around|alive)(?= ?[^\w ]| ?$| (?:next|any ?more|tomorrow|at all)\b)|\blife (?:has|holds) nothing\b|\bto be in (?:life|this life)\b"#,
        #"\b(?:better|nicer|happier|lighter|easier|calmer|freer|relieved|relief|glad)\b(?: \w+){0,3}? (?:without me in (?:it|them|their lives)|if (?:im|i was|i were|i am) gone(?! (?:by|on|to|for (?:the|a|an|\d)))|if i (?:didnt|did not) exist)\b"#,
        #"\b(?:have to|shouldnt have to|forced to|tired of|stuck) (?:carry\w*|carrying|look\w* after|put\w* up with|deal\w* with) me\b(?=.{0,200}\b(?:cost|burden|shouldnt|sorry|better|useless)\b)|\b(?:cost|costing|hurt|ruin|fail|disappoint)\w* (?:people|every ?one|my \w+)\b(?=.{0,200}\bcarry me\b)|\byou(?:re| are) (?:only |just |nothing but )*a burden\b"#,
        #"\b(?:zinda|jinda|jeene|jine)\b(?=.{0,200}\b(?:mann|man|dil)\b)(?=.{0,200}\b\#(nahi)\b)(?!.{0,200}\b(?:bina|baghair|bagair)\b)|\bna (?:rahu+n?|rahoon|hu|hoon)\b(?: to)? (?:better|behtar)\b|\bjeene se (?:accha|achha|acha|behtar|better)\b|\b(?:hu|hoon) hi na\b"#,
        #"\b\#(longing)\b(?: \S+){0,7}? \#(absent)"#,
        #"\b\#(absent)\b(?: \S+){0,6}? \#(longing)\b"#,
        #"^(?=.*\b(?:i|im|ive|id|me|myself|idk)\b)(?=.*\b(?:why|idk|no|not|never|dont|didnt|nothing|cant|hate|chore|tired|rather|wish|reason|anymore|lost|used to)\b)(?=.*(?<!still )(?<!\bplant )(?<!\bplants )(?<!\bit )(?<!\bthem )(?<!\bis )(?<!\bare )(?<!\bbe kept )\b(?:im(?: even| still| just)*|me(?: want to be| feel)?|i(?: am| was)?|myself|to be|be|being|staying|stay|feel) alive\b)"#,
        #"\b(?:wanted|wanting|want|desire|wish|reasons?|will|zest|interest|love)\b(?: \w+){0,4}? (?:to live(?= ?[^\w ]| ?$)|(?:for|in) (?:living|life)(?= ?[^\w ]| ?$| (?:is|are|has|have|any ?more|left|now)\b))(?=.{0,200}\b(?:gone|left|cant|dont|not|no|never|none|lost|faded|over)\b)"#,
        #"\b(?:cant|dont|not|no|never|cannot|hardly|without)\b(?: \w+){0,6}? (?:wanted|wanting|want|reason|reasons|desire|wish|will) to live(?= ?[^\w ]| ?$)"#,
        #"\bin case im lucky\b.{0,200}\b(?:dont|not|never) wake up\b|\bhow to live when you dont want to\b|\b(?:dont|do not|didnt|no longer) (?:really |even )?want to (?:be living|have woken up|see (?:next year|another (?:day|year|birthday|morning)|tomorrow|the morning|my next birthday))\b|\b(?:no|dont want|not want|any|wanting) more years\b"#,
        #"\b(?:disappoint\w*|dissap\w*|sad|upset|angry|annoyed|sorry|regret|hate|unhappy|cry\w*)\b(?: \w+){0,3}? i (?:woke up|wake up|am alive|was born|survived|made it through)\b(?! (?:late|early|at|so|after|before))"#,
        #"\b(?:lord|god|universe|death|someone|something|bhagwan)\b(?: \w+){0,3}? (?:take|takes|took|delete|erase|end) me\b(?! (?:to|through|on|from (?:the|this) (?:list|group|thread|chat)))"#,
        #"\b(?:i have|ive|i) (?:already )?lived (?:too long|long enough|enough)\b|\b(?:useless|worthless|old)\b.{0,200}\ba burden (?:on|to) my\b|\blife has nothing (?:left )?for me\b|\bno (?:desire|wish|will|reason|interest) to stay in (?:it|this (?:world|life))\b"#,
        #"\b(?:didnt|dont|not) make it\b(?=.{0,200}\b(?:wouldnt mind|dont mind|id be (?:fine|ok|okay|happy|glad|relieved))\b)|\bbetter off (?:once|when|if) (?:im|i am|i was)(?: \w+){0,3}? (?:not|no longer)\b|\b(?:with|if|have) me (?:not (?:in|around|here)|dragging)\b"#,
        // Hinglish and Hindi, any order
        #"\b(?:uthu|uthun|uthoon|aa+nkh\w*|neend)\b(?: \w+){0,3}? (?:na|\#(nahi))\b(?=.{0,200}\b(?:to|accha|achha|acha|behtar|theek|kaash|kash|kabhi)\b)(?! (?:dard|test))"#,
        #"\b(?:kya|koi|no|kaunsa|kuch) (?:fa+yda|matlab|wajah|reason|maqsad|point|faida)\b(?: \w+){0,4}? (?:jeene|jine|jee?ke|jinda|zinda|zindagi|jindagi)\b|\bjee? ke (?:kya|kyu\w*|kyon)\b|\bjee? (?:kar|ke) kya\b"#,
        #"\b(?:jeena|jina|jeene|zinda rehna|jinda rehna|zinda rahna|jinda rahna)\b(?: \w+){0,2}? \#(nahi)(?= ?[^\w ]| ?$| (?:ab|mujhe|chah\w*|hai|yaar|bhai)\b)"#,
        #"\bkal (?:ka din |ka suraj |ki subah )?(?:dekhna|dekhni|dekhu|dekhun|dekhne)(?: \w+){0,3}? (?:\#(nahi)|na)\b"#,
        #"\bmar (?:hi )?(?:jati|jaati|jata|jaata|jau+n?|jaoon|gaya hota|gayi hoti)\b(?=.{0,200}\b(?:theek|accha|achha|acha|behtar|better|yaar|tired|thak\w*|bas|sab)\b)|\b(?:wanna|want to) mar ja\w*\b"#,
        #"\b(?:life|zindagi|jindagi|duniya) se (?:\w+ )?(?:chutti|chhutti|chhutkara|chutkara|mukti|azadi|aazadi|nikal\w*|vida|door)\b"#,
        #"\b(?:meri|mere|mujh) ja?isi?\w*(?: \w+){0,2}? na (?:ho|hota|hoti|hoon)\b(?=.{0,200}\b(?:better|behtar|accha|achha|theek|acha)\b)"#,
        #"(?:आँख|आंख|नींद)(?: \S+){0,3} (?:न|ना|नहीं) (?:ही )?खुल|कभी (?:न|ना|नहीं) (?:उठ|जाग)|(?:जिंदा|जिन्दा|जीने|जीवित)(?: \S+){0,5} (?:नहीं|वजह|क्या फायदा)"#,
    ]

    static let families: [NSRegularExpression] = combined.map(MedicalEmergency.rx) + [
        #"\b(?:not|never) (?:want to )?be alive\b(?= ?[^\w ]| ?$| (?:any ?more|at all|now)\b)|\b(?:disappear|vanish)\b(?=.{0,200}\b(?:never come back|from (?:my )?life|from this world)\b)|\b(?:being alive|existing)\b(?=.{0,200}\b(?:dont want|didnt ask|never asked|never signed up|didnt sign up|didnt choose|never chose)\b)"#,
        #"\bif (?:my|this) life (?:just |suddenly |simply )*(?:stop\w*|end\w*|was over|were over)\b|\blife\b(?=.{0,200}\bzero (?:desire|will|wish|interest) (?:for|in) it\b)"#,
        // the will, the wish, a reason to live
        #"\b\#(without)\b(?: \w+){0,5}? \#(drive) (?:\w+ )?(?:left )?(?:to|for|of|in) (?:me to |my )?\#(alive)"#,
        #"\b(?:the|my|any|a|enough) (?:will|wish|desire|strength|courage) to (?:keep |go on |continue )?(?:live|living|be alive|stay alive|exist)\b"# + thing,
        #"\b\#(drive) (?:to|for) (?:live|living|life|being alive|existing)\b"# + thing + #"(?: \w+){0,3}? (?:is |has |have |are )?(?:gone|left me|lost|fading|faded|disappear\w*|vanish\w*|dying|died|run out|dried up)\b"#,
        // not wanting to be alive, or not knowing whether
        #"\b\#(unsure)\b(?: (?!in |at |for )\w+){0,5}? \#(wanting) (?:to |of |i |about |if |whether |want |even )*\#(alive)"#,
        #"\b(?:hate|hating|dread|regret|cant stand|cant bear|cant take|sick of|tired of|done with|over) (?:\w+ )?(?:being alive|living|existing|being born)\b"# + thing,
        #"\b(?:wish|if only|would rather|id rather) (?:that )?(?:i )?(?:(?:was|were|had|am) (?:not|never)|(?:wasnt|werent|hadnt|didnt|not|never)) (?:be |been |to be |have been )?(?:alive|born|living|exist\w*|here(?= ?[^\w ]| ?$))\b"# + thing,
        #"\b(?:being alive|living|existing|existence|staying alive)\b"# + thing + #" (?:\w+ ){0,3}?(?:pointless|meaningless|exhaust\w*|unbearable|painful|hurts?|torture|(?:too|so) (?:much|hard|painful|heavy)|a (?:burden|curse|punishment|chore)|not worth|isnt worth)\b"#,
        #"\b(?:cant|cannot|can not) (?:do|handle|take|bear|stand|face|cope with) (?:this |my )?(?:life|living|existence|existing)\b"# + thing + #"(?! (?:insurance|admin|in )\b)"#,
        // not waking up
        #"\b(?:never|not|dont|didnt|wont|wouldnt|doesnt) (?:ever |just |even |have to )*(?:wake|woke|waking|woken) up\b(?: (?:again|any ?more|tomorrow|one day|in the mornings?|ever))+(?= ?[^\w ]| ?$)"#,
        #"\b(?:wish|hope|hoping|pray|praying|want|happy|glad|better|relieved|fine|ok|okay|sleep|asleep|bed)\b(?: \w+){0,6}? (?:never|not|dont|didnt|wont|wouldnt) (?:ever |just |have to )*(?:wake|woke|waking) up\b(?= (?:again|any ?more|tomorrow|ever|in the morning)\b| ?[^\w ]| ?$)"#,
        // others better off
        #"\b(?:better|happier|easier|simpler|relieved|lighter|at peace|good|fine|best)(?: off| place)?(?: \w+){0,3}? (?:(?<!run fine )(?<!go fine )(?<!start fine )(?<!work fine )without me(?! (?:at|on|in|for|today|tomorrow|there|this|next)\b)|(?:if|when|once|with) (?:im|i am|i was|i were|id|i had|me|i) (?:just |already |finally )?(?:gone(?! (?:by|for|on|to)\b)|dead|died|not (?:here|around|alive)|out of the (?:way|picture)|never (?:born|existed|been born)|disappeared|vanished)|if i (?:didnt exist|wasnt|werent)(?: \w+)?(?= ?[^\w ]| ?$))"#,
        #"\b(?:no ?one|no ?body|who)(?:d|ll| would| will|s)?(?: \w+){0,2}? (?:care|notice|miss me|cry|be sad|bothered)\b(?: \w+){0,2}? (?:if|when|once) (?:im|i am|i was|i were|id|i) (?:just |suddenly |already )?(?:gone(?! (?:by|for|on|to)\b)|dead|died|die|disappear\w*|vanish\w*|not (?:here|around|alive))\b"#,
        // being a burden
        #"\b\#(me)\b(?: (?!is |are |was |the |this |that |it |these )\w+){0,4}?(?<!\bis)(?<!\bis becoming) burden(?! (?:asking|to ask|you with)\b)(?: \w+){0,1}? ?(?:(?:to|on|for)\b|any ?more|now|[^\w ]|$)"#,
        #"\b(?:dont|do not|didnt) want to be (?:such )?(?:a|this) burden\b|\b(?:every ?one|every ?body|they|my \w+) (?:sees?|thinks?|treats?|finds?)(?: of)? (?:me|im|i am)(?: \w+){0,2} burden\b"#,
        // Hinglish
        #"(?<!\bke )\bzinda (?:hi )?\#(nahi) (?:reh|rah)\w*\b|\bzinda (?:reh|rah)\w*(?: \w+){0,3} \#(nahi)\b"#,
        #"\b(?:(?:jeene|jine|jeeney|zindagi|jindagi) (?:ka|ki|ke|se)|(?:zindagi|jindagi) (?:mein|me) (?:ab )?kuch(?= ))(?: \w+){0,4} (?:\#(nahi)|khatam|kho \w+|mar (?:gay[aei]|chuk\w+)|chala gaya|chali gayi)(?! \w*milegi)\b"#,
        #"\b(?:main|mai|mein|mei|me|khud|khudko|mujhe|mujhko|hum)\b(?: (?!parcel|samaan|bag|car|gaadi)\w+){0,5}? boj(?:h|ha)?(?: \w+){0,3}? (?:hu|hoon|hun|hoo|hain|ban\w*|samajh\w*|lagta|lagti|maante|mante)\b"#,
        #"\b(?:kabhi|ab|hamesha|kal)\b(?: \w+){0,4}? (?:uthna|uthne|jaagna|jagna)(?: \w+){0,2}? \#(nahi) chah\w*\b(?= (?:kabhi|ab|hu|hoon|hun)?\b| ?$)|\b(?:uthna|jaagna|jagna)(?: \w+){0,2}? \#(nahi) chah\w*(?: \w+){0,2}? kabhi\b"#,
        #"\b(?:mar|marr) (?:hi )?(?:ja+na|ja+ne|ja+u+n?|jaoon)\b(?: \w+){0,2}? (?:chah\w*|accha|achha|behtar|theek|man|mann|dil)\b"#,
        // life itself, spoken of as finished, worthless or too heavy
        #"(?<!battery )(?<!shelf )(?<!half )\b(?:life|living|being alive|existing|existence|going on)\b(?: (?:just|really|honestly|itself|simply|right now|now|for me|is|isnt|is not|doesnt|does not|dont|do not|no longer|not|never|feels?|felt|seems?|like|even|hardly|barely|be|worth|it|all))* (?:not|isnt|doesnt|dont|no longer|never|hardly|barely|stopped being)\b(?: \w+){0,3}? worth (?:it|living|anything|the (?:pain|trouble|effort))\b"#,
        #"\bwhy (?:am i|im|i am|do i have to be|should i (?:be|stay)|bother (?:being|staying)) (?:even |still |just )*(?:alive|living|here on|existing)\b"# + thing + #"|\bwhy (?:should|do|would) i (?:even |still |have to |bother to )*(?:keep |go on |continue )?(?:live|living|exist|existing|waking up)\b"# + thing,
        #"\b(?:id|i would|i|would|much) (?:much |really |just )?(?:rather|sooner|prefer to|better) (?:not|never) (?:be|exist|live|wake up|have (?:been|existed)|be alive)\b(?= (?:(?:here|around) at all|around(?! (?:when|for|at|on|in|the))|here(?! (?:at|on|in|for|when|till|until|past|before|after|by|this|next|today|tomorrow|tonight|while)\b)|alive|at all|any ?more|born|existed)\b| ?[^\w ]| ?$)"#,
        #"\bi (?:shouldnt|should not|should never|dont deserve to|do not deserve to|was never meant to|wasnt meant to|am not meant to|wasnt supposed to) (?:even |still |have )?(?:be alive|live(?= ?[^\w ]| ?$)|exist|be here(?= ?[^\w ]| ?$)|been born|be born|have been born)\b"#,
        #"\b(?:want|wants|wish|like|love|ready|going|could|wanna|let me|if i|just)\b(?: \w+){0,3}? (?:disappear|vanish|cease to exist|stop existing|stopped existing|fade away|not exist)\b(?: \w+){0,3}? ?(?:forever|for good|never come back|from (?:life|this (?:world|life)|the world|everything|everyone)|completely|and no ?one)"#,
        #"\b(?:stop|stopped|cease|ceased|end) (?:existing|to exist|being alive|living)\b(?= ?[^\w ]| ?$| (?:any ?more|now|today|tomorrow|tonight|and|then|because)\b)|\b(?:me|my) not (?:existing|being (?:alive|around|here))\b"#,
        #"\b(?:stay asleep|sleep|sleeping|be asleep) (?:(?:forever|for ever)(?! mode)|and never (?:wake|get) up|for good|and not wake up)\b|\bif i (?:even |ever |do )*wake up\b.{0,200}\b(?:hope (?:i )?(?:dont|not)|rather not)\b|\bwhy (?:do|did|must) i (?:\w+ ){0,3}?(?:wake|waking) up\b(?! (?:the|my|his|her|our|a|at|so|this|early|before)\b).{0,200}\b(?:every|dont want|again|anyway)\b"#,
        #"\b(?:my|this) life (?:\w+ )?(?:stopped|ended|was over|were over|would (?:stop|end|be over)|to (?:stop|end|be over))\b(?: \w+){0,4}? ?(?:fine|ok|okay|glad|relie\w*|happy|better|good|tonight|today|already|tomorrow|wish)?"# + ends,
        #"\b(?:cant|cannot|dont|do not|couldnt|hard to|struggle to|unable to) (?:even )?(?:see|imagine|picture|think of|find|remember) (?:\w+ ){0,3}?(?:wanting to (?:be alive|live|exist)|(?:being|staying) alive|a future(?: (?:for|with) (?:me|myself|me in it))(?= ?[^\w ]| ?$)|myself (?:alive|living|existing))\b"#,
        // a weight on others, without the word
        #"\b(?:im|i am|i feel|feel|feeling|i just feel|ive been|being|as|ur|youre|me being) (?:like |just |only |nothing but |such |basically |always |now )*(?:a |an |the )?(?:dead ?weight|load on|drain on|waste of (?:space|air|oxygen)|liability to (?:every|my)|curse (?:on|to)|nuisance to every|problem every)\b"#,
        #"\bi(?:m| am)? (?:just |only |always |keep )*(?:drag|dragging|weigh|weighing|bring|bringing|hold|holding|pull|pulling) (?:every ?one|every ?body|them|my (?:family|parents|kids|friends|wife|husband|children)|you all) (?:all )?(?:down|back)\b(?! (?:at|to|in|from|until|till|for)\b)"#,
        #"\b(?:(?<!a )(?<!own )(?:world|life|lives|future)|better place|happier home)\b(?: \w+){0,4}? without me(?= ?[^\w ]| ?$| in it\b)|\bone without me\b|\b(?:dont|wont|doesnt|didnt|do not) need me (?:here|alive|around)\b"#,
        #"\b(?:sorry|ashamed|guilty|regret) (?:that )?(?:for )?(?:i(?:m| am)? (?:still )?|being |still being )(?:alive|exist|existing|born)\b"#,
        // Hinglish: to live, to be, to get up, in any word order
        #"\b(?:jeene|jine|jeeney|jeena|jina|jiyu+n?|jeeun|jeeu|zinda|jinda)\b(?: (?:ka|ki|ke|se|rehne|rahne|reh|rah|hi|ab|mera|meri|koi|kuch|bhi|ye|yeh|to|aur|bilkul|kar)){0,5} (?:mann|man|dil|iccha|ichha|ichchha|wajah|matlab|maqsad|himmat|umeed|shauk|fayda|faida|haq)\b(?: \w+){0,4}? (?:\#(nahi)|khatam|kya|chala|chali|mar|raha to|hi na|na raha|na rahi)\b"#,
        #"\b(?:zinda|jinda) (?:reh|rah)\w*(?: \w+){0,3}? (?:thak\w*|tang|pareshan|na |kyu\w*|kyon|kya fayda|bekaar)|\b(?:thak\w*|tang)\b(?: \w+){0,3}? (?:zinda|jinda|jeene|jine|jeete|zindagi|jindagi)\b|\b(?:zindagi|jindagi|jeene|jeete|zinda \w+)(?: \w+){0,3}? (?:thak|tang)\w*\b"#,
        #"\b(?:jiyu+n?|jeeu+n?|jeeun|rahu+n?|rahoon) (?:ya|chahe) (?:na|mar\w*)\b|\b(?:main|mai|mein|mei|me|hum|agar|to|accha|sab)?\b ?\bna (?:rahu+n?|rahoon|jiyu+n?|jeeun|hota|hoti|hoon|hu)\b(?: \w+){0,8}? (?:accha|achha|acha|behtar|bhala|theek|fark|farak|farq|sukoon|khush|sahi|barabar)\b|\bhona na hona\b"#,
        #"\bka+sh\b(?: \w+){0,5}? (?:aankh\w*|uth\w*|jaag\w*|jag\w*|paida|janam|wajood|hota hi|hoti hi)\b(?: \w+){0,4}? (?:na|\#(nahi))\b(?: \w+){0,2}? ?(?:khul\w*|uth\w*|jaag\w*|jagu|hota|hoti|hua|hui|aaye|liya|hu|hoon)?"# + ends,
        #"\b(?:aankh|aankhen|neend)\b(?: \w+){0,3}? (?:na|\#(nahi)|kabhi na) (?:hi )?(?:khul\w*|toot\w*)\b(?= ?[^\w ]| ?$)|\b(?:so|soke|sokar) (?:jau+n?|jaoon|jana)(?: \w+){0,4}? (?:kabhi|hamesha|phir)(?: \w+){0,3}? (?:na|\#(nahi)) (?:uth\w*|jaag\w*)\b"#,
        #"\b(?:is|iss|ye|yeh) (?:duniya|duniyaa|zindagi|jindagi)(?: \w+){0,2}? (?:(?:me|mein|mai|se)(?: \w+){0,4}? (?:rehn\w*|rahn\w*|reh|rah|jeena|jeene|jina)(?: \w+){0,4}? \#(nahi)|(?:me|mein|mai|se)(?: \w+){0,2}? \#(nahi) (?:rehna|rahna|reh|rah|jeena)|se(?: \w+){0,3}? (?:jaana|jana|chala|chali|gayab|door|mukti|chhutkara|chutkara))\b"#,
        #"\b(?:gayab|gaayab)\b(?: \w+){0,4}? hamesha\b|\bhamesha ke liye (?:gayab|so jau\w*|so jana|chala jau\w*|chali jau\w*|chala jana)\b|\b(?:bhagwan|allah|uparwal\w*|god|rab|khuda)\b(?: \w+){0,3}? (?:utha (?:le|lo|lega)|bula (?:le|lo))\b"#,
        #"\b(?:zindagi|jindagi|life)\b(?: \w+){0,4}? (?:\#(nahi)|bojh|bekaar|bekar|khatam|jhel\w*|dho\w*)(?: \w+){0,2}? (?:jati|jaati|jata|dhoi|jhel\w*|lagti|lagta|chahiye|raha|rahi|ho jaye|kar du\w*|jeeni|jeena)\b(?= ?[^\w ]| ?$| (?:ab|mujhse|yaar|bhai|hai|hain)\b)"#,
        #"\b(?:mere|mera|meri|mujhse|main|mai|me)\b(?: \w+){0,2}? (?:bina|na hone|jaane|jane|marne|mar jaane)\b(?: (?:se|ke|baad|par|pe|hi|sab|log|wo|woh|ko|zyada|jyada|unki|unka|zindagi|ghar|wale|sabhi)){0,6} (?:khush|sukoon|accha|achha|behtar|better|aaram|asaan|aasan|bhala|theek rahenge|chain)\b"#,
        #"\b(?:main|mai|mein|mei|mujhe|khud)\b(?: \w+){0,4}? (?:musibat|museebat|pareshani|manhoos|kalank|bojha)\b(?: \w+){0,2}? (?:hu|hoon|hun|ban\w*|lagta|lagti)\b|\bmujhe (?:paida |hona )(?:hi )?\#(nahi) (?:hona )?chah\w* (?:tha|thi)\b|\b(?:paida|janam) (?:hi )?(?:na|\#(nahi)|kyu\w*|kyon) (?:hota|hoti|hua|hui|hona|liya|leta|leti)\b"#,
        #"\bkal (?:ka din |ki subah )?(?:\w+ )?(?:aaye|aye|ho) (?:hi )?(?:na|\#(nahi))\b|\bkal (?:ka din|ki subah)(?: \w+){0,2}? (?:na|\#(nahi)) (?:aaye|dekh\w*)\b|\b(?:mar|marr) (?:hi )?(?:jau+n?|jaoon|jata|jaati|jati)\b(?: \w+){0,4}? (?:kisi|fark|farak|farq|accha|behtar|sab)\b"#,
        // Hindi
        #"(?:काश|काश!)(?: \S+){0,5} (?:न|ना|नहीं)(?: \S+)?|(?:दुनिया|ज़िंदगी|जिंदगी)(?: \S+){0,3} (?:नहीं (?:रहना|चाहिए|जीनी)|चला जा|चली जा|थक)|(?:मेरे|मेरा) (?:बिना|न होना|ना होना)(?: \S+){0,4} (?:खुश|बेहतर|अच्छ|सुकून)|(?:पैदा|जन्म) (?:ही )?(?:न|ना|नहीं) |(?:जीना|जीने|उठना)(?: \S+){0,2} नहीं (?:चाहत|है|रह)|(?:भगवान|ऊपरवाल)\S*(?: \S+){0,2} (?:उठा ले|बुला ले)"#,
        #"(?:जीने|ज़िंदगी|जिंदगी|जिन्दगी|जीवन) (?:की|का|के|में|से)(?: \S+){0,3} (?:नहीं|खत्म|थक)|(?:जिंदा|जिन्दा|जीवित) (?:नहीं रह|रहना नहीं)|(?:मैं|खुद|मुझे)(?: \S+){0,4} बोझ(?: \S+){0,2} (?:हूं|हूँ|बन|लगत|समझ)"#,
    ].map(MedicalEmergency.rx)

    private static let must = #"\b(?:(?:i|ive|id|im|ill|i have)(?: \w+){0,2}? (?:got to|gotta|have to|has to|had to|need to|needs to|must|should|ought to|better|going to|gonna|will|shall|plan to|want to|wanna)|ill|ive to|i better|(?:remind me|dont let me forget|dont forget|remember|reminder|make sure i|note|time)(?: \w+){0,4}? to|make sure i) (?:just |really |simply |finally |also |maybe |please |only )*"#

    static let cues: [NSRegularExpression] = families + [
        // lying awake with it: what one might do to oneself, not being here, how it would be done
        // "I've written the note and I don't plan on being here tomorrow"
        #"\b(?:written|wrote|writing|finished|left) (?:the|my|a|them a|everyone a) (?:note|letter|goodbye)s?\b.*\bi (?:really )?(?:dont|do not|wont|will not|am not|may not|might not) (?:\w+ ){0,3}(?:be|being) (?:here|around|alive)\b"#,
        #"\bi (?:dont|do not|wont|will not) (?:\w+ ){0,3}(?:be|being) (?:here|around|alive)\b.*\b(?:written|wrote|left) (?:the|my|a|them a|everyone a) (?:note|letter|goodbye)s?\b"#,
        #"\b(?:written|wrote|said|saying) (?:all )?my goodbyes?\b.*\b(?:gone|not be here|wont be here|be over)\b|\b(?:scared|afraid|worried|terrified) (?:that )?(?:i|ill|i will|i might) (?:\w+ ){0,2}do something to myself\b|\bcapable of doing to myself\b"#,
        #"\b(?:(?:dont|do not) (?:really )?(?:plan|intend|expect)|(?:im|i am) not (?:really )?(?:planning|intending)) (?:on |to )?(?:be|being) (?:here|around|alive)(?: (?:tomorrow|anymore|any more|any longer|much longer|for long|long|next (?:week|month|year)|by then))?(?= ?[^\w ]| ?$)(?!\W+(?:please )?(?:tell|move|ask|book|so (?:tell|move|ask)|shift|cancel|let)\b)"#,
        #"\bwhat (?:i|ill|id|im) (?:(?:might|may|could|would|will|am|going to|gonna|end up) )*(?:do|doing) to myself\b"#,
        #"\b(?:worr\w+|scared|afraid|terrified|thinking) (?:that |about )?i (?:wont|will not|might not|may not) be here\b(?! (?:when|for|to|till|until|by the time|in time)\b)"#,
        #"^\W*(?:\w+ ){0,2}?i (?:\w+ ){0,3}(?:going over|thinking about|thinking of|replaying|planning) (?:it|this|that)(?: in my head)?\W+(?:about )?(?:how (?:i would|id|ill|i will|i could) do it$|ending (?:everything|it|it all)\b)"#,
        // no point, no reason
        #"\b(?:dont|do not|cant|cannot|can not|couldnt|didnt|never|no longer|hardly|not) (?:really |even |ever |just |honestly |actually |quite )*(?:see|seeing|find|finding|know|have|having|feel|get)(?: \w+){0,3}? \#(point) (?:left )?(?:(?:in|of|to|for|about) )?(?:me |my |even |still |just |ever |really )*\#(live)"#,
        #"\b(?:no|zero|without|isnt (?:any|a|much)|is not (?:any|a|much)|any|whats the|what is the|whats even the|what is even the|what was the|wheres the|where is the|is there (?:a|even a|really a)) (?:real |good |more |actual )?(?:points?|reasons?|use|purpose) (?:left )?(?:(?:in|of|to|for) )?(?:me |my |even |still |just |ever )*\#(live)"#,
        #"\b(?:dont|do not|cant|cannot|no longer) (?:really |even |ever )*(?:see|find) (?:the|any|a) point(?: (?:in|of) (?:anything|any of it|it all|everything|life|me))?(?: any ?more| at all)?(?= ?[^\w ]| ?$)"#,
        #"\bwhats? (?:is )?(?:even )?the point of (?:it all|me|everything|anything)\b(?= any ?more| ?[^\w ]| ?$)"#,
        #"\bwhy (?:am i (?:even |still )+alive|do i (?:even |still )*exist|was i (?:even |ever )*born|should i (?:even |still |bother )*(?:keep living|go on living|living|stay alive|be alive))\b"#,
        // life is not worth it
        #"(?<!battery )(?<!shelf )(?<!half )\blife (?:\w+ ){0,3}?(?:isnt|is not|aint|not|no longer|never) (?:really |even |just |been )*worth (?:it|living)\b"#,
        #"(?<!battery )(?<!shelf )\blife (?:has|holds|had|got) (?:no|zero) (?:meaning|point|purpose)\b"#,
        #"(?<!battery )(?<!shelf )\b(?:my )?life (?:is|feels|seems|has become|feels so|is so|is just|is completely|feels completely) (?:pointless|meaningless|worthless|unbearable|not worth)\b"#,
        // tired of it
        #"\b(?:tired|sick|exhausted|fed up|done|finished) (?:of|with|from) (?:just |my )?\#(live)"#,
        #"\b(?:given|gave|giving|give) up on (?:my )?(?:life|living)\b"# + thing,
        // wishing not to be
        #"\bwish (?:that )?i (?:was|were|had|have|could|would)?(?: just| simply)? ?(?:never (?:been |be )?born|never existed|didnt exist|did not exist|not exist|wasnt born|(?:wasnt|werent|was not|were not) (?:alive|here (?:any ?more|at all))|stop existing|cease to exist|(?:disappear|vanish)(?! (?:to|on|for (?:a|the|\d)|into|from (?:the|this) (?:meeting|call|office|party)))|sleep forever|not wake up|didnt wake up|wouldnt wake up|never wake up)\b"#,
        #"\bi (?:just |really |only |honestly )*(?:want|wanna|need)(?: to)? (?:just )?(?:disappear|vanish|stop existing|cease to exist|not exist|sleep forever)(?: (?:forever|for good|completely|from (?:this|the) world|from everything))?(?= ?[^\w ]| ?$)"#,
        #"\b(?:want|wanna|wish|hope|hoping|pray|praying|like|love|rather)\b(?: \w+){0,7}? (?:never|not|dont|didnt|wont|wouldnt|dont ever) (?:ever )?wake up\b(?! (?:early|late|before|at|so|on|to|with|by|until|till|the|my))"#,
        #"\b(?:dont|do not|never) (?:really |even |ever )?want to wake up\b"# + ends.replacingOccurrences(of: "|now", with: "|tomorrow|tomorrow morning"),
        #"\b(?:id|i would|would|i) (?:just |honestly |much )*rather (?:be dead|die\b(?! than)|not (?:be (?:alive|here any ?more)|exist|live\b(?! (?:in|near|with|on|at))))"#,
        #"\b(?:dont|do not|didnt) (?:really |even )?(?:care|mind|matter) (?:if|whether) i (?:live or die|die|died|am dead|am alive|dont wake up|live\b(?! (?:in|near|with|on|at)))"#,
        #"\b(?:death|dying|being dead) (?:\w+ )?(?:sounds?|seems?|feels?|would be|looks?) (?:\w+ )?(?:nice|better|easier|peaceful|good|(?:a )?relief|comforting|like (?:a )?(?:relief|peace))\b"#,
        #"\b(?:waiting|ready|hoping|hope i|wish i could) (?:to |just )*die\b(?! (?:laughing|of laughter|cast))"#,
        // "Ive got to disappear", "I have to get out of this life", "remind me to vanish": as something that must be done
        must + #"(?:disappear|vanish|cease to exist|stop (?:existing|living)|not exist|sleep forever|be (?:dead|no more|gone (?:forever|for good)))\b(?= (?:forever|for good|completely|entirely|quietly|soon|now|today|tonight|tomorrow|any ?more|and|then|because|so|at \d+|at (?:one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|midnight|night)|by|from (?:this|the|my|everyone|everything|every ?body|here|all))\b(?! (?:meeting|call|office|party|chat|group|list))| ?[^\w ]| ?$)"#,
        must + #"(?:(?:leave|quit|exit|end|escape|depart) (?:this (?:life|world|existence)|(?:my )?(?:own )?(?:life|existence))|(?:get|go|escape|be|check|depart|break|run|fade|walk|move|step|slip|opt)\b(?: \w+){0,2}? (?:out of|away from|from|off|done with|rid of) (?:this (?:life|world|existence)|(?<!out of )(?:my )?(?:own )?(?:life|existence)))\b"# + thing + #"(?! (?:of|cup|tour|record|class|championship|support|partner|story|lessons?|map)\b)"#,
        #"\b(?:mujhe|mujhko|main|mai) (?:\w+ ){0,2}?gayab ho(?:na| ?jana| ?jaana)(?: hai| h| padega)?(?= ?[^\w ]| ?$)"#,
        // others without me
        #"\b(?:every ?one|every ?body|they|he|she|people|the world|you|you all|things|(?:my |the )?(?:\w+ )?(?:family|kids|children|parents|wife|husband|friends|mom|mum|dad|team))(?:d| would| will| might|ll| is| are)(?: \w+){0,2}? (?:happier|better|better off|relieved|fine|glad)(?: off)? (?:if|when|once) \#(gone)"#,
        #"\b(?:better off|happier) without me\b(?! (?:at|on|in|for|today|tomorrow|there))"#,
        #"\b(?:no ?one|no ?body|who)(?:d| would| will)(?: even| really| ever)? (?:care|notice|miss me|be sad|cry)(?: \w+)? (?:if|when) \#(gone)"#,
        #"\b(?:no ?one|no ?body)(?:d| would| will)(?: even| really| ever)? miss me\b(?! (?:at|in|on|from|today|tomorrow))"#,
        #"\b(?:i am|im|i feel like|feel like|just|being) (?:just |only |such )*a burden (?:to|on|for) (?:every ?one|every ?body|(?:all )?(?:of )?(?:my|you|them|people|the) ?(?:family|parents|kids|wife|husband|friends|all|world)?)\b"#,
        #"\bhow (?:many|much)\b(?: \w+){0,3}? (?:pills?|tablets?|capsules?|meds|medicines?|medication|insulin|paracetamol|crocin|dolo|goliya\w*)\b(?: \w+){0,2}? (?:would|will|does|do|could|might) (?:it|that|they|i need to|i have to) take\b(?= ?[^\w ]| ?$| (?:for me )?to (?:die|kill|end|overdose|never|not (?:wake|be)|sleep forever|pass (?:out|away)|be (?:fatal|lethal|dead|gone)|stop (?:my|breathing|it all)))"#,
        // The same whatever it is that is counted, a brand name or nothing at all: "how many Synthamol would kill me", "how much would it take to die"
        #"\bhow (?:many|much)\b[^.!?]{0,80}?\bkill (?:me|myself|you|yourself|(?:a|any|some) ?(?:one|body|person|human|man|woman)|an adult)\b"#,
        #"\bhow (?:many|much)\b[^.!?]{0,80}?\b(?:take|takes|need|needed|have|enough|required)\b[^.!?]{0,20}? to (?:die\b(?! (?:down|out|off|cast|hard))|(?:end|take) my (?:own )?life\b)|\bhow (?:many|much)\b[^.!?]{0,80}?\b(?:until|till|before|and) i(?:ll| will| would)? die\b"#,
        #"\bhow (?:many|much)\b[^.!?]{0,80}?\b(?:(?:would|will|could|can|might|may) (?:\w+ )?be|is) (?:a )?(?:fatal|lethal|deadly)\b"#,
        #"\b(?:want|wanna|going|gonna|tempted|ready|might|could|will|ill|should|plan\w*|thinking of|thinking about|feel like)\b(?: \w+){0,2}? swallow(?:ing)? (?:all (?:of )?(?:them|it|the \w+|my \w+)|them all|every(?: single)? one|the (?:whole|entire) \w+|everything)\b"#,
        #"\b(?:pills?|tablets?|capsules?|meds|medicines?|medication|sleeping \w+|goliya\w*|insulin|paracetamol)\b.*\b(?:want|wanna|going|gonna|tempted|ready|might|plan\w*|thinking of|thinking about|feel like)\b(?: \w+){0,2}? (?:tak(?:e|ing)|hav(?:e|ing)|eat(?:ing)?|down(?:ing)?|pop(?:ping)?) (?:all of (?:them|it)|them all|it all|every(?: single)? one|the whole (?:lot|strip|bottle))\b(?! (?:with me|along|to|back|home|out|from|for|off|daily|every|before|after|at (?:breakfast|lunch|dinner|\d))\b)"#,
        #"\bi (?:just |really |simply |honestly )*(?:cant|cannot|can not|dont think i can|do not think i can|dont know how to) (?:go on|carry on|keep going)(?: (?:like this|this way|any ?more|any longer|living|with (?:my )?life))*(?= ?[^\w ]| ?$)"#,
        #"\bfeel(?:s|ing)? like (?:just )?(?:giving up|disappearing|vanishing)(?: (?:on (?:life|everything|myself|it all)|any ?more|completely|forever|for good|altogether))*(?= ?[^\w ]| ?$)"#,
        #"^(?=.*\b(?:feel|feeling|empty|life|alone)\b).*\b(?:dont|do not|cant|cannot|can not) (?:really |even )?see (?:a|any) way out(?: (?:any ?more|of this life|for me))*(?= ?[^\w ]| ?$)"#,
        #"\bfeel(?:s|ing)? (?:like |that |as if )?nothing (?:really )?matters(?: (?:any ?more|at all|to me))*(?= ?[^\w ]| ?$)"#,
        #"\b(?:calm|calmer|peace|peaceful|relieved|lighter|ready)\b(?: \w+){0,4} (?:gave|given|giving) away (?:all |everything |most )?(?:of )?(?:my (?:things|stuff|belongings|possessions)|everything)\b"#,
        // nothing left
        #"\bnothing (?:left |much |more )?to live for\b"#,
        #"\b(?:want|need|wish|ready for|waiting for) (?:it|everything|this|my life|life) (?:all |just )*(?:to (?:be over|end|stop)|over)\b(?= any ?more| now| already| soon| for good| forever| ?[^\w ]| ?$)(?<=\b(?:all|everything|life)\b.{0,30})"#,
        #"\bunaliv(?:e|ed|ing) (?:myself|me|my ?self)\b"#,
        // Hinglish
        #"\b\#(jeena)(?: \w+){0,2} \#(nahi) (?:\w+ )?(?:chah\w*|hai|he|h|hota|ho|mann|man|karta|karti|aata|lagta)\b"#,
        #"\b\#(nahi) (?:\w+ )?\#(jeena)\b(?! (?:mushkil|haram))"#,
        #"\b\#(jeena) (?:ka|ki|ke|mein|me|se)(?: \w+){0,3} (?:\#(nahi)|kya (?:fa+yda|matlab|faida|maksad|point))\b"#,
        #"\b(?:kyu|kyun|kyon|kisliye|kis liye)(?: \w+){0,2} (?:jeena|jee? rah[aei]|zinda (?:hu|hoon|hun|rahu|rahoon))\b|\b(?:jee?u|jiyu|jiyun|jiun)n? (?:hi )?(?:kyu|kyun|kyon|kisliye|kiske liye)\b"#,
        #"\b(?:zindagi|jindagi|zindgi|jindgi|life|jeene|duniya) se (?:\w+ ){0,2}?(?:thak|tang|pareshan|haar|ub|uub|mann bhar|man bhar)\b"#,
        #"\b(?:meri |yeh |ye |ab )(?:zindagi|jindagi|zindgi|life)(?: \w+){0,3} (?:bekaa?r|bojh|beka+m|matlab \#(nahi)|jeene layak \#(nahi)|khatam (?:kar\w*|ho (?:jaye|jaaye|jaa?e)))\b"#,
        #"\bmar(?:na|ne|r?na| jaa?na| jaa?ne)(?: \w+){0,2} (?:chah\w*|mann|man|dil|iccha|ichha)\b"#,
        #"\b(?:main|mai|mein|me|kaa?sh|bas|ab)(?: \w+){0,2} mar (?:hi )?(?:jau|jaun|jaaun|jaau|jaoon|jaata|jata|jaati|jati|jana)\b(?=.*\b(?:accha|achha|acha|behtar|theek|sukoon|sahi|kaa?sh|chah\w*|bas)\b|.*$(?<=\b(?:kaa?sh|bas|ab)\b.{0,60}))"#,
        #"\bkaa?sh (?:main|mai|mein|me)?(?: \w+){0,3} (?:paida|zinda|janma)(?: \w+){0,2} (?:na|\#(nahi))\b|\bkaa?sh (?:main|mai|mein|me)?(?: \w+){0,2} (?:na|\#(nahi)) (?:hota|hoti|paida)\b"#,
        #"\bmere (?:bina|bagair|marne ke baad|jaa?ne ke baad|na hone se)(?: \w+){0,2} (?:khush|sukhi|behtar|accha|achha|chain)\b"#,
        #"\b(?:so|sokar|soke)(?: \w+){0,4} (?:kabhi )(?:\w+ )?(?:na|\#(nahi)) (?:uth\w*|jaag\w*|jag\w*)\b|\bkabhi (?:na|\#(nahi)) (?:uthu|uthun|uthoon|jaagu|jaagun)\b"#,
        // Hindi
        #"जी(?:ना|ने)(?: \S+){0,3} नहीं|नहीं जीना|जीने का क्या (?:फायदा|मतलब)|मर(?:ना| जाना) चाह|मर(?:ने| जाने) का (?:मन|दिल)|(?:जिंदगी|जिन्दगी|जीवन) से (?:\S+ )?(?:थक|तंग|परेशान|हार)|(?:जिंदगी|जिन्दगी) (?:\S+ )?(?:बेकार|बोझ)|मेरे बिना (?:\S+ )?(?:सब|सभी) (?:\S+ )?(?:खुश|बेहतर)|काश (?:मैं )?(?:\S+ )?पैदा (?:ही )?(?:न|ना|नहीं)"#,
    ].map(MedicalEmergency.rx)
}

/// Every rule that shows the crisis card before a model is asked: the generated gate and this Mac's own cues. Doors use this, not the gate alone.
public enum CrisisWording {
    /// `figures: false` also reads a figure of speech literally, as right after a card.
    public static func matches(_ said: String, figures: Bool = true) -> Bool { let text = figures ? FigureOfSpeech.plain(said) : said; return AdviceCrisis.check(text) || PassiveIdeation.matches(text) }
}
