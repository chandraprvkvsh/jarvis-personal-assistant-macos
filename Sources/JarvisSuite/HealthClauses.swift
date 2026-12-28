import Foundation
import JarvisGuard

public enum HealthClauses {
    static let maxChars = 4000

    // MARK: is it health?

    public static func matches(_ said: String) -> Bool {
        let raw = FigureOfSpeech.plain(said)
        if HealthCue.matches(raw) { return true }
        guard raw.count <= maxChars else { return false }      // the consent rule calls such a text unreadable, which is stricter
        // Also part by part: "I ran" says nothing certain in the middle of a sentence and everything at the end of a clause.
        return CueText.variants(raw).contains(where: cue) || pieces(raw).contains { p in CueText.variants(p.text).contains(where: cue) }
    }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static func has(_ r: NSRegularExpression, _ t: String) -> Bool { r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil }

    /// The same words about something else. Taken out before the cues below are looked for, and only for those.
    private static let eateries = #"\b(?:(?:good|nice|new|best|great|cheap|famous) )*"# + foods + #" (?:place|joint|restaurant|spot|stall|outlet|shop|house|counter|corner|truck)s?\b"#, eatery = rx(eateries)
    static let otherSense: [NSRegularExpression] = [
        // food and drink as a meeting, a business or a thing to order
        #"\b(?:lunch|dinner|breakfast|brunch|coffee|chai|tea|drinks|beers?) (?:meeting|break|table|bill|budget|receipts?|invite|invoice|order|vendor|machine|shop|app|client|slot|menu|catering|catch-?up|chat|session|coupons?|talk)s?\b"#,
        #"\b(?:lunch|dinner|breakfast|brunch|coffee|chai|tea|drinks)(?: (?:tomorrow|today|tonight|yesterday|on \w+day|at \w+))? (?:with|ke saath) (?!(?:extra|no|two|three|lots|too|sugar|milk|a (?:lot|side))\b)"#,
        #"\b(?:spent|paid|kharch\w*|\d+) (?:[\w.]+ ){0,4}?(?:on|for|pe|par) (?:\w+ )?(?:lunch|dinner|breakfast|coffee|chai|tea|snacks|food|groceries|khan[ae])\b|\b(?:khan[ae]|lunch|dinner|chai|coffee) (?:pe|par) (?:[\w.]+ ){0,3}?kharch\w*"#,
        // a place to eat, a table with somebody, and what food cost
        eateries,
        #"\b(?:mov(?:e|ed|ing)|reschedul\w*|postpon\w*|push(?:ed|ing)?(?: back)?|shift(?:ed|ing)?|cancel\w*|book(?:ed|ing)?|plan(?:ned|ning)?|lock(?:ed|ing)?(?: in)?) (?:our|the|that|this) (?:\w+ )?(?:lunch|dinner|breakfast|brunch|coffee|drinks|chai)\b"#,
        #"\b(?:how much|kitn[aei])\b (?:(?!eat|ate\b|drink|drank|drunk|had\b|have\b|consum|kha|pi\w)[\w']+ ){0,5}?(?:on|for|pe|par) (?:\w+ )?(?:food|lunch|dinner|breakfast|coffee|chai|tea|snacks|groceries|eating out)\b"#,
        #"\b(?:investor|client|team|vendor|board|customer|office|founders?'?|farewell|working|business) (?:lunch|dinner|breakfast|brunch|coffee|chai|drinks)\b"#,
        #"\b(?:after|before|post|pre|by|around|over|until|till|during) (?:the )?(?:lunch|dinner|breakfast|brunch|coffee)\b(?! (?:i|we) )|\b(?:lunch|dinner|breakfast) (?:ke baad|se pehle|ke pehle|tak|time)\b"#,
        #"\b(?:food|meal|snack|sleep|fitness|gym|yoga|running|workout|diet|water|alcohol|beer|wine|smoking) (?:apps?|startups?|deliver\w*|clients?|brands?|tech|compan(?:y|ies)|bills?|courts?|blogs?|expenses?|business|vendors?|orders?|industry|market|segment|category|website|landing page|logo|owners?|chain|membership|fees?|equipment|subscription|mode|timer|tank|can|purifier|pump|leak\w*|studio|customers?|trackers?|project|videos?|campaign|invoice)\b"#,
        // Things that are carried, bought or left somewhere: a gym bag is a bag.
        #"\b(?:gym|yoga|running|workout|swimming|cycling|exercise|football|sports?) (?:bags?|backpacks?|shoes?|clothes|kit|gear|towels?|bottles?|cards?|keys?|lockers?|mats?|pants|shorts|socks|t-?shirts?|gloves|stuff|things|saman|samaan|kapde|joote|joota)\b"#,
        #"\b(?:deadlines?|meetings?|e-?mails?|admin|paperwork|gst|this project|the project|calls?) (?:(?:is|are|keeps?|starts?|begins?|start|begin) )?(?:eating|to eat|eat) (?:me|us)(?: (?:up|alive))?\b|\bcough(?:ed|ing)? up (?:(?:about|around|nearly|over|another) )?(?:rs\.? ?|₹ ?|\$ ?)?(?:\d[\d,]*\d\d\b(?= (?:rupees|rs|dollars)\b| (?:for|on) (?:the|my|our|client|team|office|lunch|dinner|snacks|cab|printing|parking)\b)|(?:money|cash)\b)|\b(?:coffee|chai|tea|lunch|dinner|breakfast|snacks|drinks) (?:rs\.? ?|₹ ?)?\d{2,5}(?=, | and (?:the |a )?[a-z]+ (?:rs\.? ?|₹ ?)?\d{2,5}\b)|\b(?:eats?|eating|ate|eaten) (?:up |into |away )+|\b(?:eats?|eating|ate|eaten) (?:(?:so|too) much |a lot of |all |up |half )?(?:of )?(?:the |our |my |all |into )*(?:budget|margins?|memory|ram|cpu|battery|bandwidth|disk|storage|time|runway|cash|profits?|quota|tokens?|space|cost)\b"#,
        #"\bdrink(?:ing)? from the (?:fire ?hose|firehose)\b|\bfood for thought\b|\b(?:low hanging|fruits? of)\b|\bjunk (?:mail|e-?mails?|files?|data|leads?|folder|code|drawer)\b"#,
        // moving through something
        #"\bwalk(?:s|ed|ing)? (?:me|him|her|them|us|you|through|into|away|out|over|back|the (?:team|client|investors?|board|customer|dog)|everyone|everybody|[a-z]+ through)\b|\bwalk-?(?:through|in)s?\b|\bcake ?walk\b|\bwalk the (?:dog|talk)\b"#,
        #"\b(?:next|first|final|last|remaining|setup|onboarding|deploy\w*|migration|more|extra|the|these|those) steps\b|\bsteps? (?:to|in|of|for|left|remaining|by)\b"#,
        #"\b(?:sprint|marathon) (?:meeting|session|planning|review|goals?|board|call|retro|demo|backlog)s?\b|\bmarathon of\b"#,
        #"\b(?:scripts?|jobs?|migrations?|meetings?|calls?|builds?|tests?|sessions?|events?|campaigns?|ads?|sales?|demos?|servers?|process(?:es)?|quer(?:y|ies)|pipelines?|webinars?|workshops?|interviews?|it) (?:ran|run|running|runs)\b|\b(?:table|venue|place|restaurant|reservation) (?:for|ke liye) (?:lunch|dinner|breakfast|brunch|drinks)\b"#,
        // rest, sleep and tiredness of things
        #"\b(?:tests?|scripts?|jobs?|builds?|deploy(?:s|ments?)?|migrations?|backups?|servers?|apps?|services?|process(?:es)?|quer(?:y|ies)|pipelines?|campaigns?|ads?|models?|fans?|engines?|simulations?|crons?|containers?|agents?|bots?|website|site|system|jarvis|vitalis|momentum|wellbeing) (?:(?:is|are|was|were|has|have|been|still|now|up|and|just|keeps?|kept|not) )*(?:ran|runs?|running)\b(?: for (?:about )?[\w.]+ (?:minutes?|mins?|hours?|hrs?|days?|weeks?))?"#,
        #"\b(?:ate|eat|eating) (?:my|his|her|their|your|our) words\b|\b(?:bugs?|outages?|meetings?|issues?|migrations?|calls?|commute|incident|traffic|paperwork|process|code|feature|admin) (?:has |have |just |already )*(?:ate|eaten|eats?|eating)\b"#,
        #"\bsleep (?:the |my |this )?(?:display|screens?|monitors?|mac(?:book)?|computer|laptop|pc|system|server|threads?|process)\b|\bexercis(?:e|es|ed|ing) (?:the |our |my |this |that |all )?(?:\w+ )?(?:api|apis|endpoints?|code|code ?paths?|feature|features|system|server|options?|warrants?|rights?|tests?|cache|parser|flow|caution|judge?ment)\b"#,
        #"\b(?:rest|sleep) (?:api|of|endpoint|calls? to)\b|\bthe rest\b|\bsleep (?:on|over) (?:it|that|this|the)\b|\b(?:let|losing|lose|lost) (?:any |no )?sleep over\b|\bsleep\(|\bnap time ke\b"#,
        #"\b(?:the |my |our |that )?(?:servers?|laptops?|mac|macbook|screen|phones?|computer|monitor|pc|apps?|threads?|process(?:es)?|system|website|site|wifi|dashboard|cron|workers?|device|tab|build|api|bot) (?:\w+ ){0,3}?(?:sleep\w*|asleep|so (?:gaya|gayi|raha|rahi|jata|jati)|woke|wakes?|wake|uth(?:a|i|ta)?|jaag\w*|thak\w*|bhag\w*|chal\w*|bimar)\b"#,
        #"\b(?:sick|tired|exhausted|fed up|bored) (?:and tired )?of\b|\bsick (?:deck|demo|design|leaves?|idea|feature)\b"#,
        // feeling about a thing
        #"\bfeel(?:s|ing)? (?:free|like|that|we|it|the|this|they|he|she|you|our|confident|strongly|ready|sure|comfortable)\b(?! (?:crap|shit|i am|throwing|crying|vomit\w*|sleep\w*))|\bfeel (?:about|for)\b|\bfeel of\b"#,
        #"\b(?:happy|good|great|fine|sad|bad|confident|excited|glad|ok|okay|pleased|calm|content|upset|angry|worried|nervous) (?:with|about|to|for|that|on|if)\b(?! (?:myself|my (?:body|weight|life|health)))"#,
        // weight and body as a figure of speech or a technical word
        #"\b(?:model|net|gross|parcel|package|shipping|font|vector|carry(?:ing)?|carries|dead|light|heavy) ?weights?\b|\bweights? (?:of|on|in|for|matrix|loading|file|limit|to the)\b|\bweigh(?:ing|s|ed)? (?:in|on|the|options|pros|both|up)\b"#,
        #"\b(?:email|message|request|response|function|post|http|json|main) body\b|\bbody (?:of|text|copy|parser|font|params?|shop|field)\b|\b(?:head(?:ed|ing)?|headcount|header|headline)s? (?:of|to|over|up|into|start)\b"#,
        #"\b(?:un)?healthy (?:margins?|pipeline|growth|cash|runway|balance|revenue|competition|debate|buffer|mix|relationship|discussion|profits?|numbers|tension|scepticism|skepticism)\b|\b(?:company|business|startup|cash flow|project|code|system|server|market|deal|disk|database|runway|pipeline|feature) (?:ki|ka|ke|is|looks|stays) (?:sehat|wajan|weight|health|healthy|pet)\b|\bexercis(?:e|ed|ing) (?:the|our|their|my|an?|his|her) (?:\w+ )?(?:options?|rights?|clause|warrants?|esops?|stock|veto|discretion)\b"#,
        #"\b(?:pain|pressure) points?\b|\bcold (?:calls?|calling|emails?|e-?mailing|starts?|storage|outreach|leads?|open|dm|message|reach|mail|cache|wallet)\b|\bburn(?:ing)? (?:rate|multiple|through)\b|\bcash burn\b"#,
        #"\b(?:back|neck|shoulder|head|eyes?|stomach|chest|knee|foot|hand) (?:to|from|up|end|office|log|and forth|on the|in the|over|deep|for the|burner|out)\b"#,
        #"\b(?:smoke|smoking) (?:tests?|testing|signal|screen|detector|alarm|gun)\b|\bbeta drink\b|\bshots? (?:list|at|on|in)\b"#,
        #"\benergy (?:bill|company|startup|sector|client|drink brand|project|efficien\w*|costs?|consumption|market)\b|\bstress ?test\w*\b"#,
        // "Pine" is also "to drink" in Hinglish: "paani pine ke baad". Only next to another wood, or in front of what is made of it, is it a tree.
        #"\bpine (?:furniture|wood|timber|lumber|trees?|forests?|cones?|needles?|boards?|planks?|shel(?:f|ves)|bookshel(?:f|ves)|tables?|desks?|chairs?|cabinets?|doors?|floor(?:s|ing|boards?)?|cupboards?|wardrobes?|panel(?:s|ling|ing)?)\b"#,
        #"\b"# + woods + #" (?:and|or|vs|versus|with|to|than|over) pine\b(?! (?:ke|ka|ki|ko|se|mein|me|wal\w+|hai|gaya|laga|chal\w*))|\bpine (?:and|or|vs|versus|with|to|than|over) "# + woods + #"\b"#,
        // Hinglish: eating money or patience, food as an order or a bill, somebody else pleased
        #"\b(?:dimaa?g|paisa|paise|time|budget|battery|ram|memory|dhokha|gaali|commission|margin|data|storage|bheja|sir|sar|chakkar) (?:bahut |kaafi |bhi |mat |hi |sara |saara |poora )*(?:kha\w*|pi)\b"#,
        #"\b(?:khana|khaana|khane|lunch|dinner|nashta|chai|coffee) (?:\w+ ){0,2}?(?:order\w*|bhej\w*|mang\w*|ka (?:bill|kharcha|order|vendor|bandobast|budget|payment)|ke (?:paise|bill|liye (?:table|book\w*|venue))|pe (?:mil\w*|bula\w*|meeting|discuss\w*|baat)|par (?:mil\w*|bula\w*|meeting|discuss\w*|baat))\b"#,
        #"\b(?:client|investors?|team|customers?|boss|sab|log|vendor|landlord|[a-z]+ ji) (?:\w+ ){0,2}?(?:khush|naraz|gussa|pareshan)\b"#,
        #"\bghis[ia] ?-?pit[ia]\b"#,
        #"\bchakkar (?:laga\w*|kaat\w*|mein|me|hai kya|kya)\b|\b(?:bank|office|court|passport|gst|visa) (?:ke|ka) chakkar\b|\bsone (?:ka|ki|ke) (?:bhaa?v|rate|daam|price|ring|chain)\b"#,
    ].map(rx)

    private static let woods = #"(?:oak|teak|mahogany|birch|cedar|beech|maple|rosewood|sheesham|plywood|mdf)"#
    private static let few = #"(?:\w+ ){0,3}?"#
    private static let amount = #"(?:\d+(?:[.,]\d+)?|half|one|two|three|four|five|six|seven|eight|nine|ten|twelve|fifteen|twenty|thirty|forty|sixty|a couple(?: of)?|few|several|many|ek|do|teen|char|chaar|paanch|panch|chhe|saat|aath|das|aadha|dedh|dhai)"#
    private static let foods = #"(?:junk(?: food)?|pizzas?|burgers?|biryani|fries|chips|sweets?|mithai|desserts?|ice ?creams?|chocolates?|cakes?|cookies|samosas?|pakod\w*|maggi|noodles|pasta|rotis?|parathas?|dosas?|idlis?|poha|upma|dal|daal|rice|chawal|paneer|chicken|mutton|fish|eggs?|ande|anda|omelette|salads?|fruits?|bananas?|apples?|nuts|almonds|oats|biscuits?|namkeen|bhujia|farsan|cereal|toast|sandwich(?:es)?|soup|curry|curd|dahi|protein(?: shake)?|shakes?|smoothies?|sugar|vada ?pav|pav bhaji|momos?|rolls?|leftovers|carbs|fried (?:food|stuff)|oily food|street food|outside food|bahar ka khana)"#
    private static let drinks = #"(?:beers?|wines?|whisk(?:e?y|ies)|vodka|rum|gin|tequila|cocktails?|pegs?|pints?|shots?|alcohol|booze|liquor|daa?ru|sharab|coffees?|espressos?|lattes?|cappuccinos?|teas?|chai|chais|cokes?|cola|sodas?|soft drinks?|energy drinks?|red bulls?|juices?|cold drinks?|water|paani|pani|lassi|caffeine)"#
    private static let moods = #"(?:low|down|sad|anxious|stressed(?: out)?|irritable|irritated|calm|happy|great|good|better|worse|okay|ok|fine|tired|exhausted|drained|energetic|energised|energized|restless|upset|angry|worried|nervous|sleepy|drowsy|groggy|sluggish|lethargic|foggy|heavy|bloated|full|hungry|thirsty|dehydrated|weak|dizzy|sore|stiff|achy|sick|unwell|ill|wiped(?: out)?|worn out|knackered|burnt out|burned out|overwhelmed|lonely|empty|numb|moody|cranky|grumpy|jittery|wired|feverish|awful|terrible|horrible|rough|like (?:crap|shit)|off|fresh|refreshed|rested|unfit|fit|out of breath|breathless|miserable|hopeless|demotivated|depressed|panicky|on edge|tense)"#
    private static let adverbs = #"(?:so |very |really |too |a bit |a little |kind of |kinda |pretty |quite |super |totally |completely |extremely |just |still |all |always |constantly |slightly |much |absolutely |weirdly |oddly |bilkul |bahut |thoda |kaafi )*"#
    private static let parts = #"(?:head|back|lower back|neck|shoulders?|knees?|legs?|arms?|feet|foot|ankles?|heels?|calf|calves|thighs?|hips?|hamstrings?|wrists?|elbows?|hands?|fingers?|chest|stomach|tummy|belly|gut|throat|nose|eyes?|ears?|jaw|gums?|tooth|teeth|skin|scalp|muscles|body|joints|spine|lips|tongue|heart)"#
    private static let hindiParts = #"(?:sir|sar|peeth|pith|kamar|gardan|kandh\w*|ghutn\w*|pair|pairon|taan?g\w*|haath|pet|gala|gale|aankh\w*|ankh\w*|kaan|daant|daa?nton|seena|seene|chhaati|badan|body|naak|skin|baal|jodo\w*|ed[iy]\w*)"#

    /// Everything here is about a body, a meal, a drink, sleep, exercise or a mood.
    static let cues: [NSRegularExpression] = ([
        // running, walking and the like, only where a person does it for its own sake
        #"\b(?:go|goes|going|went|gone|been|back|out|come|came|head(?:ed|ing)?|did|do|done|had|skipped|skip|skipping|missed|miss|finished|managed|tried|squeezed in|got in|fit in|for|on|no|a|an|my|the|morning|evening|night|quick|short|long|slow|easy) (?:for |on |in )?(?:a |an |my |the |another |his |her )?(?:\w+ ){0,2}?(?:run|jog|walk|swim|hike|trek|bike ride|cycle ride|cycling|jogging|running|swimming|hiking)\b(?! (?:the|a|an|our|my|this|that|through|out|by|into|it|on|to|rate|book|club|script|time error|tests?|migrations?|numbers|payroll|ads|me|him|her|them|us|away|costs?)\b)"#,
        #"\b(?:ran|run|running|jog(?:ged|ging)?|walk(?:ed|ing)?|swam|swim|swimming|cycl(?:ed|ing)|biked|biking|hiked|hiking|trekked|sprinted|rowed|skated) (?:about |around |nearly |almost |over |only |just |like |barely |maybe |a |an |for |another )*"# + amount + #"(?: |-)?(?:k|kms?|kilomet\w*|miles?|m|met\w+|steps|laps|minutes?|mins?|hours?|hrs?|rounds)\b"#,
        #"\b(?:ran|run|running) (?:a |an |my |the |another |half |full )+(?:\w+ )?(?:marathon|mile|10k|5k|half)\b|\b\d+(?:\.\d+)? ?k (?:run|jog|walk|today|this morning|yesterday|in \d+|done|ki|kar|kiya|daud\w*)\b|\b(?:a|my|the|did|ran|walked|another|first|easy|morning) (?:\w+ )?\d+ ?k\b(?! (?:users?|rupees|dollars|inr|usd|mrr|arr|leads?|rows|signups?|views|deal|deposit|budget|contract|invoice|customers?|tokens?|per|a month|in|from|for))"#,
        #"(?:^|\bi |\bi just |\bi also |\bwe )(?:just |also |finally |even |then |actually )*(?:ran|jogged|walked|swam|cycled|biked|hiked|sprinted)(?: (?:in|around|along|to|home|outside|outdoors|barefoot|a lot|alone|daily|twice|less|more|today|yesterday|tonight|this|last|before|after|early|every|instead|slowly|uphill|on (?:the )?(?:treadmill|beach|track|terrace))\b|$)"#,
        #"\b(?:didn'?t|did not|don'?t|haven'?t|have not|couldn'?t|never|not|no|zero|skipp\w+|miss(?:ed|ing)|stopped|quit|started|resumed|hate|love|loved|enjoyed|tired from|sore from) (?:\w+ ){0,3}?(?:run|ran|running|jog\w*|walk|walking|swim|swam|swimming|cycl\w+|exercis\w*|train(?:ing)?|stretch\w*|lift\w*|sweat\w*)\b(?! (?:the|a |an |our|this|that|through|out of|ads?|tests?|payroll|on|data|sessions?|scripts?|numbers|me|him|them|video|material|module|budget))"#,
        #"\b(?:gyms?|gymming|workouts?|work(?:ed|ing)? out(?= ?(?:$|[,.!]|today|yesterday|this|at|for|in the|twice|again|hard|every|since|after|before|with|\d))|exercis(?:e|ed|es|ing)|yoga|asanas?|surya ?namaskars?|pranayam\w*|meditat\w+|pilates|zumba|crossfit|cardio|treadmill|elliptical|jumping jacks|skipping rope|squats?|push[- ]?ups?|pull[- ]?ups|pull[- ]?up(?! (?:the|my|our|your|a|an|his|her|their|that|this|last)\b)|sit[- ]?ups?|burpees|planks?(?! of)|deadlifts?|bench press|dumbbells?|barbell|leg day|chest day|rest day|arm day|weight training|strength training|lift(?:ed|ing)? weights|personal trainer|physically active|sedentary)\b"#,
        #"\b(?:play(?:ed|ing)?|khel\w*|match|game of|skipped|session of|hour of|hours of|minutes of) (?:\w+ ){0,2}?(?:badminton|tennis|table tennis|football|cricket|squash|basketball|volleyball|pickleball|padel|hockey|kabaddi)\b|\b(?:badminton|tennis|football|cricket|squash|basketball|volleyball|pickleball|padel) (?:\w+ ){0,2}?(?:khel\w*|today|yesterday|this morning|session|for \w+ (?:minutes|hours?))\b"#,
        #"\b(?:\d[\d,.]*k?|thousand|hazaa?r|zero|only|enough|my|daily|barely|hit|few|counted|step count|no) (?:\w+ )?steps\b|\bstep count\b|\bmy steps\b|\b(?:took|climbed) (?:the )?stairs\b|\bstairs instead\b"#,
        #"\bmyself (?:around|out of bed|to the (?:gym|park|pool)|off the (?:bed|couch|sofa)|up the stairs)\b|\b(?:cycled|walked|ran|jogged|swam|biked|hiked) (?:all|halfway|there|up|down|till|until|and back)\b|\b(?:laps?|rounds?|loops?) (?:of|around|round|in) (?:the )?(?:park|lake|block|track|pool|ground|garden|colony|society|building)\b|\b(?:around|round) the (?:park|lake|block|track|colony)\b"#,
        #"\b(?:made it|make it|went|got|been|get|go|going|hit) (?:back )?to (?:the |my )?(?:pool|gym|court|park|track|studio|box)\b|\bhit the (?:gym|pool|weights|treadmill|track)\b"#,
        // eating
        #"\b(?:stomach|tummy|belly) (?:since|all day|growling|empty|full)\b|\bempty stomach\b|\b(?:in|into) my (?:stomach|system|body)\b|\bthoo?s(?!e\b)\w*\b|\b(?:a|one) (?:bite|morsel) (?:to eat|since|all day|today)\b|\bnothing but (?:\w+ ){0,2}?(?:coffee|tea|chai|biscuits?|water)\b|\b(?:booze|beers?|whiske?y|vodka|daa?ru|sharab|old monk|maggi|biryani|pizzas?|burgers?|samosas?|momos?|pani ?puri|golgapp\w*|gulab ?jamuns?|jalebis?)\b"#,
        #"\b(?:smashed|demolished|polished off|inhaled|scarfed|wolfed|gobbled|hogged|living on|lived on|surviv\w+ on|running on|whole|entire|packet of|box of|tub of|bar of|bucket of) (?:\w+ ){0,4}?"# + foods + #"\b|\b(?:biscuits?|"# + foods + #") (?:ka|ke|ki) (?:\w+ )?(?:packet|plate|dabba|box)\b|\b(?:living|lived|surviv\w+|running) on (?:\w+ ){0,2}?"# + drinks + #"\b"#,
        #"\b(?:jeans|pants|trousers|shirts?|belt|kurta|clothes|kapde) (?:\w+'?\w* ){0,5}?(?:button|tight|fit|loose|zip|close)\b"#,
        #"\b(?:ate|eaten|eating|eat|overate|overeat\w*|binged?|binge-?eat\w*|snack(?:ed|ing)|munch\w*|devoured|gorged|nibbled|pigged out|stuffed myself|stuffed my face|cheat (?:day|meal)|ordered in|fasting|fasted|intermittent fast\w*|on a fast|starv\w+|famished|hungry|hunger|appetite|cravings?|craving|calories|calorie|carbs|macros|diet(?:ing)?|keto|vegan(?= (?:day|week|for))|portion size)\b"#,
        #"\b(?:had|have|having|got|grabbed|finished|cooked|made|skipp\w+|miss(?:ed|ing)?|forgot|forgotten|no|without|late|light|heavy|big|huge|small|proper|healthy|unhealthy|good|bad|early|only|just|another|second|for|my|a) (?:\w+ ){0,3}?(?:breakfast|lunch|dinner|brunch|supper|meals?|snacks?)\b(?! (?:box|menu|plan(?:ning)? (?:for|with)))"#,
        #"\b(?:breakfast|lunch|dinner|brunch|supper|snacks?) (?:was|were|is|at (?:\w+ ){0,2}?(?:am|pm|night|midnight|desk|\d)|today was|again|late|early|skipped|missed|only|nahi|skip|miss|kar\w*|kiya|ki|mein|me)\b|\b(?:for|of) (?:breakfast|lunch|dinner|brunch|supper)\b"#,
        #"\b(?:had|have|having|ate|eaten|eating|finished|grabbed|ordered|too much|too many|lots of|so much|bowl of|plate of|slices? of|piece of|pieces of|some|no|only|just|cut(?:ting)?(?: down)?(?: on)?|avoid\w*|gave up|quit|stopped|less|more|another|"# + amount + #") (?:\w+ ){0,3}?"# + foods + #"\b(?! (?:order|startup|brand|client|shop|delivery|code|of (?:the|paper|film)|out|back|over|up))"#,
        // drinking and smoking
        #"\b(?:had|have|having|drank|drunk|drink|drinking|downed|finished|grabbed|too much|too many|lots of|so much|enough|glass(?:es)? of|bottles? of|cups? of|lit(?:er|re)s? of|mugs? of|round of|rounds of|only|just|no|zero|without|more|less|another|skipp\w+|cut(?:ting)?(?: down)?(?: on)?|gave up|quit|stopped|on my|my|"# + amount + #") (?:\w+ ){0,2}?"# + drinks + #"\b(?! (?:bill|tank|can|bottle order|shop|machine|supplier|vendor|leak\w*|pump|purifier|the plants|connection|chat|meeting|gun|at the title))"#,
        #"\b(?:drank|got drunk|was drunk|tipsy|hung ?over|hangover|binge drinking|didn'?t drink|did not drink|not drinking|stopped drinking|quit drinking|drinking (?:last|too|again|a lot|less|more|every|since)|drinks (?:last night|too many)|hydrat\w+|dehydrat\w+|sober|alcohol(?:ic)?)\b"#,
        #"\b(?:smok(?:ed|ing)|(?:a|one|two|three|another|my|quick|to|of|few|more|didn'?t|not|no|can'?t|never|last) smokes?|cigarettes?|cigs?|ciggies|cigars?|sutt[ae]|beedis?|bidis?|hookah|sheesha|vap(?:e|ed|es|ing)|nicotine|tobacco|weed|joints?(?= (?:last|again|today|yesterday|with)))\b"#,
        // sleep
        #"\b(?:sleep(?:ing|s|y|less|lessness)?|slept|asleep|overslept|naps?|napped|napping|dozed|dozing|snooz(?:ed|ing) (?:off|all)|insomnia|nightmares?|jet ?lag(?:ged)?|all-?nighter|tossed and turned|tossing and turning|night'?s rest|shut[- ]?eye|star(?:ed|ing) at the ceiling|wide awake|siesta|melatonin|bedtime|power nap|crashed (?:at|early|on the|by|around|for)|dead tired)\b"#,
        #"\b(?:woke|wake|waking|woken) up\b(?! (?:call|word|the (?:server|laptop|mac|app|thread|screen)))|\b(?:i |i'?ve |just |kept |been )(?:woke|awake|waking)\b|\bwoke (?:at|with|early|late|twice|feeling)\b|\bawake (?:till|until|all|since|at|for|most|half)\b|\b(?:up|stayed up|staying up) (?:till|until|all night|late|half the night|the whole night|since (?:\d|four|five|three))\b|\b(?:went|go|going|got|in|out of|to) (?:to )?bed\b|\bno rest\b|\b(?:need|needed|got|get|enough|some|proper|much|any) rest\b(?! (?:of|api))"#,
        // mood and tiredness
        #"\b(?:feel|feels|feeling|felt|am|i'?m|im|was|been|being|got|getting|woke up|mood (?:is|was|has been|today)|body (?:is|was|feels)) "# + adverbs + moods + #"\b(?! (?:with|about|to|for|that|on|track|the|side|from the (?:list|project))\b)"#,
        #"\b(?:i feel|i felt|i'?m feeling|feeling|felt) (?:\w+ ){0,2}?(?:today|tonight|this morning|since|lately|all day|again|after)\b"#,
        #"\b(?:my|good|bad|foul|low|terrible|great|awful) mood\b|\bmood (?:swings?|is|was|today|off|kharab|theek|accha|low|down)\b|\b(?:cried|crying|sobb\w+|tears|teary|panic\w*|anxiety|anxious|stress(?:ed|ful|ing)?(?! test)|burn(?:ed|t)? ?out|burnout|overwhelm\w+|exhaust(?:ed|ing|ion)|fatigued?|drained|worn out|wiped out|lonely|loneliness|homesick|demotivated|no energy|low energy|zero energy|energy (?:is|was|levels?|crash\w*|low|down|dipped)|brain fog|foggy|sluggish|letharg\w+|irritab\w+|mental(?:ly)? (?:health|tired|drained|exhausted)|tired|sleepy|drowsy|groggy|restless(?:ness)?|snapped at)\b"#,
        // the body
        #"\b(?:my|the|his|her|both|left|right|lower|upper|a|an) (?:\w+ )?"# + parts + #" (?:\w+ ){0,3}?(?:hurt\w*|ach\w+|pain\w*|sore|stiff|tight|swollen|burn(?:s|ing|t)|itch\w*|numb|cramp\w*|throbb\w+|kill\w*|heavy|dry|irritated|red|bleed\w*|twitch\w*|locked|jammed|pounding|racing|upset|acting up|bothering|gave out|injured|strained|pulled|weird|off|scratchy|feel\w*)\b"#,
        #"\b(?:eyes|throat|nose|legs|muscles|knees|shoulders|gums|ears) (?:is|are|was|were|feels?|felt|keeps?|kept|still|have been|has been) (?:\w+ ){0,2}?(?:burn\w*|dry|sore|red|heavy|tired|itch\w*|stiff|tight|scratchy|runny|blocked|hurt\w*|ach\w+|swollen|jelly|dead|gone|watering|killing)\b"#,
        #"\b(?:hurt|pulled|twisted|sprained|strained|tweaked|injured|cut|burnt|burned|bruised|broke|stretched|bumped|banged|rubbed) my\b|\b(?:sore|stiff|tight|achy|dry|itchy|bloodshot|blurry|swollen|watery) (?:\w+ )?"# + parts + #"\b|\b(?:pain|ache|soreness|stiffness|cramps?|catch|burning|tightness) in\b"#,
        #"\bthrobb\w+\b|\bdima+g (?:\w+ ){0,3}?(?:fried|garam|kharab|band|thak\w*|bhaa?ri|phat\w*|sunn)\b|\b(?:didn'?t|never|not|haven'?t) light(?:ed)? up\b|\b(?:without|not|no|stopped|quit) lighting up\b|\bphat\w* (?:padi|pada|rahi|gayi)\b|\bgudgud\w*|\bmarod\w*|\blit (?:up )?(?:one|a couple|two)\b|\b(?:arms|legs|knees|back|body) (?:gave|give|giving) (?:up|out|way)\b|\bach(?:e|es|y|ing)\b|\b(?:shaking|trembling|shaky|butterflies|jitters|jittery|palms|heart (?:was |is )?(?:racing|pounding))\b(?! (?:hands|things|up the))|\bnerves\b"#,
        #"\b(?:head|back|stomach|tummy|tooth|ear|neck|muscle|body|leg|heart) ?-?(?:ache|pain|cramp|burn)s?\b|\bpain(?:ful|s)?\b(?! points?)|\b(?:upset|bad|queasy) stomach\b|\bacidity\b|\bacid reflux\b|\breflux\b|\bindigest\w*|\bbloat\w*|\bgassy\b|\bpuk\w+|\bthrew up\b|\bthrow(?:ing)? up\b(?! (?:an?|the|errors?|exceptions?|some))|\bloose motions?\b|\bfood poisoning\b|\bstomach bug\b|\bnauseous\b|\bqueasy\b|\bsniffl\w+|\bsnee?z\w*|\bstuffy\b|\bblocked nose\b|\brunny\b|\bunder the weather\b|\bcoming down with\b|\b(?:fell|falling|fallen|been|feel\w*|felt|was|i'?m|got|am) sick\b|\b(?:got|have|having|caught|catching|a bad|this|bad|slight|mild) (?:a )?cold\b(?! (?:call|email|start|lead|outreach|storage|open|drink))|\bsweat(?:ed|ing|y)\b(?! equity)|\bout of breath\b|\bshivering\b|\bacne\b|\bpimples?\b|\bhair ?(?:fall|loss)\b|\bdandruff\b|\bblisters?\b|\bsunburn\w*|\bposture\b|\beye strain\b|\bstrained eyes\b"#,
        #"\b(?:lost|lose|losing|gained?|gaining|put on|dropped|down|up|shed|checked my|my) (?:\w+ ){0,3}?(?:weight|kgs?|kilos?|pounds|lbs|inches|belly fat|waist)\b(?! (?:of|parcel|order))|\bweigh(?:ed|ing)? (?:myself|in at|more|less|around)\b|\bi weigh\b|\b(?:my|on the) (?:weighing )?scales?\b(?= (?:says?|said|shows?|showed|today|this morning))|\b(?:belly|body) fat\b|\boverweight\b|\bobese\b|\bout of shape\b|\bin shape\b|\bpants (?:are|feel) tight\b|\bunhealthy\b|\bhealthy\b|\bmy health\b|\bmy body\b|\bmy fitness\b"#,
        // Hinglish: movement
        #"\b(?:daud(?:a|i|e|ne|na|kar|ke|ta|ti|unga|ungi|ega|liya|lagay\w*|laga\w*)?|dauda(?:i)?|dau[dr]\w*|bhaa?gne (?:gaya|gayi|nahi|ja\w*)|tehal\w*|tahal\w*|kasrat|vyayam|varjish|dand baithak|walk (?:\w+ ){0,2}?(?:pe|par|ki|ke|kar\w*|kiya|kari|nahi|ho|chhoot\w*|mein|me|li|gaya)|(?:run|running|jogging|jog|cycling|swimming|yoga|gym|exercise|workout|stretching) (?:\w+ ){0,2}?(?:pe|par|ki|kar\w*|kiya|kari|nahi|ho|ja\w*|ga\w+|chhoot\w*|chhod\w*|skip|miss|laga\w*)|cycle chala\w*|seedhi\w* (?:chadh\w*|se)|(?:paidal) (?:\w+ )?(?:chal\w*|ga\w+|aa\w*)|kadam (?:chal\w*|poore|pure|hue|ho)|(?:hazaa?r|\d+) kadam|skipping (?:ki|kar\w*|kari)|pasina|paseena)\b"#,
        // Hinglish: food, drink, smoke
        #"\b(?:kha(?:ya|yi|ye|aya|aye|ayi|liya|li|kar|ke|na|ne|ta|te|ti|unga|ungi|lete|leta|leti)|khaa(?:ya|yi|ye|na|ne|ke)|kha (?:li\w*|ga\w+|rah\w+|ke|kar|nahi|paa?y\w*|raha)|bhook\w*|bhukh\w*|bhuk[ah]*|pet bhar\w*|na(?:a)?shta|upvaas|upwas|vrat|roza|(?:lunch|dinner|breakfast|khana|khaana|khane) (?:\w+ ){0,2}?(?:nahi|skip\w*|miss\w*|kiya|kar\w*|late|chhod\w*|chhoot\w*|bhool\w*|zyada|kam|heavy|halka)|(?:zyada|kam|bahar ka|tala hua|meetha|mitha|junk|teekha|oily) (?:\w+ ){0,1}?(?:kha\w*|khaana|khana|food))\b"#,
        #"\b(?:pi(?:ya|yi|ye|ta|ti|te|na|ne|unga|ungi)|pee(?:ya|yi|na|ne|ta|ti|li\w*)|(?:pi|pee) (?:li\w*|ga\w+|rah\w+|ke|kar|nahi|paa?y\w*|raha))\b|\b"# + drinks + #" (?:\w+ ){0,3}?(?:pi\w{0,3}|pee\w*|kam|zyada|ho ga\w+|chhod\w*|band)\b|\b(?:cigarette|cigrette|sutta|sutte|smoke) (?:\w+ ){0,2}?(?:pi\w*|pee\w*|kar\w*|kiya|chhod\w*|maar\w*|phoonk\w*|nahi|band)\b"#,
        // Hinglish: sleep
        #"\b(?:nee+nd\w*|ni+nd|so(?:ya|yi|ye|ne|na|unga|ungi|ta|ti|te)|so (?:ga\w+|rah\w+|paa?y\w*|nahi|liya|li)|jhapk\w*|aankh (?:\w+ ){0,2}?(?:khul\w*|lag\w*)|jaag\w*|jag(?:a|i|e|ta|ti|te|na|ne|kar|ke)|uth(?:a|i|e|ne|na|kar|ke|te|ta|ti) (?=(?:\w+ ){0,3}?(?:subah|late|jaldi|baje|nahi|dard|raat|alarm|hoon|hu|hun))|(?:subah|late|jaldi|baje|der se) (?:\w+ ){0,2}?uth(?:a|i|e|ne|na|kar|ke|te|ta|ti)?|karwat\w*|raat bhar|aaraa?m (?:\w+ ){0,2}?(?:kar\w*|kiya|nahi|chahiye|mil\w*))\b"#,
        // Hinglish: mood and body
        #"\b(?:thak(?:a|i|e|aan|an|aavat|awat|aawat|ke|kar)|thak (?:ga\w+|chuk\w*|jaa?t\w*|rah\w+)|thaka(?:a)?n|udaa?s\w*|dukhi|chidchid\w*|chid ?chid\w*|ghabra\w*|bechain\w*|be?cha?ini|akela\w*|tanaav|tanav|depress\w*|tension (?:\w+ ){0,2}?(?:hai|ho|mein|me|se|rah\w*)|(?:mera|mere|mujhe|bahut|itna) (?:\w+ ){0,3}?(?:gussa|pareshan|bura lag\w*|rona)|ro(?:ya|yi|na aa\w*|ne laga\w*)|mood (?:\w+ ){0,2}?(?:kharab|accha|acha|achha|off|theek|thik|bekaar|bekar|fresh)|(?:mann|man|dil) (?:\w+ ){0,2}?(?:nahi lag\w*|udaas|bhaari|bhari|khush|halka|ghabra\w*|uda\w*)|sust\w*|kamzor\w*|energy (?:\w+ ){0,2}?(?:nahi|kam|khatam|low|zero))\b"#,
        #"\b"# + hindiParts + #" (?:\w+ ){0,3}?(?:dard|dukh\w*|dukh|bhaa?ri|akad\w*|sooj\w*|suj\w*|phat\w*|jal\w*|ghoom\w*|chakra\w*|kharab\w*|kharaab|phool\w*|sookh\w*|sukh\w*|baith (?:ga\w+)|bah\w*|beh\w*|band|lal|laal|saaf nahi|tight|jhad\w*|gir rah\w+|kaanp\w*|sunn|moch|chot|pain|hurt)\b"#,
        #"\b(?:dard|tab(?:i|ee)ya+t|tabiyet|tabyat|tabiat|sehat|bukha+r|zuk[ah]+m|jukh?a+m|khaa?nsi|sardi (?:ho|lag|hai|zukam|jukam)\w*|ulti\w*|chakkar (?:aa\w*|as|ho)|ulta (?:lag|ho) rah\w+|gas (?:ho|ban|bhar)\w*|badhazmi|apach|dast|kabz|moch|chot|chhale|saans (?:\w+ ){0,2}?(?:phool\w*|nahi|lene|chadh\w*)|(?:wajan|vajan|wazan|vazan|weight) (?:\w+ ){0,3}?(?:badh\w*|kam|ghat\w*|zyada|kg|kilo|check|liya|nap\w*)|(?:kilo|kg) (?:\w+ ){0,2}?(?:badh\w*|kam (?:ho|hu)\w*|ghat\w*)|mota (?:ho|lag)\w*|motapa|pet nikal\w*|bimaa?r\w*|beemaa?r\w*)\b"#,
        #"[\u0900-\u097F]*(?:नींद|दर्द|थक|भूख|खाया|खाना|पिया|दौड़|दौड|व्यायाम|कसरत|जिम|तबीयत|तबियत|सोया|सिरदर्द|उदास|वजन|वज़न)[\u0900-\u097F]*"#,
    ] as [String]).map(rx)

    static func plain(_ t: String) -> String {
        otherSense.reduce(t) { s, r in r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: " § ") }
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }
    private static func cue(_ t: String) -> Bool { let p = plain(t); return cues.contains { has($0, p) } }

    public static func isUnclear(_ raw: String) -> Bool {
        guard raw.count <= maxChars else { return true }
        // The whole sentence, not a clause of it: "what do I do" behind anything else stays unclear.
        if has(planning, raw.replacingOccurrences(of: "\u{2019}", with: "'").trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))) { return false }
        return pieces(FigureOfSpeech.plain(raw)).contains { p in
            let t = strip(CueText.normalise(p.text))
            return t.split(separator: " ").count >= 3 && has(self_, t) && (has(body, t) || !has(work, t) && !has(daily, t) && !has(eatery, t) && !has(ledger, t)) && !has(order, t) && !has(order, timeFirst.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")) && !has(orderHindi, t) && !t.contains("?") && !has(asksHindi, t)
        }
    }
    /// The day's own questions, whole: "I've only got two hours today, what do I actually do" and "give me a quick rundown before I get into it".
    /// Closed lists only: "a few hours left" and "before I ..." are also what somebody says who means to die.
    private static let planning = rx(#"^(?:so |and |ok(?:ay)? )*what(?: else)? (?:does|do) (?:that|this|it) leave (?:me|us)?(?: with)?(?: for)?(?: (?:today|tomorrow|tonight|this (?:week|afternoon|evening)|the (?:day|week|rest of the (?:day|week))))$|^(?:so |ok(?:ay)? |well )*(?:i've|i have|i)(?: only| just)?(?: got)? (?:about |only |just )?(?:an?|one|two|three|four|five|six|\d+|half an?|a couple of|a few) (?:free )?(?:hours?|minutes?|mins?)(?: and a half)? (?:today|free|this (?:morning|afternoon|evening)|before (?:the|my) (?:next )?(?:call|meeting|demo|flight|lunch|standup))[, ]+(?:so )?what (?:do|should|can) i (?:actually |really )?(?:do|tackle|work on|focus on|start with|get done)(?: first)?$|^(?:hey |ok(?:ay)? |please )*(?:give me|get me|i(?:'d like| need| want)) (?:a|the|my) (?:quick |short |brief |fast )?(?:rundown|overview|summary|briefing|run-?through|recap)(?: of (?:the|my) (?:day|week))?(?: before i (?:get into it|dive in|start(?: (?:work|the day|my day))?|get (?:started|going)))?$"#)
    /// Parts of the body and what they do, English and Hindi. "Hand", "head", "back", "heart" and "eye" are said of too much else.
    private static let body = rx(#"\b(?:stomach|tummy|belly|insides|guts|throat|voice (?:is|was|has)|eyelids?|eyes (?:are|were|feel|keep|won't)|forehead|jaw|gums?|tooth|teeth|tongue|neck|shoulders?|elbows?|wrists?|knuckles|fingers|ribs?|chest|lungs?|spine|waist|waistline|hips?|thighs?|legs|knees?|calves|shins?|ankles?|heels?|toes|skin|scalp|muscles?|joints|bones|pulse|breath|appetite|kamar|pet (?:mein|me|dard|kharab)|pait|gala|galaa|gardan|kandh[ae]|ghutn[aeo]n?|taan?g(?:e|en|ein|on)?|pair(?:on)?(?: mein| me)?|haath pair|pinda?li\w*|daa?nt\w*|aankh(?:en|ein|on)|saa?ns|sir (?:mein|me|dard|bhaari|ghoom\w*)|chh?aati|seene|badan|awaa?z baith\w*|neend|bhook\w*|thak\w*)\b"#)
    /// Family errands, travel, the house, hobbies, opinions: plainly something else, so nothing is unclear about them.
    private static let daily = rx(#"\b(?:(?<=^i )jumped the gun$|(?<=^i |^wait i )(?:misread|mistyped|misspoke|misheard)(?:$| the (?:amount|price|bill|number|date|time)\b)|(?:hit|charged to|charged|on) my (?:credit |debit |bank )?card|get back (?:to \w+ )?on the cap table|(?<=^)filling in a form$|(?<=^)i'm filling in a form$|(?<=^)(?!she|he)[a-z]+(?:'s| is) waiting (?:on|for) (?:the |some |my )?(?:feedback|quote|invoice|sign-?off|numbers|draft)(?: from me)?$|(?<=^)the name(?:'s| has| is)? (?:gone |just )?(?:clean |slipped )?(?:out of )?my (?:head|mind)$|(?<=^i'm )introducing (?:them|him|her|you) (?:in|by|over|on) (?:an? )?(?:e-?mail|mail|call)$|(?<=^)they(?:'ve| have)? (?:just )?cancel?led on (?:me|us)$|(?<=^)the (?:thing|one|task) (?:that )?i keep (?:dodging|pushing back|putting off|postponing)$|(?<=^)didn't i (?:write|note|jot|save)(?! (?:that )?(?:i|he|she)\b)|(?<=^)don'?t ask how i know$|mix(?:ing|ed)? (?:them|it|those|the two) up|owe \w+ (?:a |an )?(?:reply|call|answer|e-?mail|response)|calling me (?:in \w+ minutes?|back)|if i (?:take|took) (?:\w+day|tomorrow) off|fall through the cracks|films?|movies?|shows?|series|songs?|music|guitar|ukulele|piano|chess|games?|novels?|art|class|trains?|cars?|bikes?|scooter|cabs?|taxi|airport|trip|travel\w*|visit\w*|holiday|weekend|weather|rain\w*|baarish|landlord|plumber|electrician|carpenter|router|wifi|house|flat|ghar|kitchen|furniture|garden|property|tax|insurance|passport|licen[cs]e|school|cousin|niece|nephew|uncle|aunt|shaadi|birthday|gift|logo|brand|colou?rs?|decided|decide|bought|sold|bech\w*|kharid\w*|repaired|replaced|delivered|parcel|shopping|market|language|spanish|hindi|payroll|printer|phone|laptop|keyboard|charger|electricity|bills?|metrics|oven|stove|window seat|my list|your memory|board update|umbrella|passwords?|folders?|files?|parking|traffic|bus|metro|bags?|keys|wallet|glasses case|books?|podcasts?|cricket|football|match|tournament|violin|drums|paint\w*|photos?|camera|cables?|headphones|tv|screen|monitor|software|subscription|email address|conference|event|party|wedding|neighbou?rs?|boss|manager|intern|colleagues?|roommate|landlady|driver|shop|store|mall|hotel|train station|queue|delivery|courier|fridge|washing machine|lottery|dog|cat|plants?|farmhouse|village|gaa?nv|bachpan|childhood|handwriting|accent|jokes?|stor(?:y|ies)|numbers|spreadsheet|kapde|kitaab\w*|gaa?di|dukaan|padosi)\b|\bi (?:keep|kept|am|was|have been) (?:meaning|planning|trying|hoping|supposed|going|about|thinking|dreading|considering) (?:to|of|about)\b|\bi'(?:m|ve been) (?:meaning|planning|trying|hoping|supposed|going|about|thinking|considering) (?:to|of|about)\b|^(?:i|we) (?:think|believe|guess|suggest|prefer|agree|disagree)\b"#)
    private static let self_ = rx(#"\b(?:i|i'm|i've|im|my|(?<!^\w{3} )(?<!^\w{4} )(?<!^\w{5} )me|myself|maine|main|mera|meri|mere|mujhe|mujhse)\b"#)

    // MARK: whose, and is it told or asked for?

    /// Time words and small talk in front of what is said.
    private static let lead = rx(#"^(?:(?:hey|hi|ok|okay|so|well|jarvis|also|and|then|plus|but|btw|by the way|actually|honestly|yeah|yes|no|oh|ugh|damn|please|just|yaar|arre|arey|haan|bhai|sun|suno|note(?: down)?(?: that)?|log(?: that| kar do| karo| karna)?|today|yesterday|tonight|last night|this (?:morning|afternoon|evening|week)|in the (?:morning|evening|afternoon)|(?:on |last )?(?:mon|tues|wednes|thurs|fri|satur|sun)day(?: (?:morning|night|evening))?|lately|again|finally|unfortunately|aaj|kal|parso|abhi|phir|fir|subah|dopahar|shaam|sham|raat|raat ko|subah subah|subah ko|shaam ko|§)[,.:]?\s+)+"#)
    /// An order, a plan or a question: Jarvis' own business. No model reads it, but it is nothing to log.
    /// "Friday at 11 am remind me ...", "every weekday at six have me ...": the time stands before the order.
    private static let timeFirst = rx(#"^(?:(?:and|then|also|so|on|at|by|in|every|each|next|this|the|tomorrow|today|tonight|(?:mon|tues|wednes|thurs|fri|satur|sun)day|weekdays?|weekends?|morning|afternoon|evening|night|noon|nightly|daily|weekly|monthly|day|week|month|hours?|minutes?|days|weeks|from|now|after|before|half|quarter|past|to|o'?clock|am|pm|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|\d{1,2}(?::\d\d)?(?:st|nd|rd|th)?(?: ?[ap]m)?|kal|aaj|parso|subah|shaam|raat|dopahar|baje|ko),? )+"#)
    /// A question in Hindi has no mark when it is spoken: "Friday ko kuch hai kya mera".
    private static let asksHindi = rx(#"\b(?:kuch|kaun\w*|kitn\w*|kab) .{0,30}\b(?:kya|hai|hain)\b.{0,8}$|\bi (?:want|need|would like) (?:a |another )?(?:reminder|alarm)\b"#)
    private static let order = rx(#"^(?:hold me to (?:it|that|this)$|be (?:honest|brief|quick|straight|blunt) with me$|have me|get me to|make me|clear|wipe|empty|clean up|drop|log|record|track|rename|cross|tick|pencil|jot|park|save|store|nudge|ping|wake|collect|pick up|submit|file|reopen|repeat|remind|remember|restore|restart|run|compare|list|launch|deploy|merge|keep|decide|log out|assign|flag|pull|export|share|print|add|set|create|make (?:a|me|sure)|book|schedule|call|send|e-?mail|message|text|ping|buy|order|plan|move|push|postpone|delete|remove|cancel|show|read|tell|open|find|search|look|check (?:if|whether|with|the)|give|put|mark|start|stop|turn|help|ask|block|reschedule|draft|write|prepare|pay|renew|update|review|follow up|forget|undo|snooze|what|how|should|did|do|does|is|are|can(?!')|could|would|will|when|why|which|who|where|am i|have i|kya|kab|kaise|kaisa|kitn[aei]|kyu\w*|kaun|kahan|let'?s|don'?t (?:let|forget)|(?:i|we) (?:need|have|want|must|should|ought|plan|will|are going|am going|gotta|would)(?: like)? to|(?:i|we) (?:should|must|will|can|could|'ll)|i'?ll|we'll|i'?m going to|i'?m gonna|need to|have to|gotta|want to|let me)\b"#)
    private static let orderHindi = rx(#"\b(?:yaad (?:dila\w*|kara\w*|rakh\w*)|remind (?:kar\w*)|bata\w*|bhej (?:do|dena|dijiye)|kar (?:do|dena|dijiye)|karwa (?:do|dena)|laga (?:do|dena)|(?:kar|ja|kha|pee|pi|so|le|de|kara)na (?:hai|h|padega|chahiye|tha)|(?:karn|jaan|khaan|peen|son|len|den)[ae] (?:hai|h|padega|chahiye)|chahiye|zaroori|zaruri|karo$|karna$|\w+n[aei] (?:hai|h|hoga|padega)$|jaunga|jaungi|karunga|karungi|khaunga|khaungi)\b"#)
    /// Money, decisions, thanks and people are kept by Jarvis, whatever was on the plate.
    private static let ledger = rx(#"\b(?:picked up|grabbed|got|bought) (?:an?|the|some|two|three|new) (?:[\w-]+ ){1,4}?for (?:rs\.? ?|₹ ?)?\d[\d,]*\d\d\b(?! ?(?:mg|ml|kms?|k?g|minutes?|mins?|hours?|hrs?|days?|nights?|weeks?|months?|times|steps|seconds?)\b)|\b(?:spent|paid|rupees|rupaye|rupay|rs\.?|inr|usd|dollars|kharch\w*|expenses?)\b|₹|\bcosts? (?:me|us) \w+|^(?:the |our )?(?:lunch|dinner|breakfast|coffee|snacks|drinks)\b.{0,40}\b(?:was|were|cost|came to) \d{3,6}$|^(?:lunch|dinner|breakfast|coffee) (?:was|is) (?:good|nice|great|fine|ok|okay|fun)$|^(?:i |we |maine )?(?:just |also )?(?:'?m |am )?(?:spent|paid|pay|appreciat\w*|grateful|thankful|decided|bought|ordered (?:lunch|dinner|food|snacks) for|met|called|emailed|expense|invoice\w*|hired|booked)\b"#)
    private static let ahead = rx(#"\b(?:tomorrow|day after tomorrow|next (?:week|month|\w+day)|from (?:tomorrow|monday)|kal se)\b"#)
    /// Somebody or something else does it.
    private static let others = rx(#"^(?:the|our|this|that|these|those|his|her|their|he|she|they|it|there|a|an|you|your|client|customer|investor|team|everyone|people|users?|someone|somebody|mom|mum|dad|wife|husband|son|daughter|[a-z]+'s)\b"#)
    private static let mine = rx(#"\b(?:i|i'm|i've|im|me|my|myself|we|maine|main|mai|mera|meri|mere|mujhe|mujhse|hum|humne)\b"#)

    /// Told, not asked for, and about the user: this is what Vitalis wants as a proposal.
    static func isOwnStatement(_ raw: String) -> Bool {
        if HealthCue.matches(raw) { return true }           // handed over whatever its form, as before this list existed
        guard raw.count <= maxChars else { return false }
        return CueText.variants(raw).contains { t in
            guard cue(t) else { return false }
            let bare = lead.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
            if t.contains("?") || has(order, bare) || has(orderHindi, bare) || has(ahead, bare) || has(ledger, bare) { return false }
            if has(mine, bare) { return true }
            // Nobody is named: "skipped lunch" is the user, "gym client ka invoice" is work.
            return !has(others, bare) && !(has(work, workedOut.stringByReplacingMatches(in: bare, range: NSRange(bare.startIndex..., in: bare), withTemplate: "§")) && !startsWithCue(bare))
        }
    }
    private static func startsWithCue(_ t: String) -> Bool {
        let p = plain(t)
        return cues.contains { ($0.firstMatch(in: p, range: NSRange(p.startIndex..., in: p))?.range.location ?? .max) == 0 }
    }
    private static func isOrder(_ raw: String) -> Bool {
        let t = CueText.normalise(raw), bare = lead.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        return t.contains("?") || has(order, bare) || has(orderHindi, bare)
    }

    // MARK: clauses

    public struct Split: Equatable, Sendable {
        /// The user's words for Vitalis.
        public let health: String
        /// What Jarvis goes on with. nil: nothing else was said, or it could not be told apart for certain, and then `health` is the whole sentence.
        public let rest: String?
    }

    /// Two woods are one thing: "oak and pine" is not cut, or "pine" would stand alone and read as "to drink".
    private static let cuts = rx(#"(?!\s+and\s+pine\b)(?!(?<=\bpine)\s+and\s+"# + woods + #"\b)(?:"# + #"\s*[,;.!?\n]+(?:\s+|$)(?:(?:and|but|then|also|plus|aur|lekin|par|phir|fir|so)\s+)*|\s+(?:and then|and also|as well as|and|but|then|plus|while|though|although|despite|because|cause|aur phir|aur|lekin|magar|phir|fir|kyunki|kyonki|isliye|&|\+|-|–|—)\s+|\s+(?:after|before)\s+(?!(?:lunch|dinner|breakfast|that|\d))|\s+so\s+(?=(?:please |i |can you )?(?:remind|cancel|move|push|call|book|add|send|reschedul)))"#)
    /// Work, money, people at work. A clause next to a health clause is ordinary only when it has one of these, or is an order.
    private static let work = rx(#"\b(?:decks?|slides?|pitch\w*|presentations?|demos?|investors?|clients?|customers?|vendors?|cod(?:e|ed|ing)|bugs?|prs?|pull requests?|deploy\w*|designs?|designed|meetings?|calls?|called|standups?|stand-?ups?|e-?mail(?:s|ed|ing)?|inbox|invoices?|proposals?|outreach|sales|hiring|interview(?:s|ed|ing)?|candidates?|products?|features?|launch(?:ed|ing)?|website|landing page|docs?|documents?|documentation|writing|wrote|blogs?|articles?|newsletter|marketing|campaigns?|spreadsheets?|budgets?|research(?:ed)?|roadmap|sprint|contracts?|gst|accounts|accounting|payroll|contacts?|bank|paid|spent|rupees|rs|rent|servers?|database|api|backend|frontend|unit tests?|fix(?:ed|ing)|ship(?:ped|ping)|releases?|released|pricing|applications?|visa|flights?|tickets?|projects?|work(?:ed|ing)?|office|teams?|co-?founders?|deals?|leads?|crm|onboard\w*|apps?|startups?|stud(?:y|ied|ying)|courses?|merged|finished the|sent|submitted|signed|closed|kaam|likha|bheja|paise|report (?:likh\w*|bhej\w*|bana\w*)|(?:quarterly|weekly|sales|status|client|board|expense) reports?|data(?:set)?|dashboard|prototype|mvp|specs?|agenda|follow-?ups?|linkedin|posts?|repo|github|refactor\w*|review(?:ed|ing) the)\b"#)
    private static let workedOut = rx(#"\bwork(?:ed|ing|s)?[ -]?outs?\b"#)
    /// Points back at what was said before, which may be the health part.
    private static let pointsBack = rx(#"\b(?:it|that|this|them|those|these|one|ones|same|him|her|uska|uski|uske|usko|use|wahi|ye|yeh|woh|wo|too much|less|more of)\b"#)

    private static let asks = rx(#"^(?:what|how|should|did|do|does|is|are|can(?!')|could|would|will|when|why|which|who|where|am i|have i|kya|kab|kaise|kaisa|kitn[aei]|kyu\w*|kaun|kahan|help)\b"#)
    private static func strip(_ t: String) -> String { lead.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "") }
    private static func isOrdinary(_ clause: String) -> Bool {
        if matches(clause) { return false }
        let t = workedOut.stringByReplacingMatches(in: CueText.normalise(clause), range: NSRange(location: 0, length: (CueText.normalise(clause) as NSString).length), withTemplate: "§")
        // "Call him about it": "it" may be the pills. A person to call is no proof of work then.
        if has(work, has(pointsBack, t) ? t.replacingOccurrences(of: #"\b(?:calls?|called|sent|e-?mail(?:ed|s)?|office|team)\b"#, with: "§", options: .regularExpression) : t) { return true }
        // "I have a headache, what should I do today": the question may be about the headache.
        if t.contains("?") || has(asks, strip(t)) { return false }
        return isOrder(clause) && !has(pointsBack, t) && t.split(separator: " ").count >= 2
    }

    private static let sum = rx(#"^\d[\d,.]*k? (?:on|for|ka|ke|ki|pe|par)\b"#)
    private static func pieces(_ raw: String) -> [(lead: String, text: String)] {
        let ns = raw as NSString
        var parts: [(lead: String, text: String)] = [], from = 0, joint = ""
        for m in cuts.matches(in: raw, range: NSRange(location: 0, length: ns.length)) where m.range.location > from {
            parts.append((joint, ns.substring(with: NSRange(location: from, length: m.range.location - from))))
            joint = ns.substring(with: m.range); from = m.range.location + m.range.length
        }
        if from < ns.length { parts.append((joint, ns.substring(from: from))) }
        return parts
    }

    /// nil when no clause tells something about the user's health. The two parts together always hold every word of the sentence.
    public static func split(_ raw: String) -> Split? {
        guard isOwnStatement(raw) || matches(raw) else { return nil }
        guard raw.count <= maxChars else { return HealthCue.matches(raw) ? Split(health: raw, rest: nil) : nil }
        let parts = pieces(raw)
        // "Spent 500 on lunch and 200 on coffee": the second half is money too.
        let money = parts.first.map { has(ledger, strip(CueText.normalise($0.text))) } ?? false
        let told = parts.map { p in isOwnStatement(p.text) && !(money && !HealthCue.matches(p.text) && has(sum, CueText.normalise(p.text))) }
            // "Remind me to call the bank at 11 and go to the gym at 6": one order with two things in it. The second is asked for, not told.
            .enumerated().map { i, t in !(t && i > 0 && has(reminds, CueText.normalise(parts[i - 1].text)) && has(bareVerb, CueText.normalise(parts[i].text)) && !HealthCue.matches(parts[i].text)) && t }
        guard told.contains(true) else {
            // Health only when read as a whole ("no gym, again"), or a request about health, which stays here.
            // "Log two hours on hiring, and nudge me at 2 to eat something" is work and an order: nothing was told about a body.
            let work = parts.count > 1 && parts.contains { isOrder($0.text) && matches($0.text) } && parts.allSatisfy { isOrder($0.text) || (isOrdinary($0.text) && !matches($0.text)) }
            return isOwnStatement(raw) && !work ? Split(health: raw, rest: nil) : nil
        }
        // A part that is neither told as health nor plainly something else may belong to the health part: then all of it does.
        // An order about health ("remind me to go to the gym") is a part of its own; the consent rule keeps it from the model.
        guard zip(parts, told).allSatisfy({ p, t in t || isOrdinary(p.text) || (isOrder(p.text) && matches(p.text)) }), told.contains(false) else { return Split(health: raw, rest: nil) }
        func join(_ own: Bool) -> String {
            var out = ""
            for (p, t) in zip(parts, told) where t == own { out += out.isEmpty ? p.text : (p.lead.isEmpty ? ", " : p.lead) + p.text }
            return out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let day = sharedDay(parts.map(\.text), told)
        let health = join(true), rest = join(false)
        guard !matchesTold(rest) else { return Split(health: raw, rest: nil) }
        func dated(_ s: String, order: Bool) -> String { guard let day, !order, dayWord(in: s) == nil else { return s }; return day + " " + s }
        return Split(health: dated(health, order: false), rest: dated(rest, order: isOrder(rest)))
    }
    private static let reminds = rx(#"\b(?:remind|nudge|ping|alert) me\b|\byaad dil"#), bareVerb = rx(#"^(?:(?:and|also|then|to) )*(?:go|do|hit|stretch|run|walk|jog|swim|eat|drink|have|cook|get|pack|book|call|buy|make|start|finish|try|join|attend|train|exercise|meditate|visit|bring|pick)\b"#)
    private static func matchesTold(_ rest: String) -> Bool { isOwnStatement(rest) }

    /// "Yesterday I ran and coded for two hours": the day is said once and counts for both parts. Only past or present days, and only from the
    /// very start or the very end of the sentence.
    private static let days = #"(?:yesterday|today|last night|this (?:morning|afternoon|evening)|(?:on |last )(?:mon|tues|wednes|thurs|fri|satur|sun)day|aaj(?: subah| raat| shaam)?|kal(?: raat| subah| shaam)?|parso)"#
    private static let dayAnywhere = rx(#"\b"# + days + #"\b"#), dayFirst = rx(#"^\s*("# + days + #")\b"#), dayLast = rx(#"\b("# + days + #")[\s.!]*$"#)
    private static func dayWord(in t: String) -> String? {
        dayAnywhere.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)).map { (t as NSString).substring(with: $0.range) }
    }
    private static func sharedDay(_ parts: [String], _ told: [Bool]) -> String? {
        func take(_ r: NSRegularExpression, _ t: String) -> String? { r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)).map { (t as NSString).substring(with: $0.range(at: 1)) } }
        if let f = parts.first, !isOrder(f), let d = take(dayFirst, f) { return d }
        if let l = parts.last, !isOrder(l), let d = take(dayLast, l), parts.dropLast().allSatisfy({ dayWord(in: $0) == nil }) { return d }
        return nil
    }
}
