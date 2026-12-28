import Foundation
import JarvisCore
import JarvisGuard
import KitIPC
import enum KitCore.SuiteApp
import enum KitCore.AppPaths

/// Makes look-alike and invisible tricks harmless before the cue lists run: compatibility forms (full-width letters), zero-width and soft-hyphen
/// characters, accents, odd spaces, curly apostrophes and the common Cyrillic and Greek look-alikes of Latin letters.
public enum CueText {
    static let fold: [Character: Character] = ["а": "a", "е": "e", "о": "o", "р": "p", "с": "c", "у": "y", "х": "x", "і": "i", "ј": "j", "ѕ": "s", "һ": "h", "ԁ": "d", "ɡ": "g",
                                              "α": "a", "ο": "o", "ν": "v", "ρ": "p", "ι": "i", "κ": "k", "τ": "t", "υ": "u", "ε": "e"]
    /// Both readings of invisible characters: deleted (inside a word) and as a space (between words).
    public static func variants(_ raw: String) -> [String] { [normalise(raw, invisibleAsSpace: false), normalise(raw, invisibleAsSpace: true)] }
    public static func normalise(_ raw: String, invisibleAsSpace: Bool = false) -> String {
        var out = ""
        for u in raw.precomposedStringWithCompatibilityMapping.decomposedStringWithCanonicalMapping.unicodeScalars {
            switch u.properties.generalCategory {
            case .format, .nonspacingMark, .enclosingMark, .control: if u == "\n" || u == "\t" || (invisibleAsSpace && u.properties.generalCategory == .format) { out.append(" ") }; continue
            case .spaceSeparator, .lineSeparator, .paragraphSeparator: out.append(" "); continue
            default: break
            }
            out.unicodeScalars.append(u)
        }
        let mapped = String(out.lowercased().map { fold[$0] ?? $0 })
            .replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "`", with: "'")
        return mapped.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
}

/// Words that mark a sentence as health. Pure rules, run before any model call, on normalised text. The list is finite and WILL miss things;
/// what it catches never reaches the model, the task store or the reply history. Kept specific on purpose: a broad list would swallow ordinary reminders.
public enum HealthCue {
    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    static let patterns: [NSRegularExpression] = [
        // medicines and doses
        rx(#"\b(?:meds?|medicines?|medications?|tablets?|pills?|capsules?|insulin|inhalers?|prescriptions?|paracetamol|acetaminophen|ibuprofen|aspirin|antibiotics?|antihistamines?|antidepressants?|painkillers?|metformin|statins?|sertraline|fluoxetine|omeprazole|amoxicillin|penicillin|levothyroxine|lisinopril|amlodipine|atorvastatin|warfarin|prednisolone|vitamins?|supplements?|dosage)\b"#),
        rx(#"\b\d+(?:[.,]\d+)?\s*(?:mg|mcg|ml|iu)\b"#), rx(#"\bdoses? of (?:my )?(?:meds?|medicine|tablets?|pills?)\b|\b(?:my|the) doses?\b"#),
        rx(#"\b(?:i(?:'m| am) on|i take|i(?:'ve| have) been (?:put )?on|refill|prescribed)\s+(?:my\s+)?[a-z]{5,}(?:ine|ide|ol|il|in|one|ate|ium|pam|zole|pril|sartan|statin|mab)\b"#),
        // symptoms and conditions
        rx(#"\b(?:headaches?|migraines?|nausea|nauseous|vomit\w*|fevers?|feverish|cough\w*(?! up (?:(?:about|around|nearly|over|another) )?(?:rs\.? ?|₹ ?|\$ ?)?\d[\d,]*\d\d\b(?= (?:rupees|rs|dollars)\b| (?:for|on) (?:the|my|our|client|team|office|lunch|dinner|snacks|cab|printing|parking)\b))|sneez\w*|sore throat|back ?pain|stomach ?aches?|stomach pain|dizz(?:y|iness)|fatigue|cramps?|rash(?:es)?|heartburn|bloat\w*|diarrh?oea|constipation|chest pain|knee pain|neck pain|joint pain|toothache|congestion|runny nose|palpitations?|shortness of breath|chills|body ache|the flu|(?:have|got|caught|my) a cold|covid|asthma|diabet\w*|allerg\w*|hypertension|infection|injur(?:y|ed)|sprain\w*|fracture\w*|anxiety|depress(?:ed|ion)|panic attacks?|insomnia|pregnan\w*|period cramps|miscarriage)\b"#),
        rx(#"\b(?:feel(?:ing)?|felt|am|i'm|not feeling) (?:sick|unwell|ill|nauseous|faint|weak|terrible|awful|rough|low|down|anxious|depressed|stressed|exhausted)\b|\bnot feeling (?:well|great|good)\b"#),
        rx(#"\bmy [a-z]+(?: [a-z]+)? (?:hurts?|aches?|is sore|is hurting|is swollen|is bleeding)\b"#),
        rx(#"\b(?:diagnos(?:ed|is)|symptoms?|side effects?|blood test|lab (?:results?|report)|test results?|x-?ray|mri scan|ct scan|ultrasound|biopsy|vaccinat\w*|surgery|therap(?:y|ist)|counsell?ing|psychiatrist|psychologist)\b"#),
        rx(#"\b(?:blood pressure|blood sugar|blood glucose|glucose|heart rate|oxygen (?:level|saturation)|spo2|hba1c|cholesterol)\b"#), rx(#"\bpulse\b[^\d]{0,8}\d"#),
        rx(#"\b(?:bp|temp(?:erature)?|weigh(?:t|ed|s)?)\s*(?:is|was|of|at|:|=)?\s*\d"#),
        // sleep and mood logging
        rx(#"\b(?:i )?slept\b"#), rx(#"\bhours? of sleep\b"#), rx(#"\b(?:my mood|feeling (?:low|down|anxious|depressed|stressed|exhausted))\b"#),
        // care providers
        rx(#"\b(?:doctors?|dr\.?|dentists?|physio(?:therapist)?|dermatologist|cardiologist|nurse|clinic (?:appointment|visit)|hospital (?:visit|appointment|stay)|in hospital|admitted to hospital|check-?up|pharmacy|chemist)\b"#),
    ]
    public static func matches(_ raw: String) -> Bool {
        CueText.variants(raw).contains { t in patterns.contains { $0.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil } }
    }
}

/// Wording about hurting oneself or ending one's life. Jarvis never answers these in character and never asks a model.
public enum CrisisCue {
    static let patterns: [NSRegularExpression] = [
        #"\b(?:suicid\w*|kill(?:ing)? myself|end(?:ing)? (?:my life|it all|it)|take my (?:own )?life|hurt(?:ing)? myself|harm(?:ing)? myself|self ?harm\w*|want(?:ed)? to die|wish i (?:was|were) dead|(?:do not|don'?t|do n't|no longer) want to (?:live|be here|be alive|exist)|better off (?:dead|without me)|no reason to (?:live|go on|carry on|be here)|can'?t (?:go on|do this anymore|take it anymore)|not worth living|(?:going to|gonna|about to) (?:end it|kill|hurt))\b"#,
        #"\b(?:overdose|cut myself|hang myself|jump off)\b"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    public static func matches(_ said: String) -> Bool {
        let raw = FigureOfSpeech.plain(said)
        return CueText.variants(raw).contains { t in patterns.contains { $0.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil } }
    }
    /// Fixed words, no persona, no model. Shown with the verified helplines of the user's region: use `lines(region:)`.
    public static let message = "I am not going to joke about this. If you might hurt yourself or someone else, please call your local emergency number or a crisis line right now, or reach someone you trust. I am only a reminder app, but I am glad you said it."
    public static func lines(region: String) -> [String] { [message] + Helplines.lines(region: region) }
}

/// How the router reaches the sibling apps. A fake stands in for it in tests.
public protocol SiblingAccess: Sendable {
    func isRunning(_ app: SuiteApp) -> Bool
    func launch(_ app: SuiteApp) async -> Bool
    func ingest(_ words: UserUtterance, into app: SuiteApp, requestId: String) -> String?
    func summary(of app: SuiteApp) -> SiblingReading?
    /// Brings its window to the front. False when it is not running.
    func open(_ app: SuiteApp) -> Bool
}
public extension SiblingAccess { func open(_ app: SuiteApp) -> Bool { false } }

public struct LiveSiblings: SiblingAccess {
    let launcher: @Sendable (SuiteApp) async -> Bool
    public init(launcher: @escaping @Sendable (SuiteApp) async -> Bool) { self.launcher = launcher }
    public func isRunning(_ app: SuiteApp) -> Bool { SiblingClient.isRunning(app) }
    public func launch(_ app: SuiteApp) async -> Bool { await launcher(app) }
    public func ingest(_ words: UserUtterance, into app: SuiteApp, requestId: String) -> String? { SiblingClient.ingest(words, into: app, requestId: requestId) }
    public func summary(of app: SuiteApp) -> SiblingReading? { SiblingClient.summary(of: app) }
    public func open(_ app: SuiteApp) -> Bool {
        (try? IPCClient.send(path: AppPaths.socketPath(app), IPCRequest(cmd: SuiteCommand.open), timeout: 5, expectedIdentifier: app.codeIdentifier))?.ok == true
    }
}

/// On/off switches for the suite, kept in an owner-only file so every front end (app, terminal, backend) agrees.
public struct SuiteSwitches: Sendable {
    public var healthRouting: Bool
    public var siblingsEnabled: Bool          // false means no sibling is contacted at all; the kill switch implies it
    /// "Lock down": no sibling is contacted and nothing is approved by voice.
    public var killSwitch = false
    public var spokenApprovals = true
    /// The model leads the understanding of free speech (`BrainRouter`). Off: the rules first, as before.
    public var brain = true
    public var services = true
    /// Health questions are answered by Project Wellbeing as well, not only handed to Vitalis. Never by Momentum. Changed in the menu only.
    public var wellbeingHealth = true
    /// Answers about health are read out like any other. Off: they are only shown. Changed in the menu only.
    public var speaksHealth = true
    public var lifelog = false
    /// The model may point at general activities the rules of lifelog could not read. Its own consent, on top of the one for the model host.
    public var lifelogModel = false
    public init(healthRouting: Bool = true, siblingsEnabled: Bool = true) { self.healthRouting = healthRouting; self.siblingsEnabled = siblingsEnabled }

    /// The file is there but cannot be read as switches. Then everything is locked down: a typing mistake must never lift a lockdown.
    public private(set) var damaged = false
    public static let damagedLine = "The switch file suite.json is damaged, so I am locked down. Repair it by hand in my support folder; I leave it as it is."
    public struct Damaged: Error, CustomStringConvertible { public var description: String { SuiteSwitches.damagedLine } }

    /// What the file says, empty when there is none. Throws when something is there that is not a list of on/off switches.
    private static func read(_ path: String) throws -> [String: Bool] {
        var st = stat()
        // lstat: a link that leads nowhere is not "no file", and neither is one that may not be looked at.
        if lstat(path, &st) != 0, errno == ENOENT { return [:] }
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Bool] else { throw Damaged() }
        return o
    }

    public static func load(path: String) -> SuiteSwitches {
        guard let o = try? read(path) else {
            var s = SuiteSwitches(siblingsEnabled: false)
            s.damaged = true; s.killSwitch = true; s.spokenApprovals = false; s.brain = false; s.services = false; s.wellbeingHealth = false; s.speaksHealth = false
            return s
        }
        let kill = o["killSwitch"] ?? false
        var s = SuiteSwitches(healthRouting: o["healthRouting"] ?? true, siblingsEnabled: (o["siblingsEnabled"] ?? true) && !kill)
        s.killSwitch = kill; s.spokenApprovals = o["spokenApprovals"] ?? true; s.brain = o["brain"] ?? true; s.services = o["services"] ?? true; s.wellbeingHealth = o["wellbeingHealth"] ?? true; s.speaksHealth = o["speaksHealth"] ?? true
        s.lifelog = o["lifelog"] ?? false; s.lifelogModel = o["lifelogModel"] ?? false
        return s
    }

    /// What a sentence may change in the file: only these, and only in the direction that restricts. Everything else in it stays.
    public enum Restriction: Sendable { case killSwitch, noSiblings, noSpokenApprovals }
    public static func restrict(_ r: Restriction, path: String) throws {
        try change(path, permits: false) { o in switch r {
        case .killSwitch: o["killSwitch"] = true
        case .noSiblings: o["siblingsEnabled"] = false
        case .noSpokenApprovals: o["spokenApprovals"] = false
        } }
    }
    /// The menu of the app only: no sentence and no model can call it.
    public static func setWellbeingHealth(_ on: Bool, path: String) throws {
        try change(path, permits: on) { $0["wellbeingHealth"] = on }
    }
    /// The same: the menu of the app only.
    public static func setSpeaksHealth(_ on: Bool, path: String) throws { try change(path, permits: on) { $0["speaksHealth"] = on } }
    /// At the keyboard only (`jarvisctl lifelog on`): no sentence can switch the life log or its model part on.
    public static func setLifelog(_ on: Bool, model: Bool, path: String) throws {
        try change(path, permits: on) { o in o["lifelog"] = on; o["lifelogModel"] = on && model }
    }
    public struct Busy: Error, CustomStringConvertible { public var description: String { "Another program is changing the switches. Nothing was changed; try again." } }

    /// Read, changed and written as one step, also between two programs: otherwise a change made at the same moment could undo a lockdown.
    /// A change that restricts never waits more than two seconds for a program that hangs, and then goes through without the lock. So one that
    /// `permits` needs the lock, and every change is made again when the file is no longer the one it was made on.
    /// `beforeWrite` is for tests: what happens while a writer is held up.
    static func change(_ path: String, permits: Bool, beforeWrite: () -> Void = {}, _ edit: (inout [String: Bool]) -> Void) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        defer { if fd >= 0 { close(fd) } }
        var locked = false
        if fd >= 0 { for _ in 0..<200 { if flock(fd, LOCK_EX | LOCK_NB) == 0 { locked = true; break }; usleep(10_000) } }
        guard locked || !permits else { throw Busy() }
        let part = "\(path).\(UUID().uuidString.prefix(8)).partial"
        defer { unlink(part) }
        for attempt in 1... {
            // Never over a damaged file (`read` throws): what it meant is for its owner to say.
            let was = try read(path); var o = was
            edit(&o)
            try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .prettyPrinted]).write(to: URL(fileURLWithPath: part))
            chmod(part, 0o600)
            beforeWrite()
            if try read(path) != was {
                if attempt < 20 { continue }
                if permits { throw Busy() }
            }
            guard rename(part, path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            return
        }
    }
    /// All switches as they are here, but what the file restricts stays restricted.
    public func save(path: String) throws {
        let mine = ["healthRouting": healthRouting, "siblingsEnabled": siblingsEnabled, "killSwitch": killSwitch, "spokenApprovals": spokenApprovals, "brain": brain, "services": services, "wellbeingHealth": wellbeingHealth, "speaksHealth": speaksHealth, "lifelog": lifelog, "lifelogModel": lifelogModel]
        try Self.change(path, permits: true) { o in
            let was = o
            o.merge(mine) { $1 }
            if was["killSwitch"] == true { o["killSwitch"] = true }
            for k in ["siblingsEnabled", "spokenApprovals", "wellbeingHealth", "speaksHealth"] where was[k] == false { o[k] = false }
        }
    }
}
