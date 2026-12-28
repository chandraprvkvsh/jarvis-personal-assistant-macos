import Foundation
import SQLite3
import KitCore

public enum StoreError: Error, Equatable {
    case open(String), sql(String), newerSchema(found: Int, supported: Int), backupTargetExists
}

/// One row of a query result, read by column index.
public struct Row {
    let stmt: OpaquePointer?
    public func isNull(_ i: Int32) -> Bool { sqlite3_column_type(stmt, i) == SQLITE_NULL }
    public func string(_ i: Int32) -> String? { isNull(i) ? nil : String(cString: sqlite3_column_text(stmt, i)) }
    public func int(_ i: Int32) -> Int? { isNull(i) ? nil : Int(sqlite3_column_int64(stmt, i)) }
    public func double(_ i: Int32) -> Double? { isNull(i) ? nil : sqlite3_column_double(stmt, i) }
    public func bool(_ i: Int32) -> Bool { (int(i) ?? 0) != 0 }
    public func date(_ i: Int32) -> Date? { double(i).map { Date(timeIntervalSince1970: $0) } }
    public func data(_ i: Int32) -> Data? {
        guard !isNull(i), let p = sqlite3_column_blob(stmt, i) else { return nil }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, i)))
    }
}

/// A small SQLite wrapper for one user's file: owner-only folder and file, WAL, secure delete, ordered migrations.
/// Calls are serialised by a lock, so one `Database` may be shared by the UI, a timer and the IPC server.
public final class Database: @unchecked Sendable {
    nonisolated(unsafe) private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let path: String

    /// `migrations[n]` moves the schema from version n to n+1. The version is kept in `PRAGMA user_version`.
    /// A file written by a newer build is refused rather than guessed at.
    public init(path: String, migrations: [String]) throws {
        self.path = path
        if path != ":memory:" {
            try AppPaths.ensureDir((path as NSString).deletingLastPathComponent)
        }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            let m = String(cString: sqlite3_errmsg(handle)); sqlite3_close(handle); throw StoreError.open(m)
        }
        db = handle
        sqlite3_busy_timeout(handle, 5000)
        if path != ":memory:" { chmod(path, 0o600) }
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON; PRAGMA secure_delete=ON;")
        try migrate(migrations)
        if path != ":memory:" { for ext in ["-wal", "-shm"] { chmod(path + ext, 0o600) } }
    }

    deinit { sqlite3_close(db) }

    public var version: Int {
        lock.lock(); defer { lock.unlock() }
        return (try? query("PRAGMA user_version") { $0.int(0) ?? 0 }.first) ?? 0
    }

    private func migrate(_ migrations: [String]) throws {
        if version == migrations.count { return }
        if version > migrations.count { throw StoreError.newerSchema(found: version, supported: migrations.count) }
        // Two processes may start at once: take the write lock first, then look again.
        try exec("BEGIN IMMEDIATE;")
        do {
            var v = version
            if v > migrations.count { throw StoreError.newerSchema(found: v, supported: migrations.count) }
            while v < migrations.count {
                try exec(migrations[v])
                v += 1
                try exec("PRAGMA user_version = \(v);")
            }
            try exec("COMMIT;")
        } catch { try? exec("ROLLBACK;"); throw error }
    }

    public func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let m = err.map { String(cString: $0) } ?? "sql error"; sqlite3_free(err); throw StoreError.sql(m)
        }
    }

    /// Runs one statement with bound values. Never build SQL by joining user text: always bind it.
    public func run(_ sql: String, _ binds: [Any?] = []) throws {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw StoreError.sql(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, binds)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw StoreError.sql(String(cString: sqlite3_errmsg(db))) }
    }

    public func query<T>(_ sql: String, _ binds: [Any?] = [], _ row: (Row) -> T) throws -> [T] {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw StoreError.sql(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, binds)
        var out: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW { out.append(row(Row(stmt: stmt))) }
            else if rc == SQLITE_DONE { break }
            else { throw StoreError.sql(String(cString: sqlite3_errmsg(db))) }
        }
        return out
    }

    public var lastInsertRowID: Int64 { lock.lock(); defer { lock.unlock() }; return sqlite3_last_insert_rowid(db) }
    public var changes: Int { lock.lock(); defer { lock.unlock() }; return Int(sqlite3_changes(db)) }

    /// All-or-nothing group of statements. The lock is held for the whole block.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        try exec("BEGIN IMMEDIATE;")
        do { let r = try body(); try exec("COMMIT;"); return r }
        catch { try? exec("ROLLBACK;"); throw error }
    }

    /// A consistent copy of the whole database (for export and backup). Refuses to overwrite a file.
    public func backup(to target: String) throws {
        guard !FileManager.default.fileExists(atPath: target) else { throw StoreError.backupTargetExists }
        try AppPaths.ensureDir((target as NSString).deletingLastPathComponent)
        try run("VACUUM INTO ?", [target])
        chmod(target, 0o600)
    }

    private func bind(_ stmt: OpaquePointer?, _ binds: [Any?]) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, v) in binds.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case nil: sqlite3_bind_null(stmt, idx)
            case let s as String: sqlite3_bind_text(stmt, idx, s, -1, transient)
            case let b as Bool: sqlite3_bind_int64(stmt, idx, b ? 1 : 0)
            case let n as Int: sqlite3_bind_int64(stmt, idx, Int64(n))
            case let n as Int64: sqlite3_bind_int64(stmt, idx, n)
            case let d as Double: sqlite3_bind_double(stmt, idx, d)
            case let d as Date: sqlite3_bind_double(stmt, idx, d.timeIntervalSince1970)
            case let u as UUID: sqlite3_bind_text(stmt, idx, u.uuidString, -1, transient)
            case let d as Data: _ = d.withUnsafeBytes { sqlite3_bind_blob(stmt, idx, $0.baseAddress, Int32(d.count), transient) }
            default: sqlite3_bind_null(stmt, idx)
            }
        }
    }
}
