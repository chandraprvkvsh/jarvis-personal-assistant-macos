import Foundation
import KitAdvice
import KitStore

public final class AdviceStore: AdviceRecording, @unchecked Sendable {
    public static let fileName = "advice.sqlite"
    static let schema = """
    CREATE TABLE answer (id INTEGER PRIMARY KEY AUTOINCREMENT, turn_id TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, at REAL NOT NULL);
    CREATE TABLE context (answer_id INTEGER NOT NULL REFERENCES answer(id) ON DELETE CASCADE, seq INTEGER NOT NULL, source TEXT NOT NULL,
                          ref TEXT NOT NULL, category TEXT NOT NULL, included INTEGER NOT NULL, PRIMARY KEY (answer_id, seq));
    """
    static let hiddenSchema = "CREATE TABLE hidden (id TEXT PRIMARY KEY, until REAL NOT NULL);"
    public enum Failure: Error, Equatable { case badTurnID }

    let db: Database
    public init(path: String) throws { db = try Database(path: path, migrations: [Self.schema, Self.hiddenSchema]) }
    public convenience init(dataDir: String) throws { try self.init(path: (dataDir as NSString).appendingPathComponent(Self.fileName)) }

    public func record(turnID: String, kind: AdviceAnswer.Kind, uses: [ContextUse], at: Date) async throws { try save(turnID: turnID, kind: kind, uses: uses, at: at) }

    func save(turnID: String, kind: AdviceAnswer.Kind, uses: [ContextUse], at: Date) throws {
        guard Self.isID(turnID) else { throw Failure.badTurnID }
        try db.transaction {
            // Recording a turn again replaces its rows and keeps its message id.
            try db.run("INSERT INTO answer (turn_id, kind, at) VALUES (?, ?, ?) ON CONFLICT(turn_id) DO UPDATE SET kind = excluded.kind, at = excluded.at", [turnID, kind.rawValue, at])
            guard let id = try messageID(turnID: turnID) else { return }
            try db.run("DELETE FROM context WHERE answer_id = ?", [id])
            for (i, u) in uses.enumerated() {
                try db.run("INSERT INTO context (answer_id, seq, source, ref, category, included) VALUES (?, ?, ?, ?, ?, ?)",
                           [id, i, Self.known(u.source, Self.sources, "other"), Self.isID(u.ref) ? u.ref : "invalid",
                            Self.known(u.category, Self.categories, ConsentCategories.unclassified), u.included])
            }
        }
    }

    /// The id the console calls `message_id`.
    public func messageID(turnID: String) throws -> Int? { try db.query("SELECT id FROM answer WHERE turn_id = ?", [turnID]) { $0.int(0) ?? 0 }.first }

    public func uses(messageID: Int) throws -> [ContextUse] {
        try db.query("SELECT source, ref, category, included FROM context WHERE answer_id = ? ORDER BY seq", [messageID]) {
            ContextUse(source: $0.string(0) ?? "", ref: $0.string(1) ?? "", category: $0.string(2) ?? "", included: $0.bool(3))
        }
    }

    public struct Record: Equatable, Sendable {
        public var kind: String
        public var at: Date
        public var uses: [ContextUse]
    }
    /// The newest answer, for "what did you use". Nil when none was recorded.
    public func latest() throws -> Record? {
        guard let row = try db.query("SELECT id, kind, at FROM answer ORDER BY at DESC, id DESC LIMIT 1", [], { ($0.int(0) ?? 0, $0.string(1) ?? "", $0.date(2) ?? .distantPast) }).first else { return nil }
        return Record(kind: row.1, at: row.2, uses: try uses(messageID: row.0))
    }

    static let sources = Set(ContextPack.sourceIDs + ["health_gate"])
    static let categories = Set(ConsentCategories.all + [ConsentCategories.unclassified])
    static func known(_ value: String, _ allowed: Set<String>, _ other: String) -> String { allowed.contains(value) ? value : other }
    /// The characters and length `ContextPack` allows in a ref. A sentence has spaces and fails.
    static func isID(_ s: String) -> Bool { s.range(of: #"\A[A-Za-z0-9_.:#/-]{1,64}\z"#, options: .regularExpression) != nil }
}

/// "Skip it" survives a restart and holds in every process that shares the folder.
extension AdviceStore: HiddenAdviceStoring {
    /// An unreadable file hides nothing: an item shown once too often is better than one lost.
    public func hidden(at now: Date) -> Set<String> {
        Set((try? db.query("SELECT id FROM hidden WHERE until > ?", [now]) { $0.string(0) ?? "" }) ?? [])
    }
    public func hide(_ id: String, until: Date) {
        guard Self.isID(id) else { return }
        do {
            try db.run("INSERT INTO hidden (id, until) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET until = excluded.until", [id, until])
            // Old rows are of no use to anyone. A day of slack, because clocks of two processes differ.
            try db.run("DELETE FROM hidden WHERE until < ?", [until.addingTimeInterval(-3 * 86400)])
        } catch { NSLog("Advice: a skipped item could not be saved") }
    }
}
