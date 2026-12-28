import Darwin
import Foundation

/// Every store makes its files 0600 and its folders 0700. This puts right what came from elsewhere: a copied or restored folder, an older version.
public enum OwnerOnly {
    /// Only what Jarvis itself keeps there. Someone may have named a folder with other things in it, and those are not touched.
    static let folders: Set<String> = ["backups", "lifelog", "web", "suite"]
    static func isOurs(_ file: String) -> Bool {
        file == "web-token" || [".db", ".sqlite", ".db-wal", ".db-shm", ".sqlite-wal", ".sqlite-shm", ".json", ".jsonl", ".lock"].contains { file.hasSuffix($0) }
    }

    /// Takes the rights of group and others away; adds none, follows no link.
    public static func tighten(dataDir: String) {
        let fm = FileManager.default
        close(dataDir)
        for name in (try? fm.contentsOfDirectory(atPath: dataDir)) ?? [] {
            let p = (dataDir as NSString).appendingPathComponent(name)
            if folders.contains(name) { all(p) } else if isOurs(name) { close(p) }
        }
        all(dataDir + "-Backups")       // "back up my data"
    }
    private static func all(_ dir: String) {
        guard let kind = close(dir), kind == S_IFDIR, let e = FileManager.default.enumerator(atPath: dir) else { return }
        while let f = e.nextObject() as? String { close((dir as NSString).appendingPathComponent(f)) }
    }
    @discardableResult private static func close(_ path: String) -> mode_t? {
        var s = stat()
        guard lstat(path, &s) == 0 else { return nil }
        let kind = s.st_mode & S_IFMT
        guard s.st_uid == getuid(), kind == S_IFREG || kind == S_IFDIR else { return kind }
        if s.st_mode & 0o077 != 0 { chmod(path, s.st_mode & 0o700) }
        return kind
    }
}
