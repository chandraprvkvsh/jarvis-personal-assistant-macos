import Foundation

public indirect enum VaultNode {
    /// `readable` false = open() fails (permissions); `mtime` whole seconds
    case file(name: String, bytes: [UInt8], mtime: Int, readable: Bool)
    /// `readable` false = scandir() fails
    case dir(name: String, children: [VaultNode], readable: Bool)
    case symlink(name: String)
    case other(name: String)  // fifo, socket, device

    var name: String {
        switch self { case let .file(n, _, _, _), let .dir(n, _, _), let .symlink(n), let .other(n): return n }
    }
}

public enum VaultRoot {
    case notFound
    case linkOrNotFolder
    /// `parts` = Path.resolve().parts of the vault folder (checked for cloud-sync folder names)
    case folder(parts: [String], children: [VaultNode])
}

public struct VaultHit: Equatable {
    public var relpath: String
    public var category: String
    public var hits: Int
    public var passage: String
    public var mtime: Int
}

public struct VaultItem: Equatable {
    public var id: String
    public var text: String
    public var category: String
    public var ts: Int
}

public struct VaultStatus: Equatable {
    public var files = 0
    public var categories: [String: Int] = [:]
    public var skipped: [String: Int] = [:]
    public var warnings: [String] = []
    public var errors: [String] = []
}

public enum NotesVault {
    public static let maxNoteBytes = 1024 * 1024
    public static let maxFiles = 5000
    public static let maxDepth = 12
    public static let passageChars = 600
    public static let privateCategory = "private"
    public static let unclassified = "unclassified"
    /// most restrictive first
    public static let tagOrder = [privateCategory, "health", "relationship", "finance", "startup", "general"]
    static let cloudMarkers: Set<String> = [".stfolder", ".dropbox", ".dropbox.cache", ".sync", ".owncloudsync.log", ".nextcloudsync.log", ".icloud"]
    static let cloudNames = Rx("^(dropbox|onedrive[^\\n]*|google ?drive|googledrive|icloud ?drive|mobile documents|pcloud ?drive|mega|nextcloud|owncloud|box sync|sync)$", ci: true)
    static let word = Rx("[A-Za-z0-9]{2,}")
    static let ctrl = Rx("[\\x00-\\x08\\x0b\\x0c\\x0e-\\x1f\\x7f]")
    static let tagLine = Rx("^\\s*tags?\\s*:\\s*([^\\n]*)$", ci: true)
    static let listItem = Rx("^\\s*-\\s*([^\\n]+)$")
    static let paraSplit = Rx("\\n\\s*\\n")

    // MARK: pure helpers
    static func words(_ text: String) -> Set<String> { Set(word.findall(text).map { $0.lowercased() }) }

    /// (tags, body). Accepts `tags: x`, `tags: [a, b]`, `tags: a, b` and a YAML list block. Anything else: no tags.
    public static func frontMatter(_ text: String) -> (tags: [String], body: String) {
        let sc = Array(text.unicodeScalars)
        guard sc.starts(with: Array("---".unicodeScalars)) else { return ([], text) }
        // text.find("\n---", 3)
        let needle = Array("\n---".unicodeScalars)
        var end = -1
        if sc.count >= 3 + needle.count {
            for i in 3...(sc.count - needle.count) where Array(sc[i..<(i + needle.count)]) == needle { end = i; break }
        }
        if end == -1 { return ([], text) }
        let head = Py.string(sc[3..<end]), body = Py.string(sc[min(end + 4, sc.count)...])
        var tags: [String] = []
        let lines = Py.splitlines(head)
        func clean(_ t: String) -> String { Py.strip(Py.strip(t), "'\"#").lowercased() }
        for (i, line) in lines.enumerated() {
            guard let m = tagLine.match(line) else { continue }
            let rest = Py.strip(m.group(1) ?? "")
            if !rest.isEmpty {
                tags += Py.split(Py.strip(rest, "[]"), sep: ",").map(clean)
            } else {
                for nxt in lines[(i + 1)...] {
                    guard let mm = listItem.match(nxt) else { break }
                    tags.append(clean(mm.group(1) ?? ""))
                }
            }
        }
        return (tags.filter { !$0.isEmpty }, body)
    }

    public static func category(forTags tags: [String]) -> String {
        for c in tagOrder where tags.contains(c) { return c }
        return unclassified
    }

    static func passage(_ body: String, _ q: Set<String>) -> String {
        var paras = paraSplit.split(body).filter { !Py.strip($0).isEmpty }
        if paras.isEmpty { paras = [body] }
        var best = paras[0], bestN = q.intersection(words(paras[0])).count
        for p in paras.dropFirst() { let n = q.intersection(words(p)).count; if n > bestN { best = p; bestN = n } }
        return Py.prefix(Py.flat(ctrl.sub(best, with: " ")), passageChars)
    }

    // MARK: walk
    struct Walk {
        var skipped: [String: Int] = [:]
        var warnings: [String] = []
        var errors: [String] = []
        mutating func skip(_ why: String) { skipped[why, default: 0] += 1 }
    }

    /// Search the whole vault; also returns what status() reports.
    public static func search(_ root: VaultRoot, query: String, limit: Int = 6) -> (hits: [VaultHit], status: VaultStatus) {
        var st = VaultStatus()
        var w = Walk()
        let q = Set(word.findall(query).prefix(12).map { $0.lowercased() })
        guard case let .folder(parts, top) = root else {
            w.errors.append(root.isNotFound ? "the notes folder was not found" : "the notes folder is a link or not a folder (links are never followed)")
            st.errors = w.errors
            return ([], st)
        }
        if parts.contains(where: { cloudNames.match($0) != nil }) {
            w.warnings.append("the notes folder looks like a cloud-synced folder; its files may be incomplete")
        }
        var notes: [(rel: String, bytes: [UInt8], mtime: Int, readable: Bool)] = []
        var stack: [(rel: String, nodes: [VaultNode]?, readable: Bool, depth: Int)] = [("", top, true, 0)]
        while let (rel, nodesOpt, readable, depth) = stack.popLast() {
            guard readable, let nodes = nodesOpt else { w.skip("unreadable"); continue }
            let entries = Py.stableSorted(nodes) { Py.less($0.name, $1.name) }
            if !rel.isEmpty && entries.contains(where: { cloudMarkers.contains($0.name) }) {
                w.warnings.append("skipped a synced folder (\(Py.prefix(rel, 60)))")
                w.skip("synced")
                continue
            }
            for e in entries {
                switch e {
                case .symlink: w.skip("symlink"); continue
                default: break
                }
                if e.name.unicodeScalars.first == "." { w.skip("hidden"); continue }
                if case let .dir(name, children, rd) = e {
                    if cloudNames.match(name) != nil {
                        w.warnings.append("skipped a cloud-synced folder (\(Py.prefix(name, 40)))")
                        w.skip("synced")
                    } else if depth < maxDepth {
                        stack.append((rel.isEmpty ? name : rel + "/" + name, children, rd, depth + 1))
                    }
                    continue
                }
                guard case let .file(name, bytes, mtime, rd) = e, name.lowercased().unicodeScalars.suffix(3).elementsEqual(".md".unicodeScalars) else { continue }
                if notes.count >= maxFiles { w.skip("too_many"); continue }
                notes.append((rel.isEmpty ? name : rel + "/" + name, bytes, mtime, rd))
            }
        }
        notes = Py.stableSorted(notes) { Py.less($0.rel, $1.rel) }
        var hits: [VaultHit] = []
        for n in notes {
            if !n.readable { w.skip("unreadable"); continue }
            if n.bytes.count > maxNoteBytes { w.skip("too_big"); continue }
            let text = String(decoding: n.bytes, as: UTF8.self)  // errors="replace"
            st.files += 1
            let (tags, body) = frontMatter(text)
            let cat = category(forTags: tags)
            st.categories[cat, default: 0] += 1
            let count = q.isEmpty ? 0 : q.intersection(words(body)).count
            if count > 0 { hits.append(VaultHit(relpath: n.rel, category: cat, hits: count, passage: passage(body, q), mtime: n.mtime)) }
        }
        hits = Py.stableSorted(hits) { $0.hits != $1.hits ? $0.hits > $1.hits : Py.less($0.relpath, $1.relpath) }
        var seen = Set<String>()
        st.warnings = w.warnings.filter { seen.insert($0).inserted }
        st.skipped = w.skipped
        st.errors = w.errors
        return (Array(hits.prefix(limit)), st)
    }

    /// {"id": "<relpath>#1", "text": "<relpath>: <passage>", "category", "ts": mtime}
    public static func item(_ h: VaultHit) -> VaultItem {
        VaultItem(id: "\(h.relpath)#1", text: "\(h.relpath): \(h.passage)", category: h.category, ts: h.mtime)
    }
}

extension VaultRoot {
    var isNotFound: Bool { if case .notFound = self { return true }; return false }
}
