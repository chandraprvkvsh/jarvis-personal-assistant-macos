import Foundation
import CryptoKit
import SQLite3
import JarvisCore

/// `jarvisctl verify-upgrade --before DIR --after DIR`: proves that an upgrade (or a restore) kept every row.
/// It never opens the databases it is given: each one is copied to a private temp folder first and read there, so the check is safe on the live
/// folder while the app runs. Output is counts and row ids only, never the text of a task, memory or contact.
struct TableDiff: Equatable {
    var database: String, table: String
    var before = 0, after = 0
    var missing: [String] = [], changed: [String] = [], added: [String] = []
    /// The event log and the lists of what was already said only ever grow, so new events are normal. Everywhere else a new row is a difference.
    var growthAllowed = false
    var differences: Int { missing.count + changed.count + (growthAllowed ? 0 : added.count) }
}

struct VerifyReport {
    var tables: [TableDiff] = []
    var problems: [String] = []     // each one counts as a difference
    var notes: [String] = []        // information only
    var differences: Int { problems.count + tables.reduce(0) { $0 + $1.differences } }
    var lines: [String] {
        var out: [String] = []
        for t in tables {
            out.append("\(t.database) \(t.table): before \(t.before), after \(t.after), missing \(t.missing.count), changed \(t.changed.count), added \(t.added.count)")
            for (word, ids) in [("missing", t.missing), ("changed", t.changed), ("added", t.growthAllowed ? [] : t.added)] where !ids.isEmpty {
                out.append("  \(word): " + ids.prefix(50).joined(separator: " ") + (ids.count > 50 ? " and \(ids.count - 50) more" : ""))
            }
        }
        out += problems.map { "problem: \($0)" } + notes.map { "note: \($0)" }
        out.append(differences == 0 ? "PASS: zero differences" : "FAIL: \(differences) difference\(differences == 1 ? "" : "s")")
        return out
    }
}

enum VerifyError: Error, CustomStringConvertible {
    case usage(String), unreadable(String)
    var description: String { switch self { case .usage(let s), .unreadable(let s): return s } }
}

enum UpgradeVerifier {
    static let databases = ["jarvis.db", "crm.sqlite", "journal.sqlite", "rituals.sqlite", "advice.sqlite", "lifelog/lifelog.db"]
    static let growing: Set<String> = ["events", "ritual_sent", "ritual_nudges", "answer", "context", "hidden"]

    /// Accepts a data folder, or a backup folder made by scripts/backup_data.sh (the data is then in its JarvisReminder subfolder, which keeps the former name).
    static func dataFolder(_ path: String) throws -> URL {
        let u = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        for c in [u, u.appendingPathComponent("JarvisReminder")] where FileManager.default.fileExists(atPath: c.appendingPathComponent("jarvis.db").path) { return c }
        throw VerifyError.usage("no jarvis.db in \(path)")
    }

    static func compare(before: String, after: String) throws -> VerifyReport {
        let b = try dataFolder(before), a = try dataFolder(after)
        guard b.path != a.path else { throw VerifyError.usage("--before and --after are the same folder") }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jr-verify-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: tmp) }
        var rep = VerifyReport()
        for name in databases {
            let hasB = FileManager.default.fileExists(atPath: b.appendingPathComponent(name).path)
            let hasA = FileManager.default.fileExists(atPath: a.appendingPathComponent(name).path)
            if !hasB { if hasA { rep.notes.append("\(name) is new") }; continue }
            if !hasA { rep.problems.append("\(name) is gone"); continue }
            let old = try Snapshot(copying: b.appendingPathComponent(name), into: tmp.appendingPathComponent("before-" + name.replacingOccurrences(of: "/", with: "-")))
            let new = try Snapshot(copying: a.appendingPathComponent(name), into: tmp.appendingPathComponent("after-" + name.replacingOccurrences(of: "/", with: "-")))
            for (side, s) in [("before", old), ("after", new)] where !s.integrityOK { rep.problems.append("\(name) (\(side)) fails the integrity check") }
            if new.version < old.version { rep.problems.append("\(name) schema version went from \(old.version) to \(new.version)") }
            if new.version > old.version { rep.notes.append("\(name) schema version went from \(old.version) to \(new.version)") }
            let oldTables = try old.tables(), newTables = try new.tables()
            for t in newTables where !oldTables.contains(t) { rep.notes.append("\(name) has a new table \(t)") }
            for t in oldTables {
                guard newTables.contains(t) else { rep.problems.append("\(name) lost the table \(t)"); continue }
                let columns = try old.columns(t), now = try new.columns(t)
                let lost = columns.filter { c in !now.contains { $0.name == c.name } }
                guard lost.isEmpty else { rep.problems.append("\(name) \(t) lost the column \(lost.map(\.name).joined(separator: ", "))"); continue }
                if now.count > columns.count { rep.notes.append("\(name) \(t) has new columns") }
                // Both sides are read with the OLD column list and key, so an added column does not look like a changed row.
                var x = try old.rows(t, columns); let y = try new.rows(t, columns)
                // What was forgotten more than 30 days ago are destroyed on purpose; until then a missing one is a loss.
                if ["memory_trash", "ritual_trash", "trash"].contains(t) { for id in try old.expiredTrash(t, now: Date()) where y[id] == nil { x[id] = nil } }
                // "Skip it" holds until its time; the app clears old ones.
                if t == "hidden" { for id in try old.expiredSkips(now: Date()) where y[id] == nil { x[id] = nil } }
                var d = TableDiff(database: name, table: t, before: x.count, after: y.count, growthAllowed: growing.contains(t))
                for (id, h) in x { if let other = y[id] { if other != h { d.changed.append(show(id)) } } else { d.missing.append(show(id)) } }
                for id in y.keys where x[id] == nil { d.added.append(show(id)) }
                d.missing.sort(); d.changed.sort(); d.added.sort()
                rep.tables.append(d)
            }
        }
        return rep
    }

    /// Ids are random identifiers, numbers or setting names. Anything else could be the user's text, so only a short hash of it is shown.
    static func show(_ id: String) -> String {
        if id.range(of: #"^[A-Za-z0-9_.:-]{1,64}$"#, options: .regularExpression) != nil { return id }
        return "#" + SHA256.hash(data: Data(id.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}

/// A private copy of one database file.
final class Snapshot {
    struct Column { var name: String; var keyIndex: Int }
    private var db: OpaquePointer?

    init(copying source: URL, into target: URL) throws {
        // The file and its write-ahead log must belong together. If either moved while copying (the app is writing), copy again.
        var stable = false
        for _ in 0..<10 {
            for ext in ["", "-wal"] { try? FileManager.default.removeItem(atPath: target.path + ext) }
            let was = Self.stamp(source)
            do {
                try FileManager.default.copyItem(atPath: source.path, toPath: target.path)
                if FileManager.default.fileExists(atPath: source.path + "-wal") { try FileManager.default.copyItem(atPath: source.path + "-wal", toPath: target.path + "-wal") }
            } catch { usleep(100_000); continue }
            if Self.stamp(source) == was { stable = true; break }
            usleep(100_000)
        }
        guard stable else { throw VerifyError.unreadable("\(source.lastPathComponent) could not be copied, or kept changing while it was copied") }
        for ext in ["", "-wal"] { chmod(target.path + ext, 0o600) }
        guard sqlite3_open_v2(target.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, sqlite3_exec(db, "SELECT count(*) FROM sqlite_master", nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(db); db = nil
            throw VerifyError.unreadable("\(source.lastPathComponent) is not a readable database")
        }
    }
    deinit { sqlite3_close(db) }

    private static func stamp(_ u: URL) -> [Int] {
        ["", "-wal"].flatMap { ext -> [Int] in
            var s = stat()
            guard stat(u.path + ext, &s) == 0 else { return [-1] }
            return [Int(s.st_ino), Int(s.st_size), s.st_mtimespec.tv_sec, s.st_mtimespec.tv_nsec]
        }
    }

    private func each(_ sql: String, _ row: (OpaquePointer?) -> Void) throws {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { throw VerifyError.unreadable("a table could not be read") }
        defer { sqlite3_finalize(st) }
        var rc = sqlite3_step(st)
        while rc == SQLITE_ROW { row(st); rc = sqlite3_step(st) }
        guard rc == SQLITE_DONE else { throw VerifyError.unreadable("a table could not be read to the end") }
    }
    private static func bytes(_ st: OpaquePointer?, _ i: Int32) -> Data {
        guard let p = sqlite3_column_blob(st, i) else { return Data() }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(st, i)))
    }
    private static func text(_ st: OpaquePointer?, _ i: Int32) -> String { String(decoding: bytes(st, i), as: UTF8.self) }
    private static func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    var integrityOK: Bool { var r: [String] = []; do { try each("PRAGMA integrity_check") { r.append(Self.text($0, 0)) } } catch { return false }; return r == ["ok"] }
    var version: Int { var v = 0; try? each("PRAGMA user_version") { v = Int(sqlite3_column_int64($0, 0)) }; return v }
    func tables() throws -> [String] {
        var r: [String] = []
        try each("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY name") { r.append(Self.text($0, 0)) }
        return r
    }
    func columns(_ table: String) throws -> [Column] {
        var r: [Column] = []
        try each("PRAGMA table_info(\(Self.quote(table)))") { r.append(Column(name: Self.text($0, 1), keyIndex: Int(sqlite3_column_int64($0, 5)))) }
        return r
    }

    func expiredSkips(now: Date) throws -> [String] {
        var r: [String] = []
        try each("SELECT id FROM hidden WHERE until < \(now.timeIntervalSince1970)") { r.append(Self.text($0, 0)) }
        return r
    }
    func expiredTrash(_ table: String, now: Date) throws -> [String] {
        var r: [String] = []
        try each("SELECT id FROM \(table) WHERE deleted_at < \(now.timeIntervalSince1970 - Trash.seconds)") { r.append(Self.text($0, 0)) }
        return r
    }

    /// Row id to a hash over every value with its type and length, so 1, 1.0 and "1" differ and values cannot run into each other.
    func rows(_ table: String, _ columns: [Column]) throws -> [String: Data] {
        let key = columns.filter { $0.keyIndex > 0 }.sorted { $0.keyIndex < $1.keyIndex }.map { Self.quote($0.name) }
        let idColumns = key.isEmpty ? ["rowid"] : key
        var out: [String: Data] = [:]
        try each("SELECT \((idColumns + columns.map { Self.quote($0.name) }).joined(separator: ", ")) FROM \(Self.quote(table))") { st in
            let n = Int32(idColumns.count)
            var h = SHA256()
            for i in n..<(n + Int32(columns.count)) {
                let type = sqlite3_column_type(st, i)
                var value = Data()
                switch type {
                case SQLITE_NULL: break
                case SQLITE_INTEGER: withUnsafeBytes(of: sqlite3_column_int64(st, i)) { value.append(contentsOf: $0) }
                case SQLITE_FLOAT: withUnsafeBytes(of: sqlite3_column_double(st, i).bitPattern) { value.append(contentsOf: $0) }
                default: value = Self.bytes(st, i)
                }
                h.update(data: Data("\(type):\(value.count):".utf8)); h.update(data: value)
            }
            out[(0..<n).map { Self.text(st, $0) }.joined(separator: ":")] = Data(h.finalize())
        }
        return out
    }
}

func runVerifyUpgrade(_ o: Options) -> Int32 {
    guard let b = o.flags["before"], let a = o.flags["after"] else { fail("usage: jarvisctl verify-upgrade --before DIR --after DIR") }
    do {
        let r = try UpgradeVerifier.compare(before: b, after: a)
        for l in r.lines { print(l) }
        return r.differences == 0 ? 0 : 1
    } catch { fail("verify-upgrade: \(error)") }
}
