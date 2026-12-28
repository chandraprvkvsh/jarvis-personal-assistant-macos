import Foundation
import KitVoice

public enum Tier: String, Codable, CaseIterable, Comparable, Sendable {
    /// Reads or shows; changes nothing.
    case R
    /// Small and reversible, or it only restricts Jarvis.
    case L
    case A
    /// Harder to take back: read back with a code, and only with the hotkey held.
    case B
    /// Hands only. No sentence ever runs it.
    case H

    private var order: Int { Self.allCases.firstIndex(of: self)! }
    public static func < (a: Tier, b: Tier) -> Bool { a.order < b.order }

    public var confirmation: Confirmation {
        switch self {
        case .R, .L: return .none
        case .A: return .yes
        case .B: return .code
        case .H: return .hands
        }
    }
}

public enum Confirmation: String, Codable, Sendable { case none, yes, code, hands }

/// What opened the turn.
public enum CommandTrigger: String, Codable, CaseIterable, Sendable {
    case typed, hotkey, wakeWord, followUp
    /// The highest tier a turn opened this way can reach. H is in no list on purpose.
    public var highestTier: Tier { self == .typed || self == .hotkey ? .B : .A }
}

public enum CommandArea: String, Codable, CaseIterable, Sendable { case reminders, settings, safety, health, apps, day }

public enum Availability: Equatable, Sendable {
    /// Answered by a `Command` of the router.
    case command
    /// The same, for what the user has put on a list. The phrases are examples only.
    case ownerList
    /// Answered by code that was there before (reminders, advice, suite, wake session).
    case elsewhere
    /// Not built yet; the unit that adds it. Help never mentions it.
    case planned(String)
}

public struct CatalogEntry: Equatable, Sendable {
    /// Row number in the design.
    public var row: Int
    public var id: String
    public var area: CommandArea
    /// What it does, in a few words, for help and the document.
    public var title: String
    /// Whole sentences that must reach it. Examples, not the full list.
    public var phrases: [String]
    public var tier: Tier
    public var confirm: Confirmation
    /// Name of the action for policy and tests.
    public var tool: String
    public var availability: Availability
    /// For H: what the user does instead.
    public var wayOut: String?

    public init(row: Int, id: String, area: CommandArea, title: String, phrases: [String], tier: Tier, tool: String,
                availability: Availability = .command, wayOut: String? = nil) {
        self.row = row; self.id = id; self.area = area; self.title = title; self.phrases = phrases; self.tier = tier
        confirm = tier.confirmation; self.tool = tool; self.availability = availability; self.wayOut = wayOut
    }
}

/// The circumstances of one turn.
public struct CommandContext: Equatable, Sendable {
    public var trigger: CommandTrigger
    /// Verified headphones.
    public var headphones: Bool
    /// nil = unknown, which counts as locked for anything that needs a "yes".
    public var locked: Bool?
    public var killSwitch: Bool
    /// The words are not all the user's own (stored or foreign text). Such a turn can only read.
    public var tainted: Bool
    /// Many false wakes lately: an answer must carry the name or come from the hotkey.
    public var noisy: Bool
    public init(trigger: CommandTrigger, headphones: Bool = false, locked: Bool? = nil, killSwitch: Bool = false, tainted: Bool = false, noisy: Bool = false) {
        self.trigger = trigger; self.headphones = headphones; self.locked = locked; self.killSwitch = killSwitch; self.tainted = tainted; self.noisy = noisy
    }
}

/// A set of related commands. `match` is pure: it looks at the words and changes nothing.
public protocol Command: Sendable {
    /// `text` has been through `CommandText.plain`. nil = not mine.
    func match(_ text: String, context: CommandContext) -> CommandPlan?
}

/// What a matched sentence would do. Nothing has happened yet.
public struct CommandPlan: Sendable {
    /// Id of the catalog entry. A plan whose id is not in the catalog is refused.
    public var id: String
    /// Asked before an A or B action runs. Such a plan without it is refused. Ignored for R and L.
    public var prepare: (@Sendable (any CommandHost) async -> Preparation)?
    /// Never called for H.
    public var run: @Sendable (any CommandHost) async -> CommandResult
    /// What "no, I meant ..." may change about it.
    public var amend: Amendment?
    public init(_ id: String, prepare: (@Sendable (any CommandHost) async -> Preparation)? = nil, amend: Amendment? = nil, run: @escaping @Sendable (any CommandHost) async -> CommandResult) {
        self.id = id; self.prepare = prepare; self.amend = amend; self.run = run
    }
}

/// The parts of a command as they were said, and the same command with other parts.
public struct Amendment: Sendable {
    public var slots: [String: SlotKind], values: [String: String]
    /// nil = the new words do not fit; then nothing is changed.
    public var again: @Sendable ([String: String]) -> CommandPlan?
    public init(slots: [String: SlotKind], values: [String: String], again: @escaping @Sendable ([String: String]) -> CommandPlan?) { self.slots = slots; self.values = values; self.again = again }
}

/// Items an answer names, so that "the second one" means something afterwards.
public struct NamedList: Equatable, Sendable {
    /// Everything, in the order of the screen.
    public var items: [Referent]
    /// How many have been read aloud so far. By voice only those count.
    public var heard: Int
    /// The one that was read alone ("next").
    public var chosen: Int?
    public init(items: [Referent], heard: Int, chosen: Int? = nil) { self.items = items; self.heard = heard; self.chosen = chosen }
}

public enum Preparation: Sendable {
    /// What will happen, as a question. The router adds "Shall I?"; it never says "yes" itself.
    case ask(String)
    /// Nothing to confirm ("I already do.").
    case answer(CommandResult)
}

/// What came of it. Every spoken line is Jarvis' own fixed wording plus quoted data, and never contains the wake name.
public struct CommandResult: Sendable {
    public var spoken: String
    /// Longer form for the panel. nil = the same as spoken.
    public var screen: String?
    /// Required for L and A.
    public var undo: CommandUndo?
    /// Gets the first look at the next sentences, until something else is said or ten minutes pass.
    public var follow: (any Command)?
    /// Jarvis waits for an answer, so none needs the name in front.
    public var asks: Bool
    public var named: NamedList?
    public init(_ spoken: String, screen: String? = nil, undo: CommandUndo? = nil, follow: (any Command)? = nil, asks: Bool = false, named: NamedList? = nil) {
        self.named = named; self.spoken = spoken; self.screen = screen; self.undo = undo; self.follow = follow; self.asks = asks
    }
}

public enum CommandUndo: Sendable {
    /// Puts back what was there before; returns what Jarvis says.
    case restore(@Sendable (any CommandHost) async -> String)
    /// Cannot be taken back by voice; the sentence says why, or what to do by hand.
    case never(String)
}

// MARK: what the app must do

public struct VoiceOption: Equatable, Sendable {
    public var id: String, name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}
public enum SpeechPace: String, Codable, CaseIterable, Sendable { case slow, normal, fast }
/// Hours, 0 to 23, and minutes. The same start and end mean no quiet hours.
public struct QuietSpan: Equatable, Sendable {
    public var start: Int, startMinute: Int, end: Int, endMinute: Int
    public init(start: Int, startMinute: Int = 0, end: Int, endMinute: Int = 0) { self.start = start; self.startMinute = startMinute; self.end = end; self.endMinute = endMinute }
    public var isOff: Bool { start == end && startMinute == endMinute }
    public var isValid: Bool { [start, end].allSatisfy((0...23).contains) && [startMinute, endMinute].allSatisfy((0...59).contains) }
    /// As it is stored: "22", or "06:30" when there are minutes.
    public var from: String { Self.text(start, startMinute) }
    public var to: String { Self.text(end, endMinute) }
    private static func text(_ h: Int, _ m: Int) -> String { m == 0 ? String(h) : String(format: "%02d:%02d", h, m) }
}
/// Switches that a sentence can turn on and only hands can turn off.
public enum Restriction: String, CaseIterable, Sendable { case lockdown, noSiblings, noSpokenApprovals }
public enum CommandWindow: String, Sendable { case panel, adviceSetup }
public enum PermissionPane: String, CaseIterable, Sendable { case microphone, speechRecognition, notifications }
public enum DayList: String, CaseIterable, Sendable { case overdue, today, later, noTime, done }
/// One line of a list: what it is, and how it is read out.
public struct ListItem: Equatable, Sendable {
    public var id: String, title: String, line: String
    public init(id: String, title: String, line: String? = nil) { self.id = id; self.title = title; self.line = line ?? title }
}
/// What came of "open Vitalis".
public enum VitalisOpening: Equatable, Sendable { case open(waiting: Int), linkOff, notThere }
public enum ModelState: Equatable, Sendable { case ready, silent, notSetUp }
public enum HeardText: Equatable, Sendable { case nothing, privateWords, words(String) }

public struct ModelView: Equatable, Sendable {
    /// nil = no model is set up. Otherwise where it runs, in words.
    public var place: String?
    /// Consent categories that are allowed now.
    public var allowed: [String]
    public init(place: String?, allowed: [String]) { self.place = place; self.allowed = allowed }
}
/// Counts by category for the last advice. Never ids or text.
public struct AdviceUse: Equatable, Sendable {
    public var used: [String: Int], heldBack: [String: Int]
    public init(used: [String: Int], heldBack: [String: Int]) { self.used = used; self.heldBack = heldBack }
}

/// Everything the commands of units V3 and V4 need from the app. A setter returns false when the change could not be made or kept.
/// Later units bring their own dependencies inside their `Command` and need nothing here.
public protocol CommandHost: Sendable {
    // Settings
    func speaksReplies() async -> Bool
    func setSpeaksReplies(_ on: Bool) async
    func pace() async -> SpeechPace
    func setPace(_ p: SpeechPace) async
    /// The present voice, and others to offer, best first.
    func voices() async -> (current: VoiceOption?, others: [VoiceOption])
    func useVoice(_ id: String) async -> Bool
    func quietHours() async -> QuietSpan?
    func setQuietHours(_ q: QuietSpan) async -> Bool
    func listensOnBattery() async -> Bool
    func setListensOnBattery(_ on: Bool) async -> Bool
    func needsHeyFirst() async -> Bool
    func setNeedsHeyFirst(_ on: Bool) async -> Bool
    /// Locale identifiers, such as "en-IN".
    func language() async -> String
    /// Also calls off a switch that waits for a download.
    func setLanguage(_ locale: String) async -> Bool
    func speechModelInstalled(_ locale: String) async -> Bool
    /// Starts the download and returns; the app says when it is over. Then switches to that language when `use` is true.
    func downloadSpeechModel(_ locale: String, use: Bool) async

    // Safety
    func restrict(_ r: Restriction) async -> Bool
    /// Why everything is locked down although nobody said so: the file with the switches is damaged. nil = it is not.
    func damagedSwitches() async -> String?
    func modelView() async -> ModelView
    /// Takes categories away from the model. There is no counterpart that grants.
    func withdraw(_ categories: [String]) async -> Bool

    // System
    func show(_ w: CommandWindow) async
    func hide(_ w: CommandWindow) async
    /// The request before this one.
    func lastHeard() async -> HeardText
    func lastSaid() async -> String?
    func lastAdviceUse() async -> AdviceUse?
    func items(_ list: DayList) async -> [ListItem]
    /// true granted, false denied, nil never asked.
    func permission(_ p: PermissionPane) async -> Bool?
    func openSettings(_ p: PermissionPane) async -> Bool
    func startsAtLogin() async -> Bool
    func checkModel() async -> ModelState
    /// Writes a new copy of Jarvis' own data beside it.
    func backUp() async -> Bool
    /// Both let the reply be spoken first.
    func quit() async
    func restart() async

    // Health
    /// Brings Vitalis to the front, starting it when it is closed. Only a count comes back.
    func openVitalis() async -> VitalisOpening
}

public extension CommandHost { func damagedSwitches() async -> String? { nil } }

/// Brings a sentence into the form commands match.
public enum CommandText {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let name = rx(#"^(?:(?:hey |hi |ok |okay )?jarvis\b[,.!]* ?)+"#)
    private static let lead = rx(#"^(?:(?:please|can you|could you|would you|will you|i want you to|i'd like you to|so|and|okay|ok)[, ]+)+"#)
    private static let tail = rx(#"(?:[, ]+(?:please|now|for me|thanks|thank you|jarvis))+$"#)
    private static let edge = CharacterSet(charactersIn: " .!?,;:\t\n\"")

    /// The words as said, without the name in front.
    static func unnamed(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"^\s*(?:(?:hey|hi|ok|okay)\s+)?jarvis\b[,.!]*\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    /// Lower case, single spaces, without the name in front, politeness and outer punctuation.
    public static func plain(_ raw: String) -> String {
        var t = raw.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: edge)
        for r in [name, lead, tail] {
            t = r.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "").trimmingCharacters(in: edge)
        }
        return t
    }
}
