import Foundation
import KitAdvice
import KitSources

enum FileReadError: Error { case notAFolderOrFile, unreadable, tooBig, badCalendar }

/// Reads only regular files, never through a link, never blocking on a pipe or a device.
enum SafeFile {
    static func read(_ path: String, max: Int) throws -> (data: Data, mtime: Int) {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw FileReadError.unreadable }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { throw FileReadError.notAFolderOrFile }
        guard st.st_size <= max else { throw FileReadError.tooBig }
        guard let d = try h.read(upToCount: max + 1) ?? Optional(Data()), d.count <= max else { throw FileReadError.tooBig }
        return (d, Int(st.st_mtimespec.tv_sec))
    }
    static func kind(_ path: String) -> mode_t? {
        var st = stat(); return lstat(path, &st) == 0 ? st.st_mode & S_IFMT : nil
    }
}

/// A calendar file (.ics), or a folder of them, that the user named. No calendar permission, nothing is written.
public struct CalendarProvider: ComponentProvider {
    public let id = "calendar"
    public let category: String
    let path: String?
    let timeZone: TimeZone
    let now: @Sendable () -> Date

    /// `path` nil means the user has not named a calendar: the component is off. `category` is "general" or "startup".
    public init(path: String?, category: String = "general", timeZone: TimeZone, now: @escaping @Sendable () -> Date = { Date() }) {
        self.path = path; self.category = category; self.timeZone = timeZone; self.now = now
    }

    func events(_ now: Date) throws -> [(event: CalendarEvent, item: CalendarItem)]? {
        guard let path else { return nil }
        var paths = [path]
        if SafeFile.kind(path) == S_IFDIR {
            paths = try FileManager.default.contentsOfDirectory(atPath: path).filter { $0.lowercased().hasSuffix(".ics") && !$0.hasPrefix(".") }.sorted()
                .prefix(ICSLimits.maxFiles).map { (path as NSString).appendingPathComponent($0) }
        }
        let files = try paths.map { ICSFile(name: ($0 as NSString).lastPathComponent, category: category, data: try SafeFile.read($0, max: ICSLimits.maxFileBytes).data) }
        let r = try CalendarSources.events(files: files, now: Int(now.timeIntervalSince1970), ownerTZ: timeZone)
        if r.files == 0 && !r.errors.isEmpty { throw FileReadError.badCalendar }
        return zip(r.events, r.items).map { ($0, $1) }
    }

    public func report(now: Date) async throws -> ComponentReport {
        guard let found = try events(now) else { return ComponentReport(id: id, status: .off, asOf: now) }
        return ComponentReport(id: id, facts: found.map { e, item in
            Fact(id: "event:" + item.id.replacingOccurrences(of: "cal:", with: ""), source: id, category: Sensitivity.category(of: e.title, default: category), kind: .event,
                 text: PlainText.line(e.title), date: Date(timeIntervalSince1970: TimeInterval(e.startTimestamp)), numbers: ["minutes": Double(e.durationSeconds / 60)],
                 labels: e.allDay ? ["all_day": "yes"] : [:])
        }, asOf: now)
    }

    /// The five nearest events: the pack keeps five per source and cannot tell near from far.
    public func packJSON(query: String) async throws -> KitAdvice.JSON {
        guard let found = try events(now()), !found.isEmpty else { return .null }
        return .array(found.prefix(5).map { e, item in
            .object([("id", .string(item.id)), ("text", .string(item.text)), ("category", .string(Sensitivity.category(of: e.title, default: category))), ("ts", .int(item.ts))])
        })
    }
}

/// A folder of Markdown notes that the user named. The note's tags decide its category; its wording can only make it stricter.
public struct VaultProvider: ComponentProvider {
    public let id = "vault"
    public let category = ConsentCategories.unclassified
    static let maxTotalBytes = 64 * 1024 * 1024
    let path: String?
    public init(path: String?) { self.path = path }

    func root() throws -> VaultRoot? {
        guard let path else { return nil }
        guard SafeFile.kind(path) == S_IFDIR else { throw FileReadError.notAFolderOrFile }
        var files = 0, bytes = 0
        func children(_ dir: String, _ depth: Int) -> [VaultNode]? {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return nil }
            return names.sorted().compactMap { name -> VaultNode? in
                let p = (dir as NSString).appendingPathComponent(name)
                switch SafeFile.kind(p) {
                case S_IFLNK: return .symlink(name: name)
                case S_IFDIR:
                    if name.hasPrefix(".") || depth >= NotesVault.maxDepth { return .dir(name: name, children: [], readable: true) }
                    let c = children(p, depth + 1); return .dir(name: name, children: c ?? [], readable: c != nil)
                case S_IFREG:
                    guard name.lowercased().hasSuffix(".md"), !name.hasPrefix(".") else { return nil }
                    files += 1
                    guard files <= NotesVault.maxFiles, bytes < Self.maxTotalBytes, let r = try? SafeFile.read(p, max: NotesVault.maxNoteBytes) else {
                        return .file(name: name, bytes: [], mtime: 0, readable: false)
                    }
                    bytes += r.data.count
                    return .file(name: name, bytes: [UInt8](r.data), mtime: r.mtime, readable: true)
                default: return .other(name: name)
                }
            }
        }
        guard let top = children(path, 0) else { throw FileReadError.unreadable }
        return .folder(parts: URL(fileURLWithPath: path).resolvingSymlinksInPath().pathComponents, children: top)
    }

    public func report(now: Date) async throws -> ComponentReport {
        guard let r = try root() else { return ComponentReport(id: id, status: .off, asOf: now) }
        let n = NotesVault.search(r, query: "").status.files
        return ComponentReport(id: id, facts: n == 0 ? [] : [Fact(id: "count:notes", source: id, category: "general", kind: .count, text: "notes in your folder", numbers: ["n": Double(n)])], asOf: now)
    }

    public func packJSON(query: String) async throws -> KitAdvice.JSON {
        guard let r = try root() else { return .null }
        let hits = NotesVault.search(r, query: query).hits
        return hits.isEmpty ? .null : .array(hits.map { h in
            let i = NotesVault.item(h)
            return .object([("id", .string(i.id)), ("text", .string(i.text)), ("category", .string(Sensitivity.category(of: i.text, default: h.category))), ("ts", .int(i.ts))])
        })
    }
}
