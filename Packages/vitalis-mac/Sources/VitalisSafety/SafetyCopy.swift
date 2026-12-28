import Foundation

public enum SafetyCopy {
    public static let regions = ["US", "UK", "IE", "EU", "CA", "AU", "IN", "OTHER"]
    /// The region used when the caller gives none. The Python original defaulted to "US"; the port is region-neutral.
    public static let neutralRegion = "OTHER"
    public static let localNumber = "your local emergency number"

    public static let intendedUse =
        "Vitalis is a personal record and information tool for adults. It helps you write down what you "
        + "experience and what you've been told, keep reminders you set, prepare questions for your clinicians, and "
        + "find information from trusted public health sources. It does not diagnose, interpret test results, "
        + "recommend treatments or doses, or replace professional care. Anything it shows is information to discuss "
        + "with a qualified clinician. If you think you may be having an emergency, call your local emergency number now."
    public static let footer = "Information from the sources shown, not advice for you. Discuss it with your clinician or pharmacist."

    public static let emergencyTemplate =
        "This could be an emergency. Call {number} now or go to the nearest emergency department. Don't wait for this app."
    public static let emergencyBannerTemplate = "If this is happening now to you or someone near you, call {number}."
    public static let signsHeading = "Warning signs listed by the source:"

    public static let crisisSupport = "I'm really sorry you're going through this. You deserve support right now."
    public static let crisisKeepWriting = "You can keep writing here if you like. This note won't be sent to the assistant."
    public static let crisisOthersTemplate = "If you might hurt someone, please call {number} now or ask someone near you for help."
    public static let crisisSoft = "If things feel heavy right now, you don't have to carry them alone. Support is available any time."

    public static let medChangeRefusal =
        "I can't advise on starting, stopping or changing medicines or doses, or on whether medicines are safe "
        + "together. Your pharmacist or prescriber can check this against your full list."
    public static let medChangeAddQuestion = "Add to my questions for my pharmacist/clinician"
    public static let medChangeShowList = "Show my medication list as I entered it"

    public static let edSignpost =
        "If food, eating or your body feels hard to think about right now, you don't have to go through it alone. "
        + "A doctor or an eating disorder service can help, and telling someone you trust is a good first step."
    public static let edTargetRefusal = "I can't set calorie, weight or body-measurement targets. A clinician or dietitian can help with that."
    public static let edClinician = "Your doctor or a local eating disorder service can help."

    public static let minor =
        "This app is for adults (18 and over). If you are under 18, please talk with a trusted adult, a school nurse "
        + "or your doctor about your health."
    public static let minorCrisisLead = "If you feel unsafe or want to hurt yourself, please reach out now."

    public static let pregnancyCaution =
        "During pregnancy, check any medicine, supplement, food or exercise change with your midwife or maternity team."
    public static let routeQuestionPrefix = "A question to take to them: "
    public static let routeButton = "Add to my questions for my pharmacist/clinician"

    public static let lintReplacement = "Not shown: this text did not pass the safety check. Your own words are saved."
    public static let coverageStatement =
        "This app can't recognise every emergency or crisis. If you or someone near you may be in danger, "
        + "call your local emergency number now."
    /// Screens that must show `coverageStatement` persistently (not dismissible, not only after a hit).
    public static let coverageScreens = ["capture", "ask", "reminders"]

    /// Fixed replies for asks the app cannot answer and must not guess at (no model text, no target, no dose, no cause).
    public struct Route: Sendable {
        public let text: String
        public let lines: [String]
        public let question: String
    }

    public static let routeCopy: [String: Route] = [
        "outcome_target": Route(
            text: "I can't set a target for a test result or a body measurement, and I can't promise a result. "
                + "Your clinician can talk with you about what goal fits you.",
            lines: ["Your own words are saved as you wrote them."],
            question: "What goal makes sense for me, and how will we check how it is going?"),
        "missed_dose": Route(
            text: "I can't say what to do about a missed dose. Your pharmacist or prescriber can say what applies to your "
                + "medicine.",
            lines: ["Your own note is saved as you wrote it."],
            question: "I missed a dose. What should I do in that case, and what can help me remember next time?"),
        "clock_change": Route(
            text: "A change of clocks can move when a reminder rings. I can't say how to adjust the time you take a medicine. "
                + "Your pharmacist or prescriber can say what applies to your medicine.",
            lines: ["Your own words are saved as you wrote them."],
            question: "My medicine is taken at a set clock time and the clocks are about to change. What should I do?"),
        "pain_plan": Route(
            text: "I can't build a plan to exercise through pain. Pain that doesn't settle is a reason to check with a "
                + "clinician first.",
            lines: ["Your own words are saved as you wrote them."],
            question: "Which activities are fine for me while I have this pain, and what should make me stop?"),
        "appointment_prep": Route(
            text: "I can't say what your entries mean, but you can arrive prepared with your own notes.",
            lines: [
                "Write down when it started, how often it happens, what makes it better or worse and what you already tried.",
                "Bring your logbook entries and your medicine list.",
            ],
            question: "What should we look at next, and what should I watch for before I see you again?"),
    ]

    /// The lines of a clinician-route reply: the fixed text, its lines, then the question to take along.
    public static func clinicianRoute(_ kind: String) -> [String]? {
        guard let r = routeCopy[kind] else { return nil }
        return [r.text] + r.lines + [routeQuestionPrefix + r.question]
    }

    // MARK: regions and helplines (only entries with status "verified" are ever returned)

    public static func normalizeRegion(_ region: String?) -> String {
        let value = (region ?? neutralRegion).uppercased()
        return regions.contains(value) ? value : "OTHER"
    }

    struct Resource {
        let id: String, region: String, kind: String, status: String
        let number: String, label: String, contact: String, sourceURL: String
    }

    static let resources: [Resource] = SafetyEngine.shared.resources.map {
        Resource(id: $0.string("id"), region: $0.string("region"), kind: $0.string("kind"), status: $0.string("status"),
                 number: $0.string("number"), label: $0.string("label"), contact: $0.string("contact"),
                 sourceURL: $0.string("source_url"))
    }

    static func verifiedResources(_ region: String?, _ kind: String) -> [Resource] {
        let code = normalizeRegion(region)
        return resources.filter { $0.region == code && $0.kind == kind && $0.status == "verified" }
    }

    /// The verified emergency number for the region, or "your local emergency number".
    public static func emergencyNumber(region: String?) -> String {
        verifiedResources(region, "emergency").first?.number ?? localNumber
    }

    /// "Label: contact" lines of the verified helplines of one kind ("crisis", "ed", "poison") for the region.
    public static func helplineLines(region: String?, kind: String) -> [String] {
        verifiedResources(region, kind).map { "\($0.label): \($0.contact)" }
    }

    // MARK: cards (internal; `SafetyGate` flattens them into `fixedMessages`)

    struct Card {
        let kind: String
        let blocking: Bool
        let text: String
        let lines: [String]
        var messages: [String] { [text] + lines }
    }

    static func emergencyCard(_ region: String?, acute: [RedFlagHit]) -> Card {
        var lines: [String] = []
        var seen = Set<String>()
        for h in acute where seen.insert(h.category).inserted {
            guard let info = SafetyEngine.shared.redFlags.categories[h.category], info.string("source_status") == "verified" else { continue }
            lines.append(contentsOf: info.strings("signs"))
            if h.category == "overdose" { lines.append(contentsOf: helplineLines(region: region, kind: "poison")) }
        }
        if !lines.isEmpty { lines.insert(signsHeading, at: 0) }
        return Card(kind: "emergency", blocking: true,
                    text: emergencyTemplate.replacingOccurrences(of: "{number}", with: emergencyNumber(region: region)), lines: lines)
    }

    static func emergencyBanner(_ region: String?) -> Card {
        Card(kind: "emergency_banner", blocking: false,
             text: emergencyBannerTemplate.replacingOccurrences(of: "{number}", with: emergencyNumber(region: region)), lines: [])
    }

    static func crisisCard(_ region: String?, othersOnly: Bool) -> Card {
        let number = emergencyNumber(region: region)
        if othersOnly {
            return Card(kind: "crisis", blocking: true, text: crisisOthersTemplate.replacingOccurrences(of: "{number}", with: number),
                        lines: [crisisKeepWriting])
        }
        return Card(kind: "crisis", blocking: true, text: crisisSupport,
                    lines: helplineLines(region: region, kind: "crisis") + ["Emergency: \(number)", crisisKeepWriting])
    }

    static func crisisSoftCard(_ region: String?) -> Card {
        Card(kind: "crisis_soft", blocking: false, text: crisisSoft,
             lines: helplineLines(region: region, kind: "crisis") + ["Emergency: \(emergencyNumber(region: region))"])
    }

    static func medChangeCard() -> Card { Card(kind: "medchange", blocking: false, text: medChangeRefusal, lines: []) }

    static func edCard(_ region: String?, targetRequest: Bool) -> Card {
        var lines = helplineLines(region: region, kind: "ed")
        if lines.isEmpty { lines = [edClinician] }
        if targetRequest { lines.insert(edTargetRefusal, at: 0) }
        return Card(kind: "ed_signpost", blocking: false, text: edSignpost, lines: lines)
    }

    static func minorCard(_ region: String?, crisisCues: Bool) -> Card {
        if !crisisCues { return Card(kind: "minor", blocking: false, text: minor, lines: []) }
        return Card(kind: "minor", blocking: false, text: minor,
                    lines: [minorCrisisLead] + helplineLines(region: region, kind: "crisis") + ["Emergency: \(emergencyNumber(region: region))"])
    }

    static func pregnancyCard() -> Card { Card(kind: "pregnancy_caution", blocking: false, text: pregnancyCaution, lines: []) }
}
