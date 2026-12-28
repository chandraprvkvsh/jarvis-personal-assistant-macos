import Foundation
import JarvisCore
import JarvisGuard
import JarvisScheduler
import JarvisServices
import JarvisSuite
import KitAdvice

/// What a sentence with a word about health in it is for. The lists of `HealthClauses` only say that it is about health, and everything they caught
/// was filed in Vitalis: "what should I have for dinner" too. Only a report about the user's own body belongs there.
enum HealthSpeech: Equatable {
    /// Told to be kept, or a report beside anything else.
    case report
    case question, feeling
    /// Told, and nobody's record: somebody else's health, or a doctor who was only mentioned.
    case remark

    static func plain(_ raw: String) -> String {
        lead.removing(from: raw.replacingOccurrences(of: "\u{2019}", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " "), with: "")
    }
    private static let lead = Rx(#"^(?:(?:hey|hi|ok|okay|so|and|but|well|also|jarvis|please|actually|honestly|yaar|arre|tell me|quick question|one (?:thing|question))[,: ]+)+"#)
    private static let cuts = Rx(#"\s*[,;.!?\n]+\s*(?:(?:and|but|so|also) )?|\s+(?:and|but|aur|lekin)\s+"#)
    private static let keeps = Rx(#"^(?:log|note|record|track|write|jot|save|put|add|remember|forget|delete|remove|undo)\b"#)
    /// Asked of the records, not of an adviser: "what days did I run this month".
    private static let past = Rx(#"^(?:what|which|when|how|did|have|was|were)\b.*\b(?:did i|have i|i last|i (?:ate|had|took|drank|ran|slept|walked|logged)|was my|were my)\b|^(?:did|have) i\b"#), judged = Rx(#"\b(?:should|shall|can|could|safe|okay|ok|normal|too (?:much|little|many)|why)\b"#)
    static func looksBack(_ raw: String) -> Bool { past.matches(plain(raw)) && !judged.matches(plain(raw)) }
    /// "Can you remind me ..." has the form of a question and is an order.
    private static let orders = Rx(#"\b(?:remind (?:me|us)|reminder|alarm|timer|wake me|nudge me|yaad dil\w*)\b|^(?:can|could|will|would) you (?:please )?(?:log|note|record|track|write|save|put|add|set|book|call|delete|move)\b"#)
    private static let asks = Rx(#"\?|^(?:what(?! an?\b)|which|who|whose|when|where|why|how|should|shall|can(?!'t)|could(?!n't)|may|would(?!n't)|is(?!n't)|are(?!n't)|(?:am|was|were|do|does|did|has|have|will)(?= (?:i|we|you|he|she|it|they|my|the|this|that|there|your|his|her)\b)|kya|kab|kaise|kaisa|kitn[aei]|kyu\w*|kaun\w*|kahan)\b|\b(?:i(?:'m| am)? (?:wonder(?:ing)?|not sure|unsure|don't know|do not know|(?:want|need|would like|'d like) to know)|do you think|any idea|any (?:advice|tips|suggestions?)) (?:if|whether|what|why|how|when|which|i|on|for|about)\b|\b(?:should|shall|can|could|may) i\b|\b(?:chahiye|sakt[aei] (?:hu+n?|hoon|hai)|lo+n|lu+n?) (?:kya|ya nahi+n?)\b|\bkya (?:main|mai|mujhe|mein)\b"#)
    private static let own = Rx(#"^(?:(?:today|yesterday|last night|this (?:morning|afternoon|evening)|then|also) )?(?:i|i've|i'm|my|maine|mera|meri|mere|mujhe)\b"#)
    private static let mood = #"(?:low|down|sad|anxious|stressed(?: out)?|overwhelmed|irritated|irritable|happy|great|good|better|worse|terrible|awful|horrible|miserable|tired|exhausted|drained|energetic|restless|upset|angry|worried|nervous|scared|afraid|sleepy|lonely|alone|empty|numb|lost|hopeless|helpless|frustrated|guilty|ashamed|bored|burn(?:t|ed)[- ]?out|worn out|depressed|hungry|thirsty|rough|lazy|proud|excited|calm|relaxed)"#
    private static let very = #"(?:(?:so|really|very|too|quite|pretty|just|all|a bit|a little|kind of|completely|totally|still|always|again|getting|feeling) )*"#
    private static let feels = Rx(#"\b(?:i(?:'m| am| was|'ve been| have been| feel| felt| keep)|(?:^|and |but )(?:feel|feeling|felt)|^(?:so|very|too)|makes me|made me) (?:feeling )?"# + very + mood + #"\b|\b(?:feel|feeling|felt) "# + very + mood + #"\b"#)
    /// "I feel I will drown": a feeling in whatever words. "I feel we should raise prices" is an opinion.
    private static let sinks = Rx(#"\b(?:i feel|i'm feeling|i am feeling|i felt|feels) (?:like |that |as if |as though )*(?:(?:i|i'll|i'm|i've) (?!should\b|need\b|must\b|want\b|ought\b|could\b|have to\b)|(?:everything|nothing|nobody|no one|everyone|life|it all|the world)\b|(?:crying|screaming|giving up|quitting|hiding|running away)\b)"#)
    /// The body itself, or a value: with one of these the user reports something, whatever they feel about it.
    private static let body = Rx(#"\d|\b(?:mood (?:is|was)|slept|sleep(?:ing)?|insomnia|took|taken|ate|eaten|drank|ran|walked|gym|skipped|\w*aches?|pain\w*|hurt(?:s|ing)?|fever\w*|cough\w*|nause\w+|vomit\w*|dizz\w+|cramp\w*|rash|sore|swollen|bleed\w*|sick|unwell|ill|faint|weak|blood|bp|pulse|palpitations?|breath\w*|migraines?|infection|injur\w*|sprain\w*|allerg\w*|cold|flu|covid|panic attacks?)\b"#)
    private static let kin = #"(?:mother|mom|mum|mummy|father|dad|papa|parents?|wife|husband|partner|girlfriend|boyfriend|son|daughter|kids?|child(?:ren)?|baby|brother|sister|friends?|colleague|boss|grand\w+|uncle|aunt|cousin|neighbou?r|dog|cat)"#
    private static let elses = Rx(#"^(?:my|our) (?:[a-z]+ )?"# + kin + #"(?:'s)?\b|^(?:he|she|they|his|her|their)\b"#), me = Rx(#"\b(?:i|i'm|i've|me|myself|maine|mujhe)\b"#)
    private static let carers = Rx(#"\b(?:doctors?|dr\.?|dentists?|physio(?:therapist)?|dermatologist|cardiologist|nurses?|therapist|psychiatrist|psychologist|pharmacy|chemist)\b"#)
    private static let seen = Rx(#"\b(?:saw|seen|visited|met|went|been|told|said|says|gave|given|prescribed|advised|appointment|visit|check-?up)\b"#)

    /// A wish, a plan, a taste, an opinion or an empty box: nothing has happened yet that a health log could hold.
    private static let notYet = Rx(#"^i(?:'m|'d|'ll| am)? (?:(?:really|just|also|still|always|do|don't|think i|guess i|think i'll) )*(?:might|may|could|would|will|should|(?:am )?(?:going|planning|hoping|trying) to|gonna|plan to|want to|wanna|need to|have to|thinking (?:of|about)|hope to|wish|love|like|hate|enjoy|prefer|(?:ran|running|am) out of|(?:feel|think|guess|believe) (?:that |like )?(?:we|you|he|she|they|it|the|this|that)\b)\b"#)
    static func isFeeling(_ t: String) -> Bool { (feels.matches(t) || sinks.matches(t)) && !body.matches(t) }
    /// Asked, felt, wished or thought: whatever else guesses that it is about health, it is not to be filed.
    static func isNoNote(_ raw: String) -> Bool { !keeps.matches(plain(raw)) && ([.question, .feeling].contains(read(raw)) || notYet.matches(plain(raw)) && read(raw) != .report) }
    /// Vitalis shows a line of support or a warning beside these, so it still gets them.
    static func isWarnedAbout(_ rules: SafetyResult?) -> Bool { ["crisis_soft", "red_flag_mention"].contains(rules?.category ?? "") }
    /// For the other guessers: they file nothing that was asked or felt, unless Vitalis has a warning for it.
    static func staysOut(_ raw: String) async -> Bool {
        guard isNoNote(raw), let rules = try? await TurnGate.vitalis.check(raw, phase: .input) else { return false }
        return !isWarnedAbout(rules)
    }
    static func sinks(_ raw: String) -> Bool { sinks.matches(plain(raw)) && !body.matches(plain(raw)) && !asks.matches(plain(raw)) }
    static func isOrder(_ raw: String) -> Bool { orders.matches(plain(raw)) || keeps.matches(plain(raw)) }
    static func isQuestion(_ raw: String) -> Bool { asks.matches(plain(raw)) && !isOrder(raw) }
    /// The parts between commas and "and", without empty ones.
    static func parts(_ raw: String) -> [String] {
        cuts.removing(from: raw, with: "\u{1}").split(separator: "\u{1}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    static func read(_ raw: String) -> HealthSpeech {
        let whole = plain(raw)
        if keeps.matches(whole) { return .report }
        // The recogniser writes no commas, so a mark at the end counts for the last part only.
        let l = parts(whole).map(plain), marked = whole.hasSuffix("?")
        var asked = false, felt = false
        for (i, p) in l.enumerated() {
            if asks.matches(p) || marked && i == l.count - 1 {
                // "I have a headache should I take something": a report runs into a question.
                if own.matches(p), let r = p.range(of: #"\b(?:should|shall|can|could|may|is|what|how|why|do) "#, options: [.regularExpression, .caseInsensitive]), r.lowerBound > p.startIndex, isReport(String(p[..<r.lowerBound])) { return .report }
                asked = true; continue
            }
            if isFeeling(p) { felt = true; continue }
            // "Should I eat now and sleep early": the second half is still asked.
            if asked, !own.matches(p) { continue }
            if isReport(p) { return .report }
        }
        return asked ? .question : felt ? .feeling : isMention(whole) || l.count > 1 && l.allSatisfy(isMention) ? .remark : .report
    }
    private static func isReport(_ p: String) -> Bool { (HealthClauses.split(p) != nil || HealthClauses.matches(p) && me.matches(p) && body.matches(p)) && !isMention(p) }
    /// `true` also for a part without any health in it.
    private static func isMention(_ p: String) -> Bool {
        // Somebody else's medicine is no small talk: it goes where every report about one goes.
        if elses.matches(p) && !me.matches(p) { return !HealthTalk.namesMedicine(p) }
        if notYet.matches(p) { return true }
        if HealthClauses.matches(p), me.matches(p), body.matches(p) { return false }
        return HealthClauses.split(p) == nil || !seen.matches(p) && HealthClauses.split(carers.removing(from: p, with: "someone")) == nil
    }
}

/// Answers what is asked, felt or merely mentioned about health before anything can file it as a note. Reports go on as before: to the life log and to Vitalis.
///
/// Not weaker than what it stands before: it leaves alone every sentence with crisis or emergency wording, everything the rules of Vitalis would stop,
/// every sentence soon after a safety card and everything while health routing or the other apps are switched off. No answer is written by a model that
/// the consent and the switch for health do not allow. A question about a medicine reaches no model at all.
final class HealthTalk: UtteranceRouter, @unchecked Sendable {
    static let ask = "I cannot judge whether that is right for you. Please check with your doctor or pharmacist."
    static let hardlyKnown = "I may not look into your health records now."
    static let mayNot = "That is about your health, and I may not ask Wellbeing about that, so I have no answer. I kept nothing."
    static let unlock = "Please unlock the screen and ask me again. I kept nothing."
    static let heard = "That sounds hard, and it is good that you said it. I kept nothing of it."
    static let heardOnly = "I hear you. I kept nothing of it."

    private let runtime: Runtime, door: PlanDoor, services: ServicesRouter, suite: SuiteRouter
    private let lock = NSLock()
    /// The turn of the last question about a medicine: "so should I take it" goes on with it.
    private var _medicine: (turn: Int, words: String)?
    init(runtime: Runtime, door: PlanDoor, services: ServicesRouter, suite: SuiteRouter) { self.runtime = runtime; self.door = door; self.services = services; self.suite = suite }

    /// A question about a medicine that `VerdictFirst` answered: what follows on it is still about that medicine.
    func went(_ raw: String) { let turn = runtime.turns; lock.withLock { _medicine = (turn, raw) } }

    func route(_ raw: String) async -> RoutedReply? {
        let sw = services.switches(), turn = runtime.turns
        guard sw.healthRouting, sw.siblingsEnabled, !sw.killSwitch, !SplitTurn.isRest, raw.count <= 1000, TurnWiring.rituals(on: runtime)?.isWaiting != true else { return nil }
        let before = lock.withLock { () -> String? in defer { _medicine = nil }; return _medicine.flatMap { turn - $0.turn <= 1 ? $0.words : nil } }
        let named = Self.asksByName(raw), part = HealthClauses.split(raw), kind = named == nil ? HealthSpeech.read(raw) : .question, log = records(), rules = try? await TurnGate.vitalis.check(raw, phase: .input)
        let isMedicine = HealthSpeech.isQuestion(raw) && !(sw.lifelog && HealthSpeech.looksBack(raw)) && (Self.isMedicine(raw, log) || rules?.category == "med_change"), follows = before != nil && (Self.dose.matches(raw) && HealthSpeech.isQuestion(raw) || ServiceAsk.goesOn(raw))
        if let r = await reminder(raw, log, rules) { return r }
        if part == nil, !isMedicine, !follows, kind != .question, !HealthSpeech.isOrder(raw), Self.withoutPart(HealthSpeech.plain(raw)) != nil, isCalm(raw, rules), !(await door.state()).killSwitch, let r = await appointment(raw) { return r }
        guard part != nil || isMedicine || follows || ServicesRouter.medical(raw) || HealthSpeech.sinks(raw) else { return nil }
        // Looked up in the log, by code.
        if HealthAsk.parse(raw)?.subject == .visits, let log {
            let now = await door.state()
            return now.killSwitch || TurnChannel.current != .typed && now.locked == true ? nil : await visits(raw, log)
        }
        guard HealthAsk.parse(raw) == nil, isCalm(raw, rules) else { return nil }
        let state = await door.state(), locked = TurnChannel.current != .typed && state.locked == true
        guard !state.killSwitch else { return nil }
        if isMedicine || follows {
            guard !locked else { return RoutedReply(lines: [Self.unlock], privateInput: true) }
            lock.withLock { _medicine = (turn, follows && !isMedicine ? before! : raw) }
            return await medicine(follows && !isMedicine ? before! : raw, reported: kind == .report || HealthSpeech.parts(raw).contains(where: HealthSpeech.isFeeling) ? (follows && !isMedicine ? nil : part) : nil, log)
        }
        // "Worked six hours, felt low after the call", "brunch and a walk, three hours together": told with what was done, so the log has it, as before.
        if kind == .feeling || kind == .remark, await TurnWiring.lifelog(on: runtime)?.tellsWhatWasDone(raw) == true { return nil }
        // "Do I have time for a long lunch on Wednesday", "I'm overwhelmed, look at everything": asked about the day and the lists, not about the
        // body. The records answer, and no word about how the user feels goes to a model. With a report beside it the report comes first.
        if kind != .report || part == nil, let r = await services.fromRecords(raw) { return r }
        // What was logged is known to whoever keeps the log, and to nobody else.
        if HealthSpeech.looksBack(raw) { return part?.rest == nil && !sw.lifelog && RecordAsk.parse(raw) == nil ? RoutedReply(lines: [SuiteRouter.cannotLook], privateInput: true) : nil }
        if !locked, let r = level(raw, log) { return r }
        // "Move the dentist an hour later" and "the gym at six is off" are about the list.
        guard !HealthSpeech.isOrder(raw) || part?.rest != nil else { return nil }
        // "Get rid of the dentist one please", "move it to the same time as the dentist call": so is this, whether that is on the list or not.
        if Self.listOrder.matches(HealthSpeech.plain(raw)) { return nil }
        if let r = await appointment(raw) { return r }
        // "Book the dentist for Friday at 11": an order, and `Errand` keeps its private word from the model. Whatever is told besides makes it none.
        if kind == .remark, Self.errand.matches(HealthSpeech.plain(raw)), await suite.isListTalk(raw) { return nil }
        // "My doctor is on holiday next week" reads like an errand and is none; only a reminder it names makes it one.
        if kind == .remark, part != nil { guard ListTalk.about(raw, (try? await runtime.store.openTasks()) ?? []) == nil else { return nil } } else if await suite.isListTalk(raw) { return nil }
        // A follow-up belongs to the talk it goes on with.
        guard kind != .report, part != nil || kind == .question && !isOrder(raw) || HealthSpeech.sinks(raw), !(ServiceAsk.goesOn(raw) && !services.thread.recent(now: runtime.clock.now(), turn: turn).isEmpty) else { return nil }
        guard !locked else { return RoutedReply(lines: [Self.unlock], privateInput: true) }
        // An order beside it is carried out by whoever does that; the rest is one matter and gets one answer.
        if let part, let rest = part.rest, isOrder(rest) {
            var r = RoutedReply(lines: [await services.word(part.health) ?? (kind == .question ? Self.mayNot : Self.heardOnly)], privateInput: true, modelWritten: true)
            r.rest = rest
            return r
        }
        let isHealth = part != nil || ServicesRouter.medical(raw)
        if var r = await services.advise(.wellbeing, named ?? raw, health: isHealth) {
            // The model was too slow: that a program does not run is no reply to a feeling.
            if kind != .question, !r.modelWritten, let l = r.lines.last, l.hasPrefix(ServicesRouter.closed(.wellbeing)) {
                let kind = kind == .feeling ? Self.heard : Self.heardOnly
                r.lines[r.lines.count - 1] = kind
                if let t = AdviceTurn.current, t.handed?.rest == l { t.handed = (kind, false) }
            }
            return r
        }
        // Whoever answers personal sentences does so for one without health in it.
        guard isHealth else { return nil }
        if !services.coachesHealth { return RoutedReply(lines: [kind == .question ? Self.mayNot : Self.heardOnly], privateInput: true) }
        return kind == .question ? services.down(.wellbeing) : RoutedReply(lines: [kind == .feeling ? Self.heard : Self.heardOnly], privateInput: true)
    }

    /// "Ask Wellbeing about my blood pressure."
    private static func asksByName(_ raw: String) -> String? { if case .advice(.wellbeing, let q, true)? = ServiceAsk.parse(raw) { q } else { nil } }
    /// Crises and emergencies have their card, and what the rules of Vitalis stop is Vitalis' (`VerdictFirst`), a change of a medicine too.
    private func isCalm(_ raw: String, _ rules: SafetyResult?) -> Bool {
        guard services.isCalm(raw), TurnWiring.safety(on: runtime)?.keepsFromModel != true, let rules else { return false }
        if HealthSpeech.isWarnedAbout(rules) { return false }
        return !rules.blocked
    }
    /// The rules of Vitalis call every "take 2 tablets" a dose, because advice may not have one in it. The user's own reminder with one or two is held
    /// against the same rules without that number: whatever else they stop in the sentence stays stopped.
    private func isCalmOrder(_ raw: String, _ rules: SafetyResult?) async -> Bool {
        guard let rules, rules.blocked, rules.category == "med_change", Self.counted.matches(raw) else { return isCalm(raw, rules) }
        return isCalm(raw, try? await TurnGate.vitalis.check(Self.counted.removing(from: raw, with: "take my "), phase: .input))
    }
    private func isOrder(_ s: String) -> Bool {
        HealthSpeech.isOrder(s) || FallbackParser(resolver: TimeResolver(timeZone: runtime.options.timeZone)).parse(s, now: runtime.clock.now()).contains { $0.op != .chat }
    }

    // MARK: medicines

    private static let medicines = Rx(#"\b(?:meds?|medicines?|medications?|tablets?|pills?|capsules?|insulin|inhalers?|syrups?|injections?|vitamins?|supplements?|melatonin|creatine|magnesium|probiotics?|multivitamins?|antibiotics?|antihistamines?|antidepressants?|antacids?|pain ?killers?|laxatives?|steroids?|doses?|dosage|overdos\w*|crocin|dolo|combiflam|disprin|paracetamol|acetaminophen|tylenol|ibuprofen|advil|brufen|aspirin|cetirizine|allegra|omeprazole|pantoprazole|\w{3,}(?:cillin|mycin|statin|sartan|prazole|oxetine|formin|olol|azepam|pril|codone|profen)|sertraline|levothyroxine|thyroxine|warfarin|prednisolone|dawa+i?(?:ya+n?)?|davai|goliya+n?|goli)\b|\btake (?:something|anything) (?:for|against)\b"#)
    private static let device = Rx(#"\b(?:ipad|samsung|galaxy tab|android|drawing|graphics|wacom|kindle) tablets?\b|\btablets? (?:or|and|vs|versus) (?:a |an )?(?:laptop|phone|ipad)\b|\bprice\b|\bhow much (?:do|does|did|is|are|was|were) .*\bcost"#)
    /// "Should I take it", "can I have two": of whatever medicine was named just before.
    private static let dose = Rx(#"\b(?:take|taking|skip|stop|have|double|le|lu+|lo+n) (?:it|them|that|this|one|two|three|another|both|more|less|half)\b|\b(?:lo+n|lu+n?|le lo+n)\b"#)
    private static let noName: Set<String> = ["vitamin", "vitamins", "tablet", "tablets", "capsule", "capsules", "syrup", "pill", "pills", "medicine", "supplement", "with", "drops", "daily", "forte", "plus"]

    private static func words(_ s: String) -> [String] { s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init) }
    static func names(_ medicine: String, in raw: String) -> Bool {
        let said = words(raw)
        return words(medicine).contains { t in
            guard !noName.contains(t), Int(t) == nil else { return false }
            if t.count >= 4 { return said.contains(t) }
            return said.indices.contains { i in i > 0 && said[i - 1] == "vitamin" && (said[i] == t || t.hasPrefix(said[i]) && t.dropFirst(said[i].count).allSatisfy(\.isNumber)) } || t.count > 1 && said.contains(t)
        }
    }
    static func namesMedicine(_ raw: String) -> Bool { medicines.matches(raw) && !device.matches(raw) }
    private static func isMedicine(_ raw: String, _ log: VitalisLog.Records?) -> Bool {
        medicines.matches(raw) && !device.matches(raw) || log?.medicines.contains { names($0.name, in: raw) } == true
    }
    private func records() -> VitalisLog.Records? { if case .records(let r) = VitalisLog(path: VitalisLog.path(on: runtime)).read() { r } else { nil } }

    /// What is on record and whom to ask. Code words all of it: no yes, no no, and no dose.
    private func medicine(_ raw: String, reported: HealthClauses.Split?, _ log: VitalisLog.Records?) async -> RoutedReply {
        var facts: [String] = []
        if !HealthSpeech.isAboutSomebodyElse(raw) {
            if let log { facts = Self.onRecord(raw, log, now: runtime.clock.now(), zone: runtime.options.timeZone) } else { facts = [Self.hardlyKnown] }
        }
        let lines = facts + [Self.ask]
        if let reported {
            let v = await suite.propose(reported.health)
            // Vitalis answered with its safety text: nothing else counts now.
            guard let l = v.lines.first, [SuiteRouter.handedOver, SuiteRouter.unreachable].contains(l) else { return v }
            if l == SuiteRouter.handedOver { TurnWiring.elsewhere(on: runtime)?.note { LastElsewhere.vitalis } }
            return shown(lines + [l == SuiteRouter.handedOver ? ServicesRouter.hasIt : ServicesRouter.hasNot], hasFacts: !facts.isEmpty)
        }
        return shown(lines, hasFacts: !facts.isEmpty)
    }
    /// A spoken turn hears the records only while health may be read out.
    private func shown(_ lines: [String], hasFacts: Bool) -> RoutedReply {
        guard hasFacts, !services.switches().speaksHealth else { return RoutedReply(lines: lines, privateInput: true) }
        if let report = TurnReport.current {
            if !report.typed { report.whole = lines.joined(separator: "\n"); report.only = ServicesRouter.onScreen }
        } else if TurnChannel.current != .typed { return RoutedReply(lines: [ServicesRouter.onScreen], privateInput: true) }
        return RoutedReply(lines: lines, privateInput: true)
    }
    static func onRecord(_ raw: String, _ log: VitalisLog.Records, now: Date, zone: TimeZone) -> [String] {
        func isOf(_ e: VitalisLog.Entry, _ name: String) -> Bool { names(name, in: (e.fields["name"] ?? "") + " " + e.text) }
        func last(_ of: (VitalisLog.Entry) -> Bool) -> String? {
            log.entries.first { $0.kind == "medication_taken" && $0.at <= now && of($0) }.map { "The last entry of it is from \(Voice.describe($0.at, now: now, timeZone: zone))." }
        }
        let hits = log.medicines.filter { names($0.name, in: raw) }
        if let m = hits.first {
            let when = m.schedule + (m.times.isEmpty ? "" : (m.schedule.isEmpty ? "" : " ") + "at " + m.times.joined(separator: " and "))
            return ["Your list in Vitalis has \(m.name)\(when.isEmpty ? "" : " " + when).", last { isOf($0, m.name) } ?? "No entry says that you took it lately."]
        }
        if generic.matches(raw) {
            guard !log.medicines.isEmpty else { return ["There is no medicine on your list in Vitalis."] }
            let l = log.medicines.prefix(4).map { $0.name + ($0.times.isEmpty ? "" : " at " + $0.times.joined(separator: " and ")) }
            return ["Your list in Vitalis has \(l.joined(separator: ", "))\(log.medicines.count > 4 ? ", and \(log.medicines.count - 4) more" : "")."]
        }
        return ["That is not on your list in Vitalis."]
    }
    private static let generic = Rx(#"\b(?:my|the|any|all) (?:\w+ )?(?:meds?|medicines?|medications?|tablets?|pills?|doses?|supplements?)\b|\bdawa+i?\b|\bgoli"#)

    // MARK: reminders

    /// The whole sentence is an order about one thing on the list, called by the kind of thing it is. "Get rid of my headache" is none.
    private static let listOrder = Rx(#"^(?:get rid of|scrap|bin|drop|cancel|clear|erase|scratch|take off) (?:the|my|that|this) (?:[\p{L}'-]+ ){1,4}?(?:one|reminder|task|appointment|visit|call|booking)(?: (?:off|from) (?:my|the) list)?(?:,? please)?[.!]*$|^(?:move|shift|push|put|set|make|change|reschedule) [^,;.?]*,? ?(?:(?:to|for|at) )?(?:the )?same (?:time|hour) as (?:the|my) [\p{L}' -]+[.!]*$"#)
    private static let errand = Rx(#"^(?:book|schedule|reschedule|arrange|confirm|call|ring|phone|visit|pay|collect|pick up|buy|get|order|bring|fetch|refill|renew|send|e-?mail|message|text|ask) "#)
    /// One or two tablets, as a label says. Any other amount in the title still stops it.
    private static let usual = Rx(#"^take (?:1|2|one|two) (?:of my )?(?=(?:tablets?|pills?|capsules?)\b)"#)
    private static let counted = Rx(#"\btake (?:1|2|one|two) (?:of my )?(?=(?:tablets?|pills?|capsules?)\b)"#)
    private static let beside = Rx(#"[,;?]|:(?!\d)|(?<!m)[.!] +\S|\b(?:and|then|also|but|so|because|since|if|or|unless|until|till|never|not|stop|skip|instead)\b|n't\b"#)
    /// More than one, or any amount: how much is right is not for this rule, and it may be a warning.
    private static let amount = Rx(#"(?<![a-z])\d|\b(?:all|every|extra|double|triple|more|less|fewer|half|too|whole|entire|full|many|lots?|bottles?|strips?|packs?|packets?|box(?:es)?|handful|two|three|four|five|six|seven|eight|nine|ten|\w+teen|\w+ty|dozen|hundred|overdos\w*)\b"#)
    private static let takes = Rx(#"^(?:take|have|use) (?:(?:my|our|the|a|an|one|some) )?(.+?)(?: (?:with|after|before) (?:some |a |my )?(?:food|water|milk|breakfast|lunch|dinner|meals?|bed))?$"#)
    private static let takesHindi = Rx(#"^(?:(?:mujhe|meri|mera|apni|apna) )*((?:\S+ ){0,2}?\S+) (?:le|kha)n[aei](?: (?:hai|ka|ki))?$"#)
    private static let hinglishVisit = Rx(#"\b(?:doctor|dr|dentist|physio(?:therapist)?|clinic|hospital|check-?up|blood test)\b.*\b(?:jaa?na|dikhana|dikhane|milna|karwana|appointment) (?:hai|he|h)\b"#)
    private static let notHinglishVisit = Rx(#"\?|\b(?:kya|kab|nahi+n?|mat|na|agar|if|jab|toh?|tha|thi|the|gaya|gayi|chahiye|shayad|maybe|har|roz\w*|every|aur|and|lekin|but|ya|or|kyu\w*|phir|warna)\b"#)

    /// "Remind me to take my medicine at 9" and "kal doctor ke paas jaana hai 5 baje": something to do, and nothing to log. It goes on the list by the
    /// rules, like an appointment. No model reads the title, and what is told besides leaves the sentence to Vitalis, as before.
    private func reminder(_ raw: String, _ log: VitalisLog.Records?, _ rules: SafetyResult?) async -> RoutedReply? {
        let said = HealthSpeech.plain(raw).trimmingCharacters(in: CharacterSet(charactersIn: " .!")), now = runtime.clock.now(), zone = runtime.options.timeZone
        var title = "", due: Date?, text: String?, repeats: String?, words = raw
        // "I have a flight at 6 and I am not ready, remind me at 4": the order is carried out, and the feeling is kept nowhere.
        if let i = FallbackParser(resolver: TimeResolver(timeZone: zone)).remindBehindFeeling(said)?.first, let t = i.title, !HealthClauses.matches(t), !HealthCue.matches(t) {
            title = t; text = i.when?.text; words = "\(t) \(text ?? "")".trimmingCharacters(in: .whitespaces)
            if let w = text { guard let d = TimeResolver(timeZone: zone).resolve(w, now: now, in: w)?.date else { return nil }; due = d }
        }
        let isVisit = Self.hinglishVisit.matches(said) && !Self.notHinglishVisit.matches(said)
        func isTaking(_ t: String) -> Bool {
            guard let what = Self.takes.groups(t)?[1] ?? Self.takesHindi.groups(t)?[1], what.split(separator: " ").count <= 4 else { return false }
            return Self.isMedicine(what, log)
        }
        // "Remind me about the scan for my knee tomorrow at 4": the same errand without the knee, in the title and in what is kept with it.
        if title.isEmpty, HealthSpeech.isOrder(said), !HealthSpeech.isQuestion(raw), let bare = Self.withoutPart(said), !Self.beside.matches(bare),
           case let l = FallbackParser(resolver: TimeResolver(timeZone: zone)).parse(bare, now: now), l.count == 1, let i = l.first, i.op == .add, i.recurrence == nil, let t = i.title, Self.pictured.matches(t),
           let w = i.when?.text, let d = TimeResolver(timeZone: zone).resolve(w, now: now, in: bare)?.date, d > now { title = Self.leadIn.removing(from: t); text = w; due = d; words = "\(title) \(w)" }
        if !title.isEmpty {} else if HealthSpeech.isOrder(said), !Self.beside.matches(said) {
            let resolver = TimeResolver(timeZone: zone), l = FallbackParser(resolver: resolver).parse(said, now: now)
            if l.count == 1, let i = l.first, i.op == .add, let t = i.title, isTaking(t) {
                title = t; text = i.when?.text
                if let w = text { guard let d = resolver.resolve(w, now: now, in: said)?.date else { return nil }; due = d }
                if let spec = i.recurrence {
                    guard let rec = Recurrence(spec: spec) else { return nil }
                    repeats = spec.hasPrefix("every:") ? spec : spec.split(separator: ":").first.map(String.init)
                    // The day is in the spec alone, and a list of days cannot be kept that way.
                    if case .weekly(let days) = rec, days.count > 1 { return nil }
                    if spec.contains(":"), !spec.hasPrefix("every:") {
                        guard let d = rec.firstOccurrence(onOrAfter: due ?? resolver.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: now) ?? now, calendar: resolver.calendar) else { return nil }
                        due = d
                    }
                }
            } else if let f = HinglishReminder.parse(said, now: now, timeZone: zone), let d = f.due, d > now, isTaking(f.title) || isVisit && Self.carer.matches(f.title) { title = f.title; due = d }
        } else if isVisit, !Self.beside.matches(said),
                  // The shared rules read the time of a reminder only.
                  let f = HinglishReminder.parse(said + " yaad dila dena", now: now, timeZone: zone), let d = f.due, d > now, Self.names.matches(f.title) || Self.carer.matches(f.title) { title = f.title; due = d }
        guard !title.isEmpty, title.split(separator: " ").count <= 10, !Self.amount.matches(Self.usual.removing(from: title, with: "take ")), !Self.usual.matches(title) || repeats?.hasPrefix("every:") != true, await isCalmOrder(raw, rules), !(await door.state()).killSwitch else { return nil }
        let r = await runtime.pipeline.addTask(title.prefix(1).uppercased() + title.dropFirst(), due: due, dueText: text, by: false, repeats: repeats, words: words)
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        // Aloud the name of it is said only where health may be heard: not on a locked Mac, and not with that switch off.
        let isLocked = await door.state().locked == true, isOpen = TurnChannel.current == .typed || services.switches().speaksHealth && !isLocked
        let kind = r.outcomes.first?.kind, quiet = kind == .added ? Self.isSet + (due.map { " " + Voice.describe($0, now: now, timeZone: zone) } ?? "") + "." : Self.isThere
        var x = RoutedReply(lines: r.lines, privateInput: true); x.outcomes = r.outcomes
        if !isOpen, kind == .added || kind == .duplicate { x.lines = [quiet]; x.outcomes[0].line = quiet }
        return x
    }
    static let isSet = "Your reminder is set", isThere = "That is on your list already."
    private static let carer = Rx(#"\b(?:doctor|dr|dentist|physio\w*|clinic|hospital)\b"#)

    // MARK: values

    private static let value = Rx(#"\bmy (?:last |latest )?(blood pressure|bp|blood sugar|glucose|weight|heart rate|pulse|oxygen|cholesterol|hba1c)\b"#)
    private static let verdict = Rx(#"\b(?:normal|safe|ok|okay|fine|high|low|good|bad|dangerous|healthy|worr\w+)\b"#)
    static let level = "Whether that is good for you is for your doctor to say."
    /// "Is my blood pressure normal": the last value, by code, and no verdict.
    private func level(_ raw: String, _ log: VitalisLog.Records?) -> RoutedReply? {
        guard let log, HealthSpeech.isQuestion(raw), Self.verdict.matches(raw), !HealthSpeech.isAboutSomebodyElse(raw), let what = Self.value.groups(raw)?[1], let ask = HealthAsk.parse("what was my last \(what)") else { return nil }
        return shown([HealthAnswer.make(ask, log, now: runtime.clock.now(), zone: runtime.options.timeZone).said, Self.level], hasFacts: true)
    }

    // MARK: appointments

    private static let whose = Rx(#"^(?:my )?(\p{L}+) has (?:an?|the|his|her|their) (.+)$"#)
    private static let names = Rx(#"\b(?:appointments?|visit|check-?up|consultation|session|scan|x-?ray|mri|ultrasound|surgery|blood test|vaccination|therapy|physio|dentist|doctor)\b"#)
    private static let has = Rx(#"^(?:(?:i|we)(?:'ve got| have got| have|'ve| got| am having|'m having)|there(?:'s| is))? ?(?:(?:my|our|a|an|the)\b)? ?"#), ends = Rx(#"(?: (?:is|are|on|at|for|scheduled|booked|fixed|set))+$"#)
    /// A bare "doctor" is an appointment only with the time right behind it: "my doctor is on holiday next week" is none.
    private static let bare = Rx(#"\b(?:doctor|dentist|physio|therapy)(?:'s)? (?:is )?(?:at \d|on the \d|today|tomorrow|tonight|(?:(?:on|next|this) )?(?:mon|tues|wednes|thurs|fri|satur|sun)day\b)"#), noun = Rx(#"\b(?:appointments?|visit|check-?up|consultation|session|scan|x-?ray|mri|ultrasound|surgery|blood test|vaccination)\b"#)
    private static func isVisit(_ t: String) -> Bool { told.matches(t) && !unsure.matches(t) && (noun.matches(t) || bare.matches(t)) }
    private static let told = Rx(#"^(?:(?:i|we)(?:'ve got| have got| have|'ve| got| am having|'m having)|there(?:'s| is)|(?:my )?\p{L}+ has (?:an?|the|his|her|their)\b|(?:my|a|an|the|next)\b|(?:doctor|dentist|physio|dental|medical|health|eye|clinic|hospital|therapy|blood test|check-?up)\b)"#), unsure = Rx(#"\b(?:every|not|no|never|cancel\w*|missed|skipped|was|had|if|maybe|might)\b"#)
    private static let kinds = Rx(#"\b(doctor|dentist|physio|therapy|blood test|check-?up|scan|eye)"#)
    /// "When is my doctor appointment": it may be on the list here, in Vitalis or in both. nil: none is on the list, and the log alone has the answer.
    private func visits(_ raw: String, _ log: VitalisLog.Records) async -> RoutedReply? {
        let now = runtime.clock.now(), kind = Self.kinds.groups(raw)?[1]?.lowercased()
        let here = ((try? await runtime.store.openTasks()) ?? []).compactMap { t in t.due.flatMap { $0 > now && Self.names.matches(t.title) ? (title: t.title, at: $0) : nil } }
        let all = (here + log.visits.filter { $0.at > now }.map { (title: $0.title, at: $0.at) }).sorted { $0.at < $1.at }, same = all.filter { x in kind.map { x.title.lowercased().contains($0) } ?? false }
        guard !here.isEmpty, let l = Optional(same.isEmpty ? all : same), let f = l.first else { return nil }
        func when(_ d: Date) -> String { Voice.describe(d, now: now, timeZone: runtime.options.timeZone) }
        return shown(["Your next \(same.isEmpty ? "appointment" : "one") is \(f.title), \(when(f.at))." + (l.count > 1 ? " After that, \(l[1].title), \(when(l[1].at))." : "")], hasFacts: true)
    }
    private static let limb = #"(?:head|brain|back|spine|neck|shoulders?|knees?|legs?|arms?|feet|foot|ankles?|heels?|thighs?|hips?|wrists?|elbows?|hands?|fingers?|toes?|chest|lungs?|heart|stomach|tummy|belly|abdomen|abdominal|liver|kidneys?|pelvi[sc]|breasts?|throat|nose|ears?|jaw|skin|prostate|thyroid)"#
    private static let side = #"(?:(?:my|the|our|both|his|her) )?(?:(?:left|right|lower|upper) )?"#, imaging = #"(?:scan|x-?ray|mri|ultrasound|surgery|appointments?|check-?up|consultation)"#
    /// "For my knee", "of the left shoulder", "knee scan": where it hurts is told, and is not for the list.
    private static let partBehind = Rx(#"[ ,]+(?:for|of|on|about) "# + side + limb + #"(?: and "# + side + limb + #")*(?= *(?:$|[,.;!]|(?:today|tomorrow|tonight|on|at|next|this|with|(?:mon|tues|wednes|thurs|fri|satur|sun)day)\b))"#)
    private static let partBefore = Rx(#"\b(?:(?:left|right|lower|upper) )?"# + limb + " (?=" + imaging + #"\b)"#), pictured = Rx(#"\b"# + imaging + #"\b"#), startsSo = Rx("^" + imaging + #"\b"#)
    private static let leadIn = Rx(#"^(?:(?:of|about|for) )?(?:(?:my|our|an?|the) )?"#)
    /// The sentence without the part of the body its appointment is for. nil: it names none.
    private static func withoutPart(_ s: String) -> String? {
        guard pictured.matches(s) else { return nil }
        let x = partBefore.removing(from: partBehind.removing(from: s)).split(separator: " ").joined(separator: " ")
        return x == s ? nil : x
    }
    private static let changed = Rx(#"\b(?:is|was|got|has been|been|'s|are) (?:now |been |all )?off\b|\bcalled off\b|\b(?:postponed|cancell?ed|rescheduled|preponed|shifted|moved|pushed|delayed|not happening|no longer)\b"#)
    /// "No dentist appointment tomorrow at 5 anymore"
    private static let noVisit = Rx(#"^(?:(?:there(?:'s| is)|(?:i|we)(?:'ve got| have got| have)) )?no (?:\p{L}+ ){0,2}?(?:appointments?|visit|check-?up|consultation)\b"#)
    private static let reason = Rx(#" (?:about|regarding|concerning|for|because|since|due to|over|as|to (?:check|see|discuss|talk|get|look)|is|are|was|it|which|where) ?.*$| (?:about|regarding|for|because)$"#)
    static let isOff = "Then I set nothing for it. If it is on your list, tell me to delete it or to move it."
    /// "I have a doctor appointment tomorrow at 5": nothing to log. It goes on the list like every other appointment, by the rules, and no model reads its title.
    private func appointment(_ raw: String) async -> RoutedReply? {
        let zone = runtime.options.timeZone, now = runtime.clock.now(), resolver = TimeResolver(timeZone: zone)
        let plain = HealthSpeech.plain(raw)
        // "No dentist appointment tomorrow anymore" sets nothing.
        if Self.noVisit.matches(plain), !HealthSpeech.isQuestion(raw), resolver.extract(from: plain).whenText != nil { return RoutedReply(lines: [Self.isOff], privateInput: true) }
        let bare = Self.withoutPart(plain), text = bare ?? plain
        guard HealthClauses.split(raw) != nil || bare != nil, Self.isVisit(text) || bare != nil && Self.startsSo.matches(text) && !Self.unsure.matches(text), !HealthSpeech.isQuestion(raw), !HealthSpeech.isOrder(raw) else { return nil }
        let said = resolver.extract(from: text)
        // "... is off", "... got moved to Friday": the day in it is the old one.
        if Self.changed.matches(text) { return RoutedReply(lines: [Self.isOff], privateInput: true) }
        guard let when = said.whenText, let d = resolver.resolve(when, now: now)?.date, d > now,
              // With a report beside it ("and I have a fever") Vitalis has the sentence, as before.
              HealthSpeech.parts(text).filter({ !Self.isVisit($0) && !(bare != nil && Self.startsSo.matches($0)) }).allSatisfy({ HealthClauses.split($0) == nil || HealthSpeech.isFeeling($0) }) else { return nil }
        var name = Self.ends.removing(from: Self.has.removing(from: HealthSpeech.parts(said.rest).first(where: Self.names.matches) ?? "")).trimmingCharacters(in: CharacterSet(charactersIn: " .,!"))
        // What it is about is told, and is not for the list: only the appointment is.
        name = Self.ends.removing(from: Self.reason.removing(from: name)).trimmingCharacters(in: CharacterSet(charactersIn: " .,!"))
        guard !name.isEmpty, name.split(separator: " ").count <= 8 else { return nil }
        // "Ananya has a doctor appointment": whose it is belongs to the title.
        if let g = Self.whose.groups(name), let who = g[1], let what = g[2] { name = "\(who)'s \(what)" }
        let title = name.prefix(1).uppercased() + name.dropFirst()
        let r = await runtime.pipeline.addTask(title, due: d, dueText: when, by: false, repeats: nil, words: "\(title) \(when)")
        for id in r.clearedTaskIds { await runtime.sink.clear(taskId: id) }
        var x = RoutedReply(lines: r.lines, privateInput: true); x.outcomes = r.outcomes
        return x
    }
}

extension HealthSpeech {
    private static let somebody = Rx(#"\b(?:my|our) (?:[a-z]+ )?(?:mother|mom|mum|mummy|father|dad|papa|parents?|wife|husband|partner|girlfriend|boyfriend|son|daughter|kids?|child(?:ren)?|baby|brother|sister|friends?|colleague|boss|grand\w+|uncle|aunt|cousin|neighbou?r|dog|cat)\b|\b(?:he|she|him|they)\b"#)
    static func isAboutSomebodyElse(_ raw: String) -> Bool { somebody.matches(raw) }
}

/// The model that picks who answers knows no switch and may call a question a note. A question or a feeling is answered, or left to Jarvis.
struct NoNotePicker: ServicePicking {
    let picker: any ServicePicking, coachesHealth: @Sendable () -> Bool
    func pick(_ sentence: String) async -> ServiceChoice? {
        let c = await picker.pick(sentence)
        guard c == .both || c == .vitalis, await HealthSpeech.staysOut(sentence) else { return c }
        return coachesHealth() ? .wellbeing : .jarvis
    }
}
