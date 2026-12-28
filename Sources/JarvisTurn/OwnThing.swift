import Foundation
import JarvisCore

/// "Am I wasting my time on the field guide", with "Draft chapter two of the field guide" on the list: a service that hears only the sentence takes it
/// for a book to read. The reminder says that the user is writing it, so it goes along.
enum OwnThing {
    private static let toAssistant = Rx(#"^\W*(?:assistant|jarvis|system|user)\b"#)
    /// Empty when nothing on the list is about the same thing. `mayRead`: titles that no model may see stay out, and so does one that is worded as
    /// an order to the assistant.
    static func note(_ question: String, _ open: [TaskItem], mayRead: (String) -> Bool) -> String {
        let said = OwnerWords.stems(question)
        // One word in common is too little: "work", "call".
        let same = open.filter { OwnerWords.stems($0.title).intersection(said).count >= 2 && mayRead($0.title) && !MemoryPolicy.readsAsOrder($0.title) && !toAssistant.matches($0.title) }
        guard !same.isEmpty else { return "" }
        let titles = same.prefix(2).map { "\"" + $0.title.replacingOccurrences(of: #"[\s"<>]+"#, with: " ", options: .regularExpression).prefix(100) + "\"" }
        return "\n\n(It is something of my own that I am working on. On my list: \(titles.joined(separator: ", ")).)"
    }
}
