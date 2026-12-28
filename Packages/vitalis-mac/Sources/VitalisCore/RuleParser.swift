import Foundation

/// What a sentence seems to say, before the user confirms anything. Values are copied as stated; nothing is interpreted.
public struct Draft: Equatable, Sendable {
    public var target: ProposalTarget
    public var entryKind: EntryKind?
    public var fields: [String: String]
    public var value: Double?
    public var unit: String?
    public var clause: String
    public var future: Bool
    public init(target: ProposalTarget = .entry, entryKind: EntryKind? = nil, fields: [String: String] = [:], value: Double? = nil, unit: String? = nil, clause: String, future: Bool = false) {
        self.target = target; self.entryKind = entryKind; self.fields = fields; self.value = value; self.unit = unit; self.clause = clause; self.future = future
    }
}

public enum RuleParser {
    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    static func first(_ r: NSRegularExpression, in s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
    }
    static func num(_ s: String?) -> Double? { s.flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } }

    static let bp = rx(#"\b(?:bp|blood pressure)\b[^\d]{0,12}(\d{2,3})\s*(?:/|over)\s*(\d{2,3})"#)
    static let weight = rx(#"\b(?:weigh(?:t|ed|s)?|weight)\b[^\d]{0,12}(\d{2,3}(?:[.,]\d)?)\s*(kgs?|kilos?|lbs?|pounds?)?"#)
    static let temp = rx(#"\b(?:temp(?:erature)?)\b[^\d]{0,12}(\d{2,3}(?:[.,]\d)?)\s*(?:°|degrees?)?\s*(c|f|celsius|fahrenheit)?\b"#)
    static let pulse = rx(#"\b(?:heart rate|pulse|hr)\b[^\d]{0,12}(\d{2,3})\b"#)
    static let glucose = rx(#"\b(?:blood sugar|blood glucose|glucose|sugar)\b[^\d]{0,12}(\d{1,3}(?:[.,]\d)?)\s*(mg/dl|mmol/l)?"#)
    static let spo2 = rx(#"\b(?:spo2|o2 sat(?:uration)?|oxygen(?: level| saturation)?)\b[^\d]{0,12}(\d{2,3})\s*%?"#)
    static let sleepHours = rx(#"\bslept\b[^\d]{0,15}(\d{1,2}(?:[.,]\d)?)\s*(?:hours?|hrs?|h)\b|\b(\d{1,2}(?:[.,]\d)?)\s*(?:hours?|hrs?|h)\s+of\s+sleep\b|\bsleep\b[^\d]{0,12}(\d{1,2}(?:[.,]\d)?)\s*(?:hours?|hrs?|h)\b"#)
    static let sleepRange = rx(#"\bslept\s+from\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\s+(?:to|till|until)\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?"#)
    static let moodNumber = rx(#"\bmood\b[^\d]{0,10}(\d)\s*(?:/|out of)\s*5"#)
    static let moodWords = rx(#"\b(?:feeling|felt|mood is|mood was|i am|i'm|im)\s+(?:so |very |really |a bit |kind of |pretty )?(low|down|sad|anxious|stressed|irritable|calm|happy|great|good|okay|ok|fine|tired|exhausted|energetic|restless|content|upset|angry|worried)\b"#)
    static let severity = rx(#"\b(\d{1,2})\s*(?:/|out of)\s*10\b"#)
    static let symptoms = ["headache", "migraine", "nausea", "vomiting", "cough", "fever", "sore throat", "back pain", "stomach ache", "stomachache", "stomach pain",
                           "dizziness", "dizzy", "fatigue", "cramps", "cramp", "rash", "heartburn", "bloating", "diarrhoea", "diarrhea", "constipation", "chest pain",
                           "knee pain", "neck pain", "joint pain", "shoulder pain", "toothache", "congestion", "runny nose", "sneezing", "itching", "insomnia",
                           "palpitations", "shortness of breath", "chills", "body ache", "cold", "flu"]
    static let symptomRx = rx(#"\b(?:"# + symptoms.sorted { $0.count > $1.count }.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|") + #")\b"#)
    static let hurts = rx(#"\bmy\s+([a-z]+(?: [a-z]+)?)\s+(?:hurts?|aches?|is sore|is hurting|is paining)\b"#)
    static let tookMed = rx(#"\b(?:took|taken|popped|swallowed|had my|had a dose of)\s+(?:my\s+|a\s+|an\s+|the\s+|some\s+)?([^,.;]+)"#)
    static let doseRx = rx(#"\b\d+(?:[.,]\d+)?\s*(?:mg|mcg|µg|g|ml|iu|units?|tablets?|tabs?|pills?|capsules?|caps?|drops?|puffs?)\b"#)
    static let timeTail = rx(#"\s+(?:at|this|yesterday|today|last|for|with|after|before|around|about|in the|on|because|since|when)\b.*$"#)
    static let startedMed = rx(#"\b(?:started|prescribed|am on|am taking|now on|began|beginning|starting|i take)\s+(?:me\s+|taking\s+)?([^,.;]+)"#)
    static let meal = rx(#"\b(?:ate|eaten|eating|had)\s+(?!a dose|my (?:meds|medicine|tablet|pill)|an? (?:headache|cold|fever|cough|flu|rash)|a (?:good|bad|rough|great|long|busy|nap|chat|call|meeting|shower|word))([^,.;]+)"#)
    static let mealSlot = rx(#"\bfor\s+(breakfast|lunch|dinner|supper|a snack|snack|brunch)\b"#)
    static let slotFirst = rx(#"\b(?:breakfast|lunch|dinner|supper|snack)\s+(?:was|is)\s+([^,.;]+)"#)
    static let activity = rx(#"\b(ran|run|running|walked|walk|walking|jogged|jogging|cycled|cycling|biked|swam|swimming|gym|yoga|workout|worked out|pilates|hiked|hiking|played (?:tennis|football|cricket|badminton|basketball)|stretched|lifted weights)\b"#)
    static let duration = rx(#"\b(\d{1,3}(?:[.,]\d)?)\s*(min(?:ute)?s?|hours?|hrs?)\b"#)
    static let distance = rx(#"\b(\d{1,3}(?:[.,]\d+)?k?)\s*(km|kms|kilometres|kilometers|miles?|mi|steps)\b"#)
    /// "A 5k": a run without the word run. 5k is also money and a dose, so it needs a word that says it was covered, and no word of those.
    static let kRun = rx(#"\b(?:for|did|done|ran|run|jogged|walked|finished|completed|managed)\s+(?:(?:a|an|my|the|another|first|quick|slow|easy|morning|evening)\s+){0,3}(\d{1,2}(?:[.,]\d)?)\s?k\b(?!\s*steps)|\b(\d{1,2}(?:[.,]\d)?)\s?k\s+(?:run|jog|walk|today|yesterday|this (?:morning|evening|afternoon)|in \d)"#)
    static let notARun = rx(#"\b(?:paid|pay|spent|cost|costs|bill|fees?|price|rupees?|rs|inr|usd|dollars|loan|salary|iu|mg|mcg|took|calories|words|users|followers)\b|[₹$€£]"#)
    /// Said of an activity that did not happen, or has not yet: in front of it, or behind it. "No headache after yoga" is about the headache.
    static let notDoneBefore = rx(#"\b(?:skip\w*|miss(?:ed|ing)?|no|not|never|without|\w+n't|cannot|instead of|too \w+ (?:for|to)|should have|should've|meant to|wanted to|want to|forgot\w*|cancel\w*|avoid\w*|bunk\w*|stopped|quit|need to|have to|will|i'll|going to (?!the |my |a )|gonna|plan\w* to)\b(?:(?!\b(?:after|before|during|since|because|from)\b).){0,40}$"#)
    static let notDoneAfter = rx(#"^.{0,40}?\b(?:nahi+n?|nhi|mat|skip\w*|miss(?:ed)?|cancel\w*|chh?oot\w*|chh?od\w*|tomorrow|(?:kar|ja|jaa)na (?:hai|h|tha))\b"#)
    static let joints = rx(#",\s+|\s+(?:and|but|then|aur|lekin|par|phir)\s+"#)
    /// "..., 5 km, 30 minutes": numbers that belong to what stands before them.
    static let onlyNumbers = rx(#"^(?:(?:about|around|for|in|of)\s+)*\d+(?:[.,]\d+)?\s*(?:km|kms|kilomet\w*|miles?|mi|steps|min(?:ute)?s?|hours?|hrs?)\b(?:\s+(?:in|of)?\s*\d+\s*(?:min(?:ute)?s?|hours?|hrs?))?$"#)
    static let appointmentWords = rx(#"\b(appointment|appt|check-?up|dentist|doctor|dr\.?\s+\w+|physio(?:therapist)?|therapist|dermatologist|cardiologist|optician|scan|mri|x-?ray|blood test|follow-?up|vaccination|vaccine|consultation|surgery)\b"#)
    static let futureCue = rx(#"\b(?:have|got|booked|book|scheduled|schedule|there is|there's|going to|next|tomorrow|upcoming|set up|fix(?:ed)?|remind)\b"#)
    static let pastCue = rx(#"\b(?:went|visited|saw|had|was at|attended|came back from|returned from)\b"#)
    static let labNames = ["hba1c", "ldl", "hdl", "cholesterol", "triglycerides", "creatinine", "tsh", "vitamin d", "vitamin b12", "b12", "hemoglobin", "haemoglobin", "ferritin", "uric acid", "urea", "egfr", "alt", "ast", "t3", "t4", "psa", "platelets", "wbc", "rbc", "fasting glucose", "fasting sugar", "pp sugar"]
    static let labRx = rx(#"\b("# + labNames.sorted { $0.count > $1.count }.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|") + #")\b\s*(?:level|result|was|is|came (?:back )?(?:as|at)|:|=)?\s*([<>]=?)?\s*(\d+(?:[.,]\d+)?)\s*(%|mg/dl|mmol/l|ng/ml|pg/ml|iu/l|u/l|g/dl|miu/l|µiu/ml|uiu/ml|mmol/mol|ml/min)?"#)

    /// Splits a message into clauses and extracts at most one draft per pattern per clause. Out-of-range numbers are not drafted at all.
    public static func parse(_ text: String) -> [Draft] {
        var out: [Draft] = []
        // A full stop between two digits is a decimal point, not the end of a clause.
        let protected = text.replacingOccurrences(of: #"(\d)\.(\d)"#, with: "$1\u{1}$2", options: .regularExpression)
        let clauses = protected.replacingOccurrences(of: "\n", with: ". ").split(whereSeparator: { ".;!?".contains($0) })
            .map { String($0).replacingOccurrences(of: "\u{1}", with: ".").trimmed }.filter { !$0.isEmpty }
        for said in clauses {
            let c = SpokenNumbers.digits(in: said)
            var found: [Draft] = []
            func add(_ d: Draft) { found.append(d) }
            let lower = c.lowercased()

            if let g = first(bp, in: c), let s = num(g[1]), let d = num(g[2]), (50...300).contains(s), (30...200).contains(d), s > d {
                add(Draft(entryKind: .measurement, fields: ["measure": "blood pressure", "systolic": Format.number(s), "diastolic": Format.number(d)], value: s, unit: "mmHg", clause: c))
            }
            if let g = first(weight, in: c), let v = num(g[1]), (20...400).contains(v) {
                let u = (g[2] ?? "kg").lowercased(); add(Draft(entryKind: .measurement, fields: ["measure": "weight"], value: v, unit: u.hasPrefix("lb") || u.hasPrefix("pound") ? "lb" : "kg", clause: c))
            }
            if let g = first(temp, in: c), let v = num(g[1]) {
                let u = (g[2] ?? "").lowercased()
                let unit: String? = u.hasPrefix("f") ? "°F" : u.hasPrefix("c") ? "°C" : (34...43).contains(v) ? "°C" : (93...109).contains(v) ? "°F" : nil
                if let unit, (unit == "°C" && (30...45).contains(v)) || (unit == "°F" && (86...113).contains(v)) {
                    add(Draft(entryKind: .measurement, fields: ["measure": "temperature"], value: v, unit: unit, clause: c))
                }
            }
            if let g = first(pulse, in: c), let v = num(g[1]), (30...220).contains(v) { add(Draft(entryKind: .measurement, fields: ["measure": "heart rate"], value: v, unit: "bpm", clause: c)) }
            if let g = first(spo2, in: c), let v = num(g[1]), (50...100).contains(v) { add(Draft(entryKind: .measurement, fields: ["measure": "oxygen saturation"], value: v, unit: "%", clause: c)) }
            if first(labRx, in: c) == nil, let g = first(glucose, in: c), let v = num(g[1]) {
                let u = (g[2] ?? "").lowercased()
                let ok = u == "mmol/l" ? (1...40).contains(v) : (30...700).contains(v)
                if ok { add(Draft(entryKind: .measurement, fields: ["measure": "blood glucose"], value: v, unit: u.isEmpty ? "mg/dL" : (u == "mmol/l" ? "mmol/L" : "mg/dL"), clause: c)) }
            }
            if let g = first(sleepRange, in: c), let h1 = num(g[1]), let h2 = num(g[4]), (1...12).contains(Int(h1)), (1...12).contains(Int(h2)) {
                func mins(_ h: Double, _ m: String?, _ ap: String?, bed: Bool) -> Double {
                    var hh = Int(h) % 12; let mm = Double(m ?? "0") ?? 0
                    if let ap = ap?.lowercased() { if ap == "pm" { hh += 12 } } else { if bed && hh < 12 && hh >= 6 { hh += 12 } }
                    return Double(hh) * 60 + mm
                }
                let b = mins(h1, g[2], g[3], bed: true); let w = mins(h2, g[5], g[6], bed: false)
                var hours = (w - b) / 60; if hours <= 0 { hours += 24 }
                if (0.5...16).contains(hours) { add(Draft(entryKind: .sleep, fields: ["slept_from": "\(g[1] ?? ""):\(g[2] ?? "00")", "woke": "\(g[4] ?? ""):\(g[5] ?? "00")"], value: (hours * 10).rounded() / 10, unit: "h", clause: c)) }
            } else if let g = first(sleepHours, in: c), let v = num(g[1] ?? g[2] ?? g[3]), (0.5...24).contains(v) {
                add(Draft(entryKind: .sleep, value: v, unit: "h", clause: c))
            }
            if let g = first(moodNumber, in: c), let v = num(g[1]), (1...5).contains(v) {
                add(Draft(entryKind: .mood, fields: ["mood": "rated \(Format.number(v)) of 5"], value: v, unit: "/5", clause: c))
            } else if let g = first(moodWords, in: c), let w = g[1] {
                add(Draft(entryKind: .mood, fields: ["mood": w.lowercased()], clause: c))    // as stated: no number is invented
            }
            // symptoms
            var symptomNames: [String] = []
            let ns = c as NSString
            for m in symptomRx.matches(in: c, range: NSRange(location: 0, length: ns.length)) { let w = ns.substring(with: m.range).lowercased(); if !symptomNames.contains(w) { symptomNames.append(w) } }
            if let g = first(hurts, in: c), let part = g[1], !symptomNames.contains(where: { $0.contains(part.lowercased()) }) { symptomNames.append("\(part.lowercased()) pain") }
            if !symptomNames.isEmpty && !negated(lower, symptomNames[0]) {
                var sev: Double? = nil
                if let g = first(severity, in: c), let v = num(g[1]), (0...10).contains(v) { sev = v }
                for n in symptomNames.prefix(3) { add(Draft(entryKind: .symptom, fields: ["symptom": n], value: sev, unit: sev == nil ? nil : "/10", clause: c)) }
            }
            // lab results as printed
            if let g = first(labRx, in: c), let name = g[1], let v = g[3] {
                add(Draft(entryKind: .lab, fields: ["test": name, "value_as_printed": (g[2] ?? "") + v, "comparator": g[2] ?? ""], value: num(v), unit: g[4], clause: c))
            }
            // medicine taken
            var tookMedicine = false
            if let g = first(tookMed, in: c), var rest = g[1]?.trimmed, !rest.isEmpty {
                rest = rest.replacingOccurrences(of: #"(?i)\s+(?:for|because of|since|when)\b.*$"#, with: "", options: .regularExpression)
                var dose = ""
                if let d = first(doseRx, in: rest)?[0] { dose = d.trimmed }
                var name = rest
                if !dose.isEmpty { name = rest.replacingOccurrences(of: dose, with: "") }
                name = name.replacingOccurrences(of: timeTail.pattern, with: "", options: [.regularExpression, .caseInsensitive]).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmed
                if name.range(of: #"(?i)^(?:it|that|this|them|one|two|three|\d+)$"#, options: .regularExpression) != nil { name = "" }
                if name.count >= 2, name.count <= 60, name.range(of: #"(?i)\b(?:shower|bath|walk|break|nap|day off|break|look|photo|picture|picture|train|bus|flight)\b"#, options: .regularExpression) == nil {
                    add(Draft(entryKind: .medicationTaken, fields: ["name": name, "dose": dose], clause: c)); tookMedicine = true
                } else if name.isEmpty, lower.contains("my meds") || lower.contains("medicine") || lower.contains("tablet") || lower.contains("pill") {
                    add(Draft(entryKind: .medicationTaken, fields: ["name": "medicine", "dose": ""], clause: c)); tookMedicine = true
                }
            }
            // a new medicine on the list
            if !tookMedicine, let g = first(startedMed, in: c), var rest = g[1]?.trimmed, !rest.isEmpty,
               first(doseRx, in: rest) != nil || rest.range(of: #"(?i)\b(?:daily|twice|once|weekly|morning|night|evening|bd|od|tds|prn)\b"#, options: .regularExpression) != nil {
                var dose = ""; if let d = first(doseRx, in: rest)?[0] { dose = d.trimmed; rest = rest.replacingOccurrences(of: dose, with: "") }
                var schedule = ""
                if let s = first(rx(#"\b(once daily|twice daily|daily|every (?:day|morning|night|evening|other day|\d+ hours?)|(?:once|twice) a day|at night|in the morning|weekly|bd|od|tds|prn)\b"#), in: rest)?[0] {
                    schedule = s; rest = rest.replacingOccurrences(of: s, with: "", options: .caseInsensitive)
                }
                let name = rest.replacingOccurrences(of: #"(?i)\b(?:a|an|the|my|some)\b"#, with: "", options: .regularExpression).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmed
                if name.count >= 2, name.count <= 60 { add(Draft(target: .medication, fields: ["name": name, "dose": dose, "schedule": schedule], clause: c)) }
            }
            // meals
            if let g = first(slotFirst, in: c), let m = g[1]?.trimmed, !m.isEmpty { add(Draft(entryKind: .meal, fields: ["meal": m, "slot": slotWord(lower)], clause: c)) }
            else if !tookMedicine, let g = first(meal, in: c), var m = g[1]?.trimmed, !m.isEmpty, first(symptomRx, in: m) == nil {
                m = m.replacingOccurrences(of: timeTail.pattern, with: "", options: [.regularExpression, .caseInsensitive]).replacingOccurrences(of: #"(?i)\s+for\s+(?:breakfast|lunch|dinner|supper|brunch|a snack|snack)\b"#, with: "", options: .regularExpression).trimmed
                if m.count >= 2, m.count <= 120 { add(Draft(entryKind: .meal, fields: ["meal": m, "slot": slotWord(lower)], clause: c)) }
            }
            // activity
            let exercise = activities(c)
            for d in exercise.done { add(d) }
            let skipped = exercise.notDone
            // appointments and visits
            if let g = first(appointmentWords, in: c), let w = g[1] {
                let isPast = first(pastCue, in: c) != nil && first(futureCue, in: c) == nil
                if !isPast && !tookMedicine {
                    add(Draft(target: .appointment, fields: ["title": appointmentTitle(c, word: w)], clause: c, future: true))
                } else if found.isEmpty {
                    add(Draft(entryKind: .note, fields: ["text": c], clause: c))
                }
            }
            // Something else was understood: the skipped part would be lost without a word, so it is kept as a note.
            if !found.isEmpty { for t in skipped { add(Draft(entryKind: .note, fields: ["text": t], clause: c)) } }
            // The user's words stay as they were said; only the values were read from the digits.
            out += dedupe(found).map { d in
                guard c != said else { return d }
                var d = d; d.clause = said
                if d.fields["text"] == c { d.fields["text"] = said }
                return d
            }
        }
        // nothing recognised: keep the words as a note proposal so nothing is lost, and nothing is saved unasked
        if out.isEmpty, !text.trimmed.isEmpty { out.append(Draft(entryKind: .note, fields: ["text": String(text.trimmed.prefix(2000))], clause: text.trimmed)) }
        return out
    }

    /// The activities of a clause, part by part, so that each has its own numbers and its own "not".
    static func activities(_ c: String) -> (done: [Draft], notDone: [String]) {
        let text = c.replacingOccurrences(of: "\u{2019}", with: "'"), ns = text as NSString
        var parts: [String] = [], from = 0
        func take(_ s: String) {
            let t = s.trimmed; guard !t.isEmpty else { return }
            if !parts.isEmpty, first(onlyNumbers, in: t) != nil { parts[parts.count - 1] += " " + t } else { parts.append(t) }
        }
        for m in joints.matches(in: text, range: NSRange(location: 0, length: ns.length)) { take(ns.substring(with: NSRange(location: from, length: m.range.location - from))); from = m.range.location + m.range.length }
        take(ns.substring(from: from))
        var done: [Draft] = [], notDone: [String] = []
        for p in parts {
            let s = p as NSString, all = NSRange(location: 0, length: s.length)
            let k = first(notARun, in: p) == nil ? kRun.firstMatch(in: p, range: all) : nil
            guard let at = activity.firstMatch(in: p, range: all)?.range ?? k?.range else { continue }
            if first(notDoneBefore, in: s.substring(to: at.location)) != nil || first(notDoneAfter, in: s.substring(from: at.location + at.length)) != nil { notDone.append(p); continue }
            let km = k.map { m in (1...2).map { m.range(at: $0) }.first { $0.location != NSNotFound }.map { s.substring(with: $0) } ?? "" }
            let named = first(activity, in: p)?[1]?.lowercased()
            var d = Draft(entryKind: .activity, fields: ["activity": named ?? "\(km ?? "")k"], clause: c)
            // The hours of "slept 6 hours" are not the run's.
            if first(sleepHours, in: p) == nil, let du = first(duration, in: p), let v = num(du[1]) { let hrs = (du[2] ?? "").lowercased().hasPrefix("h"); d.value = hrs ? v * 60 : v; d.unit = "min" }
            if let di = first(distance, in: p) { d.fields["distance"] = "\(di[1] ?? "") \(di[2] ?? "")" } else if let km { d.fields["distance"] = "\(km) km" }
            done.append(d)
        }
        return (done, notDone)
    }

    static func negated(_ lower: String, _ symptom: String) -> Bool {
        lower.range(of: #"\b(?:no|not|without|never|don't have|do not have|didn't have|free of|gone|cured)\s+(?:\w+\s+){0,2}"# + NSRegularExpression.escapedPattern(for: symptom), options: .regularExpression) != nil
    }
    static func slotWord(_ lower: String) -> String {
        for s in ["breakfast", "brunch", "lunch", "dinner", "supper", "snack"] where lower.contains(s) { return s }
        return ""
    }
    static func appointmentTitle(_ c: String, word: String) -> String {
        var t = c.replacingOccurrences(of: #"(?i)^(?:i\s+)?(?:have|got|booked|book|scheduled|there is|there's|need|remind me about|remind me of|my)\s+(?:an?\s+|the\s+|my\s+)?"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\s+(?:on|at|next|this|tomorrow|today|in)\b.*$"#, with: "", options: .regularExpression).trimmed
        if t.isEmpty || t.count > 80 { t = word.capitalized }
        return t.prefix(1).uppercased() + t.dropFirst()
    }
    static func dedupe(_ ds: [Draft]) -> [Draft] {
        var seen = Set<String>(); var out: [Draft] = []
        for d in ds { let k = "\(d.target.rawValue)|\(d.entryKind?.rawValue ?? "")|\(d.fields["measure"] ?? d.fields["symptom"] ?? d.fields["name"] ?? d.fields["test"] ?? d.fields["activity"] ?? d.fields["text"] ?? "")"; if seen.insert(k).inserted { out.append(d) } }
        return out
    }
}
