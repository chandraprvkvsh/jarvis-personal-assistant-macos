import Foundation
import SQLite3
import JarvisCore

public enum StoreError: Error { case open(String), sql(String), corrupt }

/// SQLite persistence for one user. One transaction per commit; WAL; schema version in user_version.
public actor SQLiteStore: TaskStore {
    nonisolated(unsafe) private var db: OpaquePointer?
    public let path: String
    static let schemaVersion = 3

    public init(path: String) throws {
        self.path = path
        if path != ":memory:" {
            let dir = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw StoreError.open(String(cString: sqlite3_errmsg(handle)))
        }
        db = handle
        sqlite3_busy_timeout(handle, 5000)      // the app, the backend and the terminal may share one file: wait, do not fail
        if path != ":memory:" { chmod(path, 0o600) }
        try Self.exec(handle, "PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON; PRAGMA secure_delete=ON;")
        try Self.migrate(handle)
        if path != ":memory:" { for ext in ["-wal", "-shm"] { chmod(path + ext, 0o600) } }
    }

    deinit { sqlite3_close(db) }

    // MARK: setup

    static func exec(_ db: OpaquePointer?, _ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let m = err.map { String(cString: $0) } ?? "sql error"; sqlite3_free(err); throw StoreError.sql(m)
        }
    }

    static func readVersion(_ db: OpaquePointer?) -> Int {
        var stmt: OpaquePointer?
        sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &stmt, nil)
        sqlite3_step(stmt); let v = Int(sqlite3_column_int(stmt, 0)); sqlite3_finalize(stmt)
        return v
    }

    static func migrate(_ db: OpaquePointer?) throws {
        if readVersion(db) >= schemaVersion { return }
        // Two processes may start at once. Take the write lock first (it waits for the busy timeout), then look again.
        try exec(db, "BEGIN IMMEDIATE;")
        if readVersion(db) >= schemaVersion { try exec(db, "COMMIT;"); return }
        do { try exec(db, """
        CREATE TABLE IF NOT EXISTS tasks(
          id TEXT PRIMARY KEY, title TEXT NOT NULL, notes TEXT NOT NULL DEFAULT '', due REAL, due_text TEXT,
          kind TEXT NOT NULL DEFAULT 'at', priority INTEGER NOT NULL DEFAULT 1, recurrence TEXT,
          status TEXT NOT NULL DEFAULT 'open', snoozed_until REAL, created_at REAL NOT NULL,
          completed_at REAL, evidence TEXT, slip_count INTEGER NOT NULL DEFAULT 0);
        CREATE INDEX IF NOT EXISTS tasks_status ON tasks(status);
        CREATE TABLE IF NOT EXISTS reminder_state(
          task_id TEXT PRIMARY KEY, level INTEGER NOT NULL DEFAULT 0, next_fire_at REAL,
          ignored_count INTEGER NOT NULL DEFAULT 0, last_nag_at REAL);
        CREATE INDEX IF NOT EXISTS state_fire ON reminder_state(next_fire_at);
        CREATE TABLE IF NOT EXISTS events(
          seq INTEGER PRIMARY KEY AUTOINCREMENT, ts REAL NOT NULL, kind TEXT NOT NULL, task_id TEXT, payload TEXT NOT NULL DEFAULT '');
        CREATE TABLE IF NOT EXISTS prefs(key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS memories(id TEXT PRIMARY KEY, text TEXT NOT NULL, created_at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS memory_trash(id TEXT PRIMARY KEY, text TEXT NOT NULL, created_at REAL NOT NULL, deleted_at REAL NOT NULL);
        PRAGMA user_version = \(schemaVersion);
        """); try exec(db, "COMMIT;") } catch { try? exec(db, "ROLLBACK;"); throw error }
    }

    // MARK: statement helpers

    private func run(_ sql: String, _ binds: [Any?] = []) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw StoreError.sql(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, binds)
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else { throw StoreError.sql(String(cString: sqlite3_errmsg(db))) }
    }

    private func query<T>(_ sql: String, _ binds: [Any?] = [], _ row: (OpaquePointer?) -> T) throws -> [T] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw StoreError.sql(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, binds)
        var out: [T] = []
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW { out.append(row(stmt)); rc = sqlite3_step(stmt) }
        // Anything else is a read that broke off (busy, damaged, disk): never handed out as an empty or shorter answer.
        guard rc == SQLITE_DONE else { throw StoreError.sql(String(cString: sqlite3_errmsg(db))) }
        return out
    }

    private func bind(_ stmt: OpaquePointer?, _ binds: [Any?]) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, v) in binds.enumerated() {
            let idx = Int32(i + 1)
            switch v {
            case nil: sqlite3_bind_null(stmt, idx)
            case let s as String: sqlite3_bind_text(stmt, idx, s, -1, transient)
            case let n as Int: sqlite3_bind_int64(stmt, idx, Int64(n))
            case let n as Int64: sqlite3_bind_int64(stmt, idx, n)
            case let d as Double: sqlite3_bind_double(stmt, idx, d)
            case let d as Date: sqlite3_bind_double(stmt, idx, d.timeIntervalSince1970)
            case let u as UUID: sqlite3_bind_text(stmt, idx, u.uuidString, -1, transient)
            default: sqlite3_bind_null(stmt, idx)
            }
        }
    }

    private static func text(_ s: OpaquePointer?, _ i: Int32) -> String? {
        sqlite3_column_type(s, i) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(s, i))
    }
    private static func date(_ s: OpaquePointer?, _ i: Int32) -> Date? {
        sqlite3_column_type(s, i) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(s, i))
    }

    // MARK: TaskStore

    public func commit(_ changes: [StoreChange]) async throws {
        try Self.exec(db, "BEGIN IMMEDIATE;")
        do {
            for c in changes {
                if let t = c.task {
                    try run("""
                    INSERT INTO tasks(id,title,notes,due,due_text,kind,priority,recurrence,status,snoozed_until,created_at,completed_at,evidence,slip_count)
                    VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET title=excluded.title,notes=excluded.notes,due=excluded.due,due_text=excluded.due_text,
                      kind=excluded.kind,priority=excluded.priority,recurrence=excluded.recurrence,status=excluded.status,
                      snoozed_until=excluded.snoozed_until,completed_at=excluded.completed_at,evidence=excluded.evidence,slip_count=excluded.slip_count
                    """, [t.id, t.title, t.notes, t.due, t.dueText, t.kind.rawValue, t.priority, t.recurrence?.spec, t.status.rawValue,
                          t.snoozedUntil, t.createdAt, t.completedAt, t.evidence, t.slipCount])
                }
                if let s = c.state {
                    try run("""
                    INSERT INTO reminder_state(task_id,level,next_fire_at,ignored_count,last_nag_at) VALUES(?,?,?,?,?)
                    ON CONFLICT(task_id) DO UPDATE SET level=excluded.level,next_fire_at=excluded.next_fire_at,
                      ignored_count=excluded.ignored_count,last_nag_at=excluded.last_nag_at
                    """, [s.taskId, s.level, s.nextFireAt, s.ignoredCount, s.lastNagAt])
                }
                if let id = c.removeState { try run("DELETE FROM reminder_state WHERE task_id=?", [id]) }
                if let m = c.memory { try run("INSERT OR REPLACE INTO memories(id,text,created_at) VALUES(?,?,?)", [m.id, m.text, m.createdAt]); try run("DELETE FROM memory_trash WHERE id=?", [m.id]) }
                if let id = c.removeMemory {
                    // Forgetting is moving to the trash, in the same transaction. There is no other way out of `memories`.
                    try run("INSERT OR REPLACE INTO memory_trash(id,text,created_at,deleted_at) SELECT id,text,created_at,? FROM memories WHERE id=?", [c.event?.ts ?? Date(), id])
                    try run("DELETE FROM memories WHERE id=?", [id])
                }
                if let e = c.event { try run("INSERT INTO events(ts,kind,task_id,payload) VALUES(?,?,?,?)", [e.ts, e.kind, e.taskId, e.payload]) }
            }
            try Self.exec(db, "COMMIT;")
        } catch {
            try? Self.exec(db, "ROLLBACK;")
            throw error
        }
    }

    private static let taskCols = "id,title,notes,due,due_text,kind,priority,recurrence,status,snoozed_until,created_at,completed_at,evidence,slip_count"

    private static func readTask(_ s: OpaquePointer?) -> TaskItem {
        TaskItem(id: UUID(uuidString: text(s, 0) ?? "") ?? UUID(), title: text(s, 1) ?? "", notes: text(s, 2) ?? "",
                 due: date(s, 3), dueText: text(s, 4), kind: DeadlineKind(rawValue: text(s, 5) ?? "at") ?? .at,
                 priority: Int(sqlite3_column_int(s, 6)), recurrence: text(s, 7).flatMap { Recurrence(spec: $0) },
                 status: TaskStatus(rawValue: text(s, 8) ?? "open") ?? .open, snoozedUntil: date(s, 9),
                 createdAt: date(s, 10) ?? Date(timeIntervalSince1970: 0), completedAt: date(s, 11), evidence: text(s, 12),
                 slipCount: Int(sqlite3_column_int(s, 13)))
    }

    public func task(id: UUID) async throws -> TaskItem? {
        try query("SELECT \(Self.taskCols) FROM tasks WHERE id=?", [id], Self.readTask).first
    }
    public func openTasks() async throws -> [TaskItem] {
        try query("SELECT \(Self.taskCols) FROM tasks WHERE status='open' ORDER BY created_at", [], Self.readTask)
    }
    public func allTasks() async throws -> [TaskItem] {
        try query("SELECT \(Self.taskCols) FROM tasks ORDER BY created_at", [], Self.readTask)
    }

    private static func readState(_ s: OpaquePointer?) -> ReminderState {
        ReminderState(taskId: UUID(uuidString: text(s, 0) ?? "") ?? UUID(), level: Int(sqlite3_column_int(s, 1)), nextFireAt: date(s, 2),
                      ignoredCount: Int(sqlite3_column_int(s, 3)), lastNagAt: date(s, 4))
    }
    public func state(for id: UUID) async throws -> ReminderState? {
        try query("SELECT task_id,level,next_fire_at,ignored_count,last_nag_at FROM reminder_state WHERE task_id=?", [id], Self.readState).first
    }
    public func dueStates(upTo date: Date) async throws -> [ReminderState] {
        try query("""
        SELECT r.task_id,r.level,r.next_fire_at,r.ignored_count,r.last_nag_at FROM reminder_state r
        JOIN tasks t ON t.id=r.task_id WHERE t.status='open' AND r.next_fire_at IS NOT NULL AND (r.next_fire_at<=?
          -- Called "later than now": the clock was wrong then and has been set back. Its next time means nothing, only the owner's own times do.
          OR (r.last_nag_at>? AND max(coalesce(t.due,0),coalesce(t.snoozed_until,0))<=?)) ORDER BY r.next_fire_at
        """, [date, date.addingTimeInterval(300), date], Self.readState)
    }

    public func events(limit: Int) async throws -> [EventRecord] { try events("", limit) }
    /// The same without the firings of reminders: what somebody changed, however many went off since.
    public func changes(limit: Int) async throws -> [EventRecord] { try events("WHERE kind<>'nagged'", limit) }
    private func events(_ which: String, _ limit: Int) throws -> [EventRecord] {
        try query("SELECT seq,ts,kind,task_id,payload FROM events \(which) ORDER BY seq DESC LIMIT ?", [limit]) { s in
            EventRecord(seq: sqlite3_column_int64(s, 0), ts: Self.date(s, 1) ?? Date(), kind: Self.text(s, 2) ?? "",
                        taskId: Self.text(s, 3).flatMap { UUID(uuidString: $0) }, payload: Self.text(s, 4) ?? "")
        }
    }

    public func advanceState(_ s: ReminderState, expecting: Date?, event: EventRecord?) async throws -> Bool {
        try Self.exec(db, "BEGIN IMMEDIATE;")
        do {
            try run("""
            UPDATE reminder_state SET level=?, next_fire_at=?, ignored_count=?, last_nag_at=?
            WHERE task_id=? AND ((next_fire_at IS NULL AND ? IS NULL) OR ABS(next_fire_at - ?) < 0.001)
              AND EXISTS(SELECT 1 FROM tasks WHERE id=? AND status='open')
            """, [s.level, s.nextFireAt, s.ignoredCount, s.lastNagAt, s.taskId, expecting, expecting, s.taskId])
            let won = sqlite3_changes(db) == 1
            if won, let e = event { try run("INSERT INTO events(ts,kind,task_id,payload) VALUES(?,?,?,?)", [e.ts, e.kind, e.taskId, e.payload]) }
            try Self.exec(db, "COMMIT;")
            return won
        } catch {
            try? Self.exec(db, "ROLLBACK;")
            throw error
        }
    }

    public func memories() async throws -> [MemoryItem] {
        try query("SELECT id,text,created_at FROM memories ORDER BY created_at ASC, rowid ASC", []) { s in
            MemoryItem(id: UUID(uuidString: Self.text(s, 0) ?? "") ?? UUID(), text: Self.text(s, 1) ?? "", createdAt: Self.date(s, 2) ?? Date())
        }
    }

    public func trashedMemories() async throws -> [MemoryItem] {
        try query("SELECT id,text,created_at FROM memory_trash ORDER BY deleted_at DESC, rowid DESC", []) { s in
            MemoryItem(id: UUID(uuidString: Self.text(s, 0) ?? "") ?? UUID(), text: Self.text(s, 1) ?? "", createdAt: Self.date(s, 2) ?? Date())
        }
    }
    /// Destroys forgotten facts whose 30 days are over. The only code that does.
    public func purgeTrash(now: Date) async throws {
        try run("DELETE FROM memory_trash WHERE deleted_at < ?", [now.addingTimeInterval(-Trash.seconds)])
        // The words must leave the write-ahead log too (secure_delete overwrites them in the file only).
        if sqlite3_changes(db) > 0 { try Self.exec(db, "PRAGMA wal_checkpoint(TRUNCATE);") }
    }

    public func preferences() async throws -> Preferences {
        var p = Preferences()
        for (k, v) in try query("SELECT key,value FROM prefs", [], { (Self.text($0, 0) ?? "", Self.text($0, 1) ?? "") }) { _ = p.set(key: k, value: v) }
        return p
    }
    public func setPreference(key: String, value: String) async throws {
        try run("INSERT INTO prefs(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [key, value])
    }

    // MARK: maintenance

    /// Test hook: run raw SQL (used to plant a failing trigger and prove commits roll back).
    public func unsafeExecForTests(_ sql: String) throws { try Self.exec(db, sql) }

    public func integrityOK() throws -> Bool {
        try query("PRAGMA integrity_check", [], { Self.text($0, 0) ?? "" }).first == "ok"
    }

    /// Daily backup using VACUUM INTO; keeps the newest `keep` files. The trash is left out (`emptyTrash`). The copy is written beside today's file and takes its place only when
    /// it is whole, checked and on disk, so a failure never costs a good copy. Throws `corrupt` when the database itself is damaged.
    public func backup(to directory: String, now: Date, keep: Int = 14) throws -> String {
        guard try integrityOK() else { throw StoreError.corrupt }
        return try Self.copy(db, to: directory, prefix: "", ext: ".db", now: now, keep: keep, aged: false)
    }
    public static func backUp(file: String, as name: String, to directory: String, now: Date, keep: Int = 14) throws {
        var h: OpaquePointer?
        defer { sqlite3_close(h) }
        guard sqlite3_open_v2(file, &h, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw StoreError.open(String(cString: sqlite3_errmsg(h))) }
        sqlite3_busy_timeout(h, 5000)
        guard isSound(h) else { throw StoreError.corrupt }
        _ = try copy(h, to: directory, prefix: name + "-", ext: ".sqlite", now: now, keep: keep, aged: true)
    }
    private static func isSound(_ h: OpaquePointer?) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        return sqlite3_prepare_v2(h, "PRAGMA integrity_check", -1, &stmt, nil) == SQLITE_OK && sqlite3_step(stmt) == SQLITE_ROW && text(stmt, 0) == "ok"
    }

    private static func copy(_ db: OpaquePointer?, to directory: String, prefix: String, ext: String, now: Date, keep: Int, aged: Bool) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // What a crash left behind. Another process may be writing one right now, so only old ones go.
        for n in (try? fm.contentsOfDirectory(atPath: directory)) ?? [] where n.hasSuffix(".partial") {
            let p = (directory as NSString).appendingPathComponent(n)
            if let d = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date, Date().timeIntervalSince(d) > 3600 { try? fm.removeItem(atPath: p) }
        }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
        let file = (directory as NSString).appendingPathComponent(prefix + f.string(from: now) + ext)
        let part = "\(file).\(UUID().uuidString.prefix(8)).partial"
        do {
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, "VACUUM INTO ?", -1, &stmt, nil) == SQLITE_OK, sqlite3_bind_text(stmt, 1, part, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
                  sqlite3_step(stmt) == SQLITE_DONE else { throw StoreError.sql(String(cString: sqlite3_errmsg(db))) }
            chmod(part, 0o600)
            try emptyTrash(in: part)
            try checkCopy(part)
            guard rename(part, file) == 0 else { throw StoreError.sql("the backup could not be put in place") }
        } catch { try? fm.removeItem(atPath: part); throw error }
        rotate(directory, prefix: prefix, ext: ext, today: f.string(from: now), keep: keep, oldest: aged ? f.string(from: now.addingTimeInterval(-Trash.seconds)) : nil)
        return file
    }

    /// Only copies go that newer ones make needless. The clock may be wrong: today's copy always stays, the two newest before it are never too old,
    /// and copies of days to come take nobody's place. Those go when there are enough others.
    private static func rotate(_ directory: String, prefix: String, ext: String, today: String, keep: Int, oldest: String?) {
        let days = ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).filter { $0.hasPrefix(prefix) && $0.hasSuffix(ext) }
            .map { String($0.dropFirst(prefix.count).dropLast(ext.count)) }.filter { $0.range(of: #"^\d{4}-\d\d-\d\d$"#, options: .regularExpression) != nil }.sorted(by: >)
        let past = days.filter { $0 < today }
        var gone = Array(past.dropFirst(max(keep - 1, 0)))
        if let oldest { gone += past.prefix(max(keep - 1, 0)).dropFirst(2).filter { $0 < oldest } }
        if past.count - gone.count + 1 >= keep { gone += days.filter { $0 > today } }
        for d in gone { try? FileManager.default.removeItem(atPath: (directory as NSString).appendingPathComponent(prefix + d + ext)) }
    }

    /// What was deleted must not live on in a copy: the rows of every trash table and the bytes they lay in.
    private static func emptyTrash(in path: String) throws {
        var h: OpaquePointer?
        defer { sqlite3_close(h) }
        guard sqlite3_open_v2(path, &h, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw StoreError.open(String(cString: sqlite3_errmsg(h))) }
        var stmt: OpaquePointer?, tables: [String] = []
        guard sqlite3_prepare_v2(h, "SELECT name FROM sqlite_master WHERE type='table' AND (name='trash' OR name LIKE '%\\_trash' ESCAPE '\\')", -1, &stmt, nil) == SQLITE_OK else { throw StoreError.sql(String(cString: sqlite3_errmsg(h))) }
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW { tables.append(text(stmt, 0) ?? ""); step = sqlite3_step(stmt) }
        sqlite3_finalize(stmt)
        guard step == SQLITE_DONE else { throw StoreError.sql(String(cString: sqlite3_errmsg(h))) }
        guard !tables.isEmpty else { return }
        try exec(h, "PRAGMA secure_delete=ON;")
        for t in tables { try exec(h, "DELETE FROM \"\(t.replacingOccurrences(of: "\"", with: "\"\""))\";") }
        try exec(h, "VACUUM;")
    }

    /// A finished copy: readable, sound, and written through to the disk (VACUUM INTO does not wait for that).
    private static func checkCopy(_ path: String) throws {
        var h: OpaquePointer?
        defer { sqlite3_close(h) }
        guard sqlite3_open_v2(path, &h, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, isSound(h) else { throw StoreError.sql("the backup copy is damaged") }
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { throw StoreError.sql("the backup copy cannot be opened") }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw StoreError.sql("the backup copy is not on disk") }
    }
}
