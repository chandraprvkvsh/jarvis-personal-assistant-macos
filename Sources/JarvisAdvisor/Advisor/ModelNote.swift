import Foundation
import KitAdvice

/// What the checks after the model expect, said to the model beforehand, so that fewer good answers are thrown away. The checks do not
/// depend on it: an answer that ignores it falls back to the wording by code.
enum ModelNote {
    /// The health lint reads "I would suggest" and its kin as a treatment verdict, and "you have" and what follows as a diagnosis, in any answer.
    static let wording = "Say a suggestion directly (\"Send the pricing first\"). Never write \"I suggest\", \"I'd suggest\", \"I would suggest\", \"I recommend\" or \"I'd recommend\". "
        + "Never write \"you have\" or \"you've got\": say \"there is\", or name the thing (\"the price that is ready\"). Do not mention health or the health log. Do not end with a question or an offer."

    /// "Toh main kya karoon" was answered in English, because the facts beside it are in English.
    static func general(_ question: String) -> String {
        Hinglish.isSaid(question) ? wording + " The owner speaks Hinglish: answer in simple Hinglish, in Latin letters only, never in Devanagari. Keep names and titles as they are written." : wording
    }

    /// The engine chose the items and their order; the model only words them.
    static func day(_ items: Int) -> String {
        let marks = DayPack.places.prefix(items)
        return "This question has a fixed plan. The items marked \(DaySpeech.list(marks.map { "\"\($0):\"" })) are the whole answer, in that order, which is final even if another item looks more urgent. "
            + "Write exactly one sentence for each marked item, name the item in its own words, and put the id of that item, and no other id, before the full stop. "
            + "Do not mention any other item, a source that could not be reached, or a next step, and ask no question. " + wording
    }
}

/// A model that can answer without thinking first. For answers whose content and order code has fixed: the model only words them.
public protocol ChoosesEffort { func withoutThinking() -> ChatModel }

/// Adds the note to the system message, and puts a citation written after the full stop back into its sentence. There is still no way to pass tools.
struct NotedModel: StreamingChatModel {
    let inner: ChatModel, note: String
    private func noted(_ m: [ChatMessage]) -> [ChatMessage] {
        guard let first = m.first, first.role == "system" else { return m }
        return [ChatMessage(role: "system", content: Self.join(first.content, note))] + m.dropFirst()
    }
    /// The date changes and the note does not, so the date comes last: the server keeps what it has read of an unchanged beginning.
    static func join(_ system: String, _ note: String) -> String {
        guard let r = system.range(of: #"\nCurrent date and time: [^\n]*\n?$"#, options: .regularExpression) else { return system + "\n" + note }
        return system[..<r.lowerBound] + "\n" + note + "\n" + system[r].trimmingCharacters(in: .newlines)
    }
    func complete(_ messages: [ChatMessage]) async throws -> String { Self.tidy(try await inner.complete(noted(messages))) }
    func complete(_ messages: [ChatMessage], params: ChatParams) async throws -> String { Self.tidy(try await inner.complete(noted(messages), params: params)) }

    /// `SpokenStream` puts late citations back.
    func stream(_ messages: [ChatMessage], params: ChatParams, firstWithin: Double) -> AsyncThrowingStream<String, Error>? {
        (inner as? StreamingChatModel)?.stream(noted(messages), params: params, firstWithin: firstWithin)
    }

    private static let late = try! NSRegularExpression(pattern: #"([.!?])[ \t]*((?:\[c\d+(?:, ?c\d+)*\][ \t]*)+)(?=\s|$|[A-Z])"#)
    /// "It is late. [c4] Then pay" reads as if c4 belonged to the second sentence. It belongs to the first: "It is late [c4]. Then pay".
    static func tidy(_ s: String) -> String {
        var out = s
        for m in late.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let all = Range(m.range, in: s), let stop = Range(m.range(at: 1), in: s), let ids = Range(m.range(at: 2), in: s) else { continue }
            out.replaceSubrange(all, with: " " + s[ids].trimmingCharacters(in: .whitespaces) + s[stop] + (all.upperBound == s.endIndex ? "" : " "))
        }
        return out
    }
}
