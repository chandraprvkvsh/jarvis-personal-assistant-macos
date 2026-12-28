import Foundation

public enum ToolKind: Sendable {
    /// Changes something and can be taken back.
    case write
    /// Is read back first and needs a yes.
    case confirm
    /// Only reads; the result goes back to the model.
    case read
    /// Only reads; code words the answer and the turn is over.
    case tell
    /// Asks the user something.
    case talk
}

public struct ToolParam: Sendable {
    public enum Kind: Sendable {
        case text(max: Int)
        case whole(ClosedRange<Int>)
        case number
        case choice([String])
        /// References Swift handed out ("t3"), one to `max`.
        case refs(max: Int)
    }
    public let name: String, kind: Kind, needed: Bool, line: String
    public init(_ name: String, _ kind: Kind, needed: Bool = true, _ line: String) { self.name = name; self.kind = kind; self.needed = needed; self.line = line }
}

public struct ToolSpec: Sendable {
    public let name: String, kind: ToolKind, line: String, params: [ToolParam]
    public init(_ name: String, _ kind: ToolKind, _ line: String, _ params: [ToolParam] = []) { self.name = name; self.kind = kind; self.line = line; self.params = params }
}

/// A call as the model wrote it. Nothing in it is trusted.
public struct ToolCall: Equatable, Sendable {
    public var id: String, name: String, arguments: String
    public init(id: String, name: String, arguments: String) { self.id = id; self.name = name; self.arguments = arguments }
}

/// The arguments after `ToolArguments.read`: known names, right types, inside the limits. The words in them are still only the model's claim.
public struct ToolValues: Equatable, Sendable {
    public var texts: [String: String] = [:], numbers: [String: Double] = [:], refs: [String] = []
    public init() {}
    public subscript(_ n: String) -> String? { texts[n] }
    public func int(_ n: String) -> Int? { numbers[n].map { Int($0) } }
}

/// Why a call was refused. The code is all the model is told.
public enum ToolRefusal: String, Error, Equatable, Sendable, CaseIterable {
    case unknownTool = "unknown_tool", badArguments = "bad_arguments", missingArgument = "missing_argument", unknownRef = "unknown_ref"
    case wordsNotSaid = "words_not_said_by_owner", timeNotSaid = "time_not_said_by_owner", isQuestion = "a_question_is_no_report", nothingToChange = "nothing_to_change"
    case missedPart = "the_owner_asked_for_more_than_this_so_call_a_tool_for_every_part_again", explainYourself = "this_is_about_you_so_say_in_words_what_to_say_to_you"
    case tainted = "no_changes_after_reading_stored_text", tooMany = "too_many_calls", mixed = "one_kind_of_change_at_a_time"
    case onlyDoIt = "do_not_ask_whether_to_do_it_so_call_the_tool_now_or_no_action_when_nothing_was_asked_for"
    case timeUnclear = "time_not_understood_so_call_again_and_write_the_same_time_plainly_in_when_text_like_tomorrow_at_12_30_pm"
    case titleUnclear = "title_only_says_it_or_him_so_write_the_name_of_the_thing_or_person_or_call_ask_owner"
    case wantsWords = "owner_asks_for_an_answer_or_a_text_and_for_no_reminder_so_reply_in_words"
    case noteNotAsked = "owner_only_remarked_and_asked_for_no_note_so_reply_in_one_short_statement_and_ask_nothing"
}
