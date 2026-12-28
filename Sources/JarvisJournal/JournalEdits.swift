import Foundation
import KitStore
import JarvisTrash

/// What a journal sentence asks for, before anything is stored.
public enum JournalCommand: Equatable, Sendable {
    case note(String)
    case expense(amount: Double, currency: String, what: String)
    case decision(String, confidence: Int?)
    /// "the decision to ... was a right call"
    case resolve
    case question
}

public extension JournalRouter {
    /// Reads a sentence with the router's own patterns and stores nothing. Pass it without the name, politeness and end punctuation.
    static func command(in t: String) -> JournalCommand? {
        if let g = g(note, t), let text = g[1] { return .note(text) }
        if let g = g(spent, t), let amount = g[2].flatMap(number), let what = g[4] { return holdsUnread(what) ? nil : .expense(amount: amount, currency: currency(symbol: g[1], word: g[3]), what: what) }
        if let g = g(expenseCmd, t), let amount = g[2].flatMap(number) {
            if holdsUnread(g[3] ?? "") { return nil }
            return .expense(amount: amount, currency: currency(symbol: g[1], word: nil), what: (g[3] ?? "").isEmpty ? "unspecified" : g[3]!)
        }
        for r in [decisionCmd, decided] { if let g = g(r, t), let text = g[1] { return .decision(text, confidence: g[2].flatMap { Int($0) }) } }
        if g(resolved, t) != nil { return .resolve }
        return [calibQ, openDecQ, notesQ].contains { g($0, t) != nil } || SpendingAsk.parse(t, now: Date(), timeZone: .gmt) != nil ? .question : nil
    }
    static func moneyText(_ amount: Double, _ currency: String) -> String {
        (amount.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(amount)) : String(format: "%.2f", amount)) + (currency.isEmpty ? "" : " " + currency)
    }
}

public extension JournalStore {
    /// For the undo record of the door that writes here.
    var database: Database { db }
    func expenses(limit: Int = 200) throws -> [Expense] {
        try db.query("SELECT id,amount,currency,what,at FROM expenses ORDER BY at DESC, rowid DESC LIMIT ?", [limit]) {
            Expense(id: $0.string(0)!, amount: $0.double(1) ?? 0, currency: $0.string(2) ?? "", what: $0.string(3) ?? "", at: $0.date(4) ?? Date()) }
    }
    func delete(noteID id: String, now: Date) throws { try RowTrash.move(db, from: "notes", id: id, now: now) }
    func delete(expenseID id: String, now: Date) throws { try RowTrash.move(db, from: "expenses", id: id, now: now) }
    func delete(decisionID id: String, now: Date) throws { try RowTrash.move(db, from: "decisions", id: id, now: now) }
}

public extension JournalRouter {
    /// Records how a decision turned out. nil when the sentence is about something else.
    func resolveDecision(_ t: String) throws -> String? { Self.g(Self.resolved, t) == nil ? nil : try handle(t, raw: t) }
}
