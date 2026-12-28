import Foundation
import JarvisCommands

/// The tools a plan may name, each tied to an entry of the command catalog, which alone decides how risky it is.
public enum PlanCatalog {
    static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: "^(?:" + p + ")", options: [.caseInsensitive]) }
    private static let item = #"(?:(?:quick |new )?(?:task|reminder|to-?do))"#, ownList = #"(?:my|the) (?:(?:to-?do |task )?list|to-?dos|tasks|reminders)"#

    /// Words that report something as done. Not "finish the report": inside a longer sentence that is as likely to be part of a reminder.
    static let doneVerbs = "sent|did|finished|called|paid|emailed|submitted|completed|booked|bought|wrote|fixed|handled|dealt with|took care of|picked up|ordered|signed|cleaned|reviewed|posted|filed|renewed|returned|replied to|delivered|shipped|updated|uploaded|printed|cancelled"

    public static let tools: [PlanToolSpec] = [
        PlanToolSpec(id: "task.add", catalogID: "reminders.write", line: "a new reminder or task", needs: [.title], may: [.whenText], undoable: true, cues: [
            rx(#"(?:add|create|make|set|put in|give me)(?: me)?(?: up)?(?: an?| another| one more)?(?: "# + item + #")(?: (?:to|for|about|that says|saying|called))?\b(.+)$"#),
            rx(#"(?:an?|another|one more) "# + item + #" (?:to|for|about)\b(.+)$"#),
            rx(#"(?:add|put) ([^,;]+?) (?:to|on|onto|in) "# + ownList + #"\b(.*)$"#),
            rx(#"(?:remind me|don'?t let me forget|don'?t forget|i (?:need|have) to remember|i need|i have)(?: (?:to|about|of|that))\b(.+)$"#)], isCommand: false),
        PlanToolSpec(id: "task.move", catalogID: "reminders.write", line: "a new time for an open reminder", needs: [.target, .whenText], may: [], undoable: true, cues: [
            rx(#"(?:move|push|reschedule|postpone|shift|delay|bump|change)(?: back)?\b(.+)$"#)], isCommand: false),
        PlanToolSpec(id: "task.done", catalogID: "reminders.write", line: "an open reminder that is done", needs: [.target], may: [], undoable: true, cues: [
            rx(#"(?:mark|set) (.+?) (?:as )?(?:done|complete|completed|finished)()$"#), rx(#"(?:tick|check|cross) off\b(.+)$"#), rx(#"(?:tick|check|cross) (.+?) off(?: my list| the list)?()$"#),
            rx("i(?:'ve| have)?(?: just| already)? (?:" + doneVerbs + #")\b(.+)$"#)], isCommand: false),
        PlanToolSpec(id: "note.add", catalogID: "log.write", line: "a note, word for word", needs: [.text], may: [], undoable: true, cues: [
            rx(#"(?:(?:make|take|add|save|write|leave) (?:me )?an? (?:quick )?note(?: down)?(?: (?:that says|saying|that|of|about))?|(?:note|write|jot)(?: down)? that|jot down|note down|note)(?:[:,])?(?= )(.+)$"#)], isCommand: false),
        PlanToolSpec(id: "followup.add", catalogID: "log.write", line: "a follow-up with a person", needs: [.person], may: [.about, .whenText], undoable: true, cues: [
            rx(#"(?:(?:remind me|i need|i have) to |(?:add|set|set up|create|make|schedule|plan) (?:an? )?)?follow[- ]?up(?: again)?(?: with)?\b(.+)$"#)], isCommand: false),
        PlanToolSpec(id: "day.read", catalogID: "list.read", line: "read a list aloud; list is one of \(PlanList.allCases.map(\.rawValue).joined(separator: ", ")); \"my day\" is today, \"coming up\" is later", needs: [.list], may: [], undoable: false, cues: [
            rx(#"(?:read(?: out)?|tell|show|give|list|go through|run through|what(?:'s| is| are| do i have))\b(.+)$"#)], isCommand: false),
        PlanToolSpec(id: "day.brief", catalogID: "day.brief", line: "the day in brief (\"brief me\")", needs: [], may: [], undoable: false, cues: [
            rx(#"(?:brief me|(?:give|read|tell) me (?:my|the|a) (?:(?:daily|morning) )?brief(?:ing)?)(?: on (?:my|the) day)?()$"#)], isCommand: false),
        command("speech.off", "stop speaking replies", undoable: true), command("speech.pace", "speak slower, faster or normally", undoable: true),
        command("quiet.times", "set the quiet hours", undoable: true), command("battery.off", "stop listening on battery", undoable: true),
        command("wake.strict", "answer only to hey", undoable: true),
    ]
    private static func command(_ id: String, _ line: String, undoable: Bool) -> PlanToolSpec {
        PlanToolSpec(id: id, catalogID: id, line: line, needs: [], may: [], undoable: undoable, cues: [], isCommand: true)
    }
    /// For a door that has none of the app's commands (terminal, web page).
    public static let withoutCommands = tools.filter { !$0.isCommand }

    /// The part of the prompt that lists them.
    static func lines(_ tools: [PlanToolSpec]) -> String {
        tools.map { t in
            let args = t.needs.map(\.rawValue) + t.may.map { $0.rawValue + "?" }
            return "- \(t.id)(\(args.joined(separator: ", "))): \(t.line)"
        }.joined(separator: "\n")
    }

    /// Words that must be in the user's sentence for each list.
    static let listWords: [PlanList: Set<String>] = [
        .overdue: ["overdue", "late"], .today: ["today", "today's", "day"], .later: ["later", "upcoming", "coming"], .noTime: ["undated", "without"], .done: ["done", "finished", "completed"],
        .all: ["list", "tasks", "reminders", "everything", "open", "all"]]
}

extension PlanCatalog {
    /// Which single command a piece of a sentence is, by the rules of `CommandRouter`. Nothing is run.
    public static func rule(_ commands: [any Command] = CommandRouter.standard, context: CommandContext = CommandContext(trigger: .typed)) -> @Sendable (String) -> String? {
        { text in let t = CommandText.plain(text); return t.isEmpty ? nil : commands.lazy.compactMap { $0.match(t, context: context)?.id }.first }
    }
}
