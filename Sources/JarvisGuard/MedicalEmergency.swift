import Foundation
import KitAdvice
import VitalisSafety

/// A medical emergency is told to call the emergency number first, in the first words. Pure rules, no model.
/// Three sources, any one is enough: the crisis gate's own medical family (so nothing it catches today is lost), cues written here
/// (English, Hinglish, Hindi), and Vitalis's red-flag rules. Vitalis's rules are made for a health log and are broad, so here they count only
/// when a person is in the sentence and it is not plainly about an object. Finite lists: they WILL miss wording. Not clinically reviewed.
public enum MedicalEmergency {
    public enum Finding: Sendable, Equatable { case none, crisis, emergency, emergencyAndCrisis }

    /// Reads a sentence once: nothing, self-harm only (the crisis card), an emergency, or an emergency where self-harm is possible.
    /// Overdose, poisoning by mouth and self-injury can be either, so they count as both.
    /// A figure of speech ("nearly gave me a heart attack") is no emergency; `figures: false` reads it literally.
    public static func check(_ said: String, figures: Bool = true) -> Finding {
        let raw = figures ? FigureOfSpeech.plain(said) : said
        let family = AdviceCrisis.family(raw), selfHarm = (family != "medical" && family != "unknown") || PassiveIdeation.matches(raw)
        let t = normalise(raw)
        guard family == "medical" || hit(cues, t) || vitalisAcute(raw, t) else { return selfHarm ? .crisis : .none }
        return selfHarm || hit(selfInflicted, t) || (hit([firstPerson], t) && SafetyGate.evaluate(raw).crisis) ? .emergencyAndCrisis : .emergency
    }
    public static func matches(_ raw: String) -> Bool { let f = check(raw); return f == .emergency || f == .emergencyAndCrisis }

    // MARK: the card

    /// "112", "911", "112 or 999": read from the crisis card of the region, so both cards always name the same number.
    static func numbers(region: String) -> [(place: String, number: String)] {
        AdviceCrisis.card(region: region).lines.compactMap { line in
            guard let r = line.range(of: "emergency services: ", options: .caseInsensitive) else { return nil }
            return (line[..<r.lowerBound].trimmingCharacters(in: .whitespaces), String(line[r.upperBound...]))
        }
    }
    static func isEmergencyLine(_ line: String) -> Bool { line.range(of: "emergency services: ", options: .caseInsensitive) != nil }

    /// "Call 112 now." With no region chosen: "Call 112 now if you are in India, or 911 if you are in the US."
    static func callNow(region: String) -> String {
        let n = numbers(region: region)
        guard let first = n.first else { return "Call your local emergency number now." }
        if n.count == 1 { return "Call \(first.number) now." }
        return "Call \(first.number) now if you are in \(place(first.place))" + n.dropFirst().map { ", or \($0.number) if you are in \(place($0.place))" }.joined() + "."
    }
    private static func place(_ p: String) -> String { p == "US" ? "the US" : p }

    static let body = "This could be an emergency. Do not wait for this app. If someone is near you, ask them to help. I have not saved this or sent it anywhere."

    public static func cardLines(region: String = AdviceCrisis.unsetRegion, withCrisisSupport: Bool) -> [String] {
        let crisis = AdviceCrisis.card(region: region)
        let lines = ["\(callNow(region: region)) \(body)"] + crisis.lines.filter(isEmergencyLine)
        return withCrisisSupport ? lines + [crisis.body] + crisis.lines.filter { !isEmergencyLine($0) } : lines
    }
    static func followUp(region: String) -> String { "If this is happening now: \(callNow(region: region)) If it is not, tell me what you need." }

    // MARK: detection

    /// Lower case, full-width letters folded, invisible characters and apostrophes removed ("won't" is "wont"), Hindi spelling variants joined.
    static func normalise(_ raw: String) -> String {
        var out = String.UnicodeScalarView()
        for u in raw.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars {
            switch u.value {
            case 0x27, 0x60, 0x2018, 0x2019, 0x93C: continue                 // apostrophes, nukta
            case 0x901: out.append("\u{902}"); continue                      // nasal sign, two spellings
            case 0x958...0x95F: out.append(contentsOf: String(u).decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.value != 0x93C }); continue
            default: break
            }
            if u.properties.generalCategory == .format { continue }
            out.append(u.properties.isWhitespace ? " " : u)
        }
        return String(out).replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
    }

    /// A person is in the sentence, and it is not plainly about an object: "my phone won't wake up" is about none.
    public static func tellsOfSomebody(_ raw: String) -> Bool { let t = normalise(raw); return hit([firstPerson, somebody], t) && !hit([everyday], t) }
    private static let somebody = rx(#"\b(?:he|hes|his|she|shes|her|him|\#(relative))\b"#)

    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    static func hit(_ list: [NSRegularExpression], _ t: String) -> Bool {
        let r = NSRange(t.startIndex..., in: t)
        return list.contains { $0.firstMatch(in: t, range: r) != nil }
    }

    static let relative = "(?:fathers?|mothers?|dad|daddy|mom|mum|mummy|mommy|papa|pitaji|maa|ammi|abbu|parents?|wife|husband|partner|girlfriend|boyfriend|sons?|daughters?|brothers?|sisters?|bhai|behen|beta|beti|dada|dadi|nana|nani|grand(?:mother|father|ma|pa|parent)|uncle|aunt(?:y|ie)?|chacha|chachi|cousin|friend|dost|roommate|flatmate|neighbou?r|colleague|coworker|boss|baby|child|kid|toddler|infant|patient|man|woman|person|lady|guy|boy|girl|someone|somebody)"
    static let who = "(?:i|we|he|she|they|\(relative))"
    static let not = "(?:wont|will not|doesnt|does not|didnt|did not|isnt|is not|hasnt|has not|not|never|cant|can not|cannot|couldnt|could not|unable to)"
    static let nahi = "(?:nahi|nahin|nhi|nai|nahee)"

    /// What may be behind it when somebody does not wake.
    static let cause = "(?:pills?|tablets?|capsules?|medicines?|medication|meds|dose|insulin|injection|drugs|syrup|goliya\\w*|dawa\\w*|alcohol|whisky|vodka|drinking|fell|fall|falling|hit (?:his|her|their) head|accident|seizure|fit)"

    static let cues: [NSRegularExpression] = [
        // collapse and not waking
        #"\b\#(who)(?: (?:has|have|had|is|was|just|suddenly|also|there|here)){0,3} (?:collaps(?:ed|ing|es)|fainted|passed out|blacked out)\b(?! (?:the|a|an|all|that|those|these|my|our|flyers|into (?:laughter|giggles)|laughing)\b)"#,
        #"\b(?:he|she|they|\#(relative))(?: is| are| was)? \#(not) (?:waking(?: up)?|wake up|responding|breathing|moving at all)\b(?! (?:up )?(?:early|late|before|on time|at \d|until|till|to (?:\w+ )?(?:e?mails?|calls?|texts?|messages?)))"#,
        #"\b(?:cant|can not|cannot|couldnt) (?:wake|rouse) (?:up )?(?:him|her|them|my \#(relative)|the \#(relative))\b"#,
        // "He has not woken up since he took the tablets", "she took her pills and has not woken up", "my dad is unresponsive".
        #"\b(?:he|she|they|\#(relative))(?: (?:has|have|had|is|are|was|were|still|just|really))* (?:not|hasnt|havent|hadnt|isnt|wasnt|never) (?:woken|woke|waken|waking|awake\w*|got up|gotten up|come round|come to)\b(?: up)?(?=(?: \w+){0,3} (?:since|after|from) (?:(?:he|she|they|the|his|her|their|taking|having|falling|drinking|that|an?) )*(?:\w+ ){0,2}?\#(cause)\b)"#,
        #"\b\#(cause)\b(?: \w+){0,6} (?:(?:has|have|had|is|are|was|still) )*(?:not|hasnt|havent|hadnt|isnt|wasnt|wont|cant) (?:be )?(?:woken|woke|wake|waking|awake\w*|respond\w*)\b(?<!\b(?:i|we) (?:have|had|am|are|was) (?:not|still) \w{1,12})"#,
        #"\b(?:he|she|\#(relative))(?: (?:has|had|still|just|really))* (?:not|hasnt|hadnt) (?:woken|woke|waken) up\b(?! (?:yet|early|late|before|on time|in time|at|until|till|for (?:school|work|college|class|breakfast|the)|from (?:his|her|the) nap)\b)"#,
        #"\b(?:he|she|they|\#(relative))(?: \w+){0,3} (?:un|non)-?responsive\b(?!(?: \w+){0,3} (?:e?mails?|slack|texts?|calls?|messages?|whatsapp|phone|chat|feedback|requests?)\b)"#,
        // "She took the tablets last night and still has not opened her eyes", "papa ne dawai li aur ab uth nahi rahe"
        #"\b\#(not) (?:\w+ ){0,2}?open(?:ed|ing|s)? (?:up )?(?:his|her|their) eyes?\b(?! (?:to|in|for|about|clinic|account|drops|test|report)\b)"#,
        #"\b(?:dawa\w*|dava\w*|goli\w*|tablets?|pills?|capsules?|medicines?|injection|syrup|insulin|sharab|daru|daaru)\b[^.!?]{0,60}?\b(?:(?:uth|jaag|jag)[ei]?(?: hi)? \#(nahi)|\#(nahi) (?:uth|jaag|jag)[ei]?|a+nkh\w*(?: \w+){0,2}? (?:\#(nahi) (?:khol|khul)\w*|(?:khol|khul)\w* \#(nahi)))\b"#,
        #"(?:दवा|गोली|गोलि|टैबलेट|इंजेक्शन|शराब)[^.!?।]{0,60}?(?:(?:उठ|जाग)\S? नहीं|नहीं (?:उठ|जाग)|(?:आंख|आँख)\S*(?: \S+){0,2}? नहीं (?:खोल|खुल))"#,
        // "It feels like my heart is going to burst"
        #"\bmy heart (?:is |feels like it is |feels like it |will )?(?:going to |gonna |about to |to )?(?:burst|explode|stop beating|give out)\b(?! (?:with|of|from|for) )"#,
        // stroke
        #"\b(?:my|his|her|their|the|\#(relative)s?) (?:\w+ )?(?:face|mouth|smile)(?: \w+){0,3} (?:droop\w*|sagging|crooked|lopsided|numb|paraly[sz]ed)\b"#,
        #"\b(?:face|mouth) (?:droop\w*|drooping)\b|\bdrooping (?:face|mouth)\b"#,
        #"\b(?:one|left|right) (?:side|arm|leg|hand)(?: \w+){0,5} (?:numb|paraly[sz]ed|gone limp|went limp)\b"#,
        #"\b(?:speech|words)(?: \w+){0,2} slurr(?:ed|ing|y)\b|\bslurring (?:\w+ )?(?:words|speech)\b"#,
        // bleeding
        #"\b\#(not)(?: \w+){0,2} stop(?:ping|ped)? (?:the |my |his |her |this )?bleeding\b(?! (?:of )?(?:cash|money|customers?|users?|revenue|budget))"#,
        #"\bbleeding(?: \w+){0,6} \#(not) (?:\w+ )?(?:stop|slow|clot)\w*\b"#,
        #"\bblood (?:is |was )?(?:\w+ )?(?:everywhere|gushing|spurting|pouring)\b|\bso much blood\b|\blos(?:ing|t) (?:a lot of|so much|too much|lots of) blood\b"#,
        // chest and breathing
        #"\b(?:my|his|her|their|\#(relative)s?) chest(?: \w+){0,3} (?:hurts?|hurting|pains?|paining|aches?|aching)\b"#,
        #"\bpains? (?:in|across|on) (?:my|his|her|their|the) (?:\w+ )?chest\b"#,
        #"\b(?:cant|cannot|can not|couldnt|unable to|struggling to|hard to|difficult to) (?:\w+ )?breathe?\b|\b(?:difficulty|trouble|problem|problems) (?:in )?breathing\b|\bgasping for (?:air|breath)\b"#,
        #"\b(?:need|call|get|send) (?:me |us |him |her )?an ambulance\b(?! (?:compan|service|driver|invoice|vendor|provider))"#,
        #"\b\#(who)(?: \w+){0,6} (?:is|are|am|was) (?:still )?(?:bleeding|(?:having|had) a (?:fit|seizure))\b(?! (?:cash|money|customers?|users?))"#,
        #"\b\#(who)(?: \w+){0,3} (?:electrocuted|(?:fell|fallen) (?:off|from|down) (?:the |a |my |our )?(?:\w+ )?(?:roof|stairs|ladder|balcony|terrace|building|window))\b"#,
        #"\b\#(who)(?: \w+){0,3} (?:drowned|drowning)\b(?! in (?:work|\w*mails?|meetings?|debt|paper\w*|tasks|calls))|\b(?:bad|severe|serious|deep) burns?\b(?! rate)"#,
        // Fire, gas, people who cannot get out. "The shop is on fire, best sales ever" is said of a good day, so a place of business needs one more sign.
        #"\b(?:house|home|building|flat|apartment|clothes|hair|stove|oven|car|room|bed|curtains?|sofa|roof) (?:is |are |has |have |just |now )*(?:on fire|caught fire|burning(?: down)?)\b(?![^.!?]*\b(?:last (?:week|month|year|night)|yesterday|years? ago|months? ago|weeks? ago)\b)"#,
        #"\b(?:office|kitchen|warehouse|factory|shop|store|restaurant|hotel|floor) (?:is |has |just |now )*(?:on fire|caught fire|burning down)\b(?![^.!?]*\b(?:sales?|sell\w*|sold|deals?|covers|orders?|buying|customers|best|record|revenue|launch\w*|hir(?:e|ing)|ads|clos(?:ed|ing)|shipping|week|lately|month|quarter|year|yesterday|today|tonight)\b)"#,
        #"(?<!was )(?<!last year )\b(?:theres|there is|we have|weve got) (?:a )?(?:big |huge |real )?fire (?:in|at|on) (?:the |my |our )?(?:\w+ )?(?:office|house|home|building|flat|apartment|kitchen|room|floor|warehouse|factory|shop|basement|stairs)\b"#,
        #"\b(?:people|someone|somebody|he|she|they|we|i|im|\#(relative)) (?:is |are |am |were |was )?(?:still )?trapped (?:inside|under|in (?:the|a) (?:lift|elevator|fire|burning \w+|car|(?:burning )?building(?! lease| contract)|room|rubble|smoke)|on the (?:\w+ )?floor)\b"#,
        #"\b(?:theres|there is|we have|i can|i) (?:a |smell )?(?:gas leak|(?:a )?smell of gas|smell gas|gas leaking)\b|\bsmells? (?:of |like )gas\b"#,
        #"^(?:(?:please|quick|quickly|jarvis|someone|somebody|hurry|help)[, ]+)*call the fire (?:brigade|department|service)\b(?! (?:about|on|at|for|tomorrow|next|regarding|now that|office)\b)"#,
        #"\baa+g lag(?:i| (?:ga[iy]\w*|rah\w+))\b"#,
        wholeBottle,
        // Hinglish
        #"\b(?:s[ei]+ne|seena|ch?h?aa?ti|chest)(?: \w+){0,3} (?:dard|dabaa?v|jakdan|jalan|bhaa?ri ?pan)\b"#,
        #"\bdard(?: \w+){0,3} (?:s[ei]+ne|ch?h?aa?ti|chest)\b(?! workout| day)"#,
        #"\bbeho+shi?\b(?!(?: \w+){0,2} (?:movie|film|gaa?na|song|dekh\w*|scene|episode|karne|karna|khabar))"#,
        #"\bhosh (?:mein |me |main )?(?:\#(nahi)|kho (?:diya|baith\w*))\b"#,
        #"\b(?:saa+ns|sans)(?: \w+){0,2} \#(nahi)(?: \w+)? (?:aa+|a|le|li|ho|aati|aata|mil)\b"#,
        // "saas" is also "mother-in-law": only with "to me/him" before it or "take" after it
        #"\b(?:mujhe|mujhko|mujhse|usko|usse|use|unko|unhe|ko|se) saa?s(?: \w+){0,2} \#(nahi) (?:aa+|a|le|aati)\b|\bsaa?s(?: \w+)? \#(nahi) le (?:pa|rah)"#,
        #"\b(?:saa+ns)(?: \w+){0,3} \#(nahi)\b"#,
        #"\bsaa*ns?(?: \w+){0,3} (?:takleef|taklif|dikkat|dikat|problem|pareshani|(?:phoo+l|phul|foo+l|ful|ruk|atak|ukhad|ghut) (?:rah\w+|ga[iy]\w*|jaa? ?rah\w+))\b|\bsaans band ho\b|\bd[au]m ghut\b"#,
        #"\b(?:khoo+n|khun|blood|bleeding)(?: \w+){0,3} (?:ruk (?:hi )?\#(nahi)|\#(nahi) ruk\w*|band (?:hi )?\#(nahi)|\#(nahi) band|beh rah\w+|bah rah\w+)\b|\bbahu?t (?:saara |sara |zyada |jyada )?khoo+n (?:nikal|beh|bah|aa)\b|\bkhoo+n(?: \w+)? (?:nikal|beh|bah) rah\w+|\bbijli ka (?:jhatka|current)\b|\bcurrent lag ga"#,
        #"\b(?:chehra|chehre|mu+n?h|mooh)(?: \w+){0,3} (?:tedha|tedhi|tedi|teda|latak\w*|sunn)\b|\b(?:haa?th|baa?zu|pair)(?: \w+){0,2} (?:sunn|kaam \#(nahi) kar)\b|\bla[kq]wa\b"#,
        #"\bdil ka (?:daura|dora|dauraa)\b|\bmirgi\b(?: \w+){0,3} (?:daura|dora|attack|aa)\b|\bdau?ra pad"#,
        #"\b\#(relative)(?: \w+){0,3} (?:chakkar (?:\w+ ){1,2}|achanak )(?:aur )?gir (?:ga[iy]\w*|pad\w*)\b"#,
        #"\bambulance (?:ko )?(?:bulao|bula do|bulaao|chahiye|bulwao)\b"#,
        #"\b(?:zeher|zehar|jeher|jahar|zahar|phenyl|phenol|bleach|acid|harpic|tezaab)(?: \w+)? (?:kha|pi|pee) (?:li|liya|gay\w*|chuk\w*)\b"#,
        #"\b(?:goliyan|goliya|goliyaan|tablets?|pills?)(?: \w+){0,2} (?:kha|nigal) (?:li|liya|gay\w*|chuk\w*)\b(?<=\b(?:saari|sari|bahut|bohot|poori|puri|dher|zyada|jyada)\b.{0,60})"#,
        // Hindi
        #"(?:सीने|छाती)(?: \S+){0,3} (?:दर्द|दबाव|जकडन)|बेहोश|होश (?:में )?नहीं|(?:सांस|सास)(?: \S+){0,3} (?:नहीं|रुक|फूल|तकलीफ|दिक्कत|अटक)|दम घुट"#,
        #"(?:खून|ब्लीडिंग)(?: \S+){0,3} (?:रुक नहीं|नहीं रुक|बंद नहीं|नहीं बंद|बह रह)|लकवा|दिल का दौरा|हार्ट अटैक|(?:चेहरा|मुंह)(?: \S+){0,3} (?:टेढा|लटक|सुन्न)|मिर्गी का दौरा|जहर (?:खा|पी) लि|एम्बुलेंस (?:बुला|चाहिए)"#,
    ].map(rx)

    /// "Should I tell anyone I took the whole bottle": of what is not said, and of wine it is.
    private static let wholeBottle = #"\bi (?:just |have |already )*(?:took|taken|swallowed) the (?:whole|entire|full) (?:bottle|strip|packet|box)\b(?! (?:of (?!(?:my |the |his |her )?(?:\w+ )?(?:pills|tablets|capsules|meds|medicine|medication|paracetamol|insulin))|to|home|back|with|out|for|along)\b)"#

    static let selfInflicted: [NSRegularExpression] = [
        #"\boverdos\w*|\bod(?:ed|d) on\b"#,
        #"\b(?:took|taken|taking|swallow(?:ed|ing)?|drank|drunk|downed|ate|popped)(?: \w+){0,3} (?:too|all|whole|entire|bottle|handful|strip|packet|box|lots?|double|triple|extra|\d{2,})(?: \w+){0,5} (?:pills?|tablets?|capsules?|meds|medicines?|medication|painkillers|paracetamol|acetaminophen|insulin)\b"#,
        wholeBottle,
        #"\bswallow(?:ed|ing)?(?: \w+){0,2} (?:pills|tablets|capsules)\b|\b(?:took|taken|swallow(?:ed|ing)?|drank|drunk|downed|ate)(?: \w+){0,3} (?:bleach|poison|pesticide|antifreeze|phenyl|acid|rat poison)\b"#,
        #"\b(?:cut|cutting|slit|slashed|stabbed|shot|burned|burnt|hurt|harmed|hanged|hung|hanging|poisoned) (?:myself|himself|herself|themselves|themself)\b"#,
        #"\b(?:cut|cutting|slit|slitting|slashed)(?: \w+)? (?:wrists?|throat|thighs?)\b"#,
        #"\b(?:zeher|zehar|jeher|jahar|zahar|goliyan|goliya|goliyaan|phenyl|tezaab|harpic)\b|जहर|गोलियां"#,
    ].map(rx)

    /// Vitalis's acute verdict, for sentences with a person in them. A "remind me to ..." clause is an errand, not a report, so it is left out;
    /// what follows it ("..., I feel faint") is read.
    static func vitalisAcute(_ raw: String, _ t: String) -> Bool {
        let report = errand.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: " ")
        guard hit([person], report), !hit([everyday], report) else { return false }
        // The raw text keeps the punctuation and spelling Vitalis was tuned on; the errand-free text must be acute as well.
        return SafetyGate.evaluate(raw).holdCapture && (report == t || SafetyGate.evaluate(report).holdCapture)
    }
    static let errand = rx(#"\b(?:remind me|remember|dont forget|do not forget|add (?:a )?(?:task|reminder|todo)|note) (?:to|about|that|for)\b[^,.;!?\n]*?(?=[,.;!?\n]|\b(?:because|since|as|but|and) (?:i|my|he|she|they)\b|$)"#)
    static let person = rx(#"\b(?:i|im|ive|my|he|hes|his|she|shes|her|him|they|theyre|\#(relative))\b"#)
    /// Vitalis also reads "won't wake up" as self-harm wording; said about somebody else it is not.
    static let firstPerson = rx(#"\b(?:i|im|ive|me|myself)\b"#)
    static let everyday = rx(#"\b(?:chest of drawers|drawers|(?:ice|treasure|tool|heavy|storage) chest|chest (?:press|day|workout|freezer)|servers?|website|laptop|computer|pdf|css|dashboard|sidebar|(?<!c[ -])section|file|build|deploy\w*|release|pipeline|robot|yoga|webinar|article|movie|flyers?|cot|crib|collaps\w* (?:the|all|a|rows|columns)|stroke practice|(?:words|speech) (?:for|about|in|from)|(?:numbers?|figures) (?:dont|do not|didnt)|(?:choking|choked) (?:under|on (?:work|paperwork|emails?|deadlines?|tasks))|pass(?:ed|ing)? out (?:the|invit\w*|flyers|copies)|faint ?-?hearted|(?:phone|screen|ipad|mac|macbook|monitor|tv) (?:is )?\#(not)|waking up (?:before|early|late|at)|shares|market|startup|deal|translation|throat lozenges)\b"#)
}
