import Darwin
import Foundation

public enum TrustedPath {
    /// True when the file, every folder above it, and everything a link on the way points to, belong to this user or to root, and nobody else may
    /// write there. The admin group may (Homebrew needs that): its members can become root anyway.
    public static func isOurs(_ path: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        var links = 0, left = parts(path), at = "", s = stat()
        guard lstat("/", &s) == 0, allowed(s) else { return false }
        while !left.isEmpty {
            let name = left.removeFirst()
            if name == ".." { at = (at as NSString).deletingLastPathComponent; if at == "/" { at = "" }; continue }
            let next = at + "/" + name
            guard lstat(next, &s) == 0 else { return false }
            if s.st_mode & S_IFMT == S_IFLNK {
                links += 1
                guard links <= 32, s.st_uid == getuid() || s.st_uid == 0, let to = try? FileManager.default.destinationOfSymbolicLink(atPath: next) else { return false }
                if to.hasPrefix("/") { at = "" }
                left = parts(to) + left
                continue
            }
            guard allowed(s) else { return false }
            at = next
        }
        return true
    }
    private static func parts(_ p: String) -> [String] { p.split(separator: "/").map(String.init).filter { $0 != "." } }

    static let admin: gid_t = 80
    private static func allowed(_ s: stat) -> Bool {
        guard s.st_uid == getuid() || s.st_uid == 0 else { return false }
        // In a sticky folder (/tmp) nobody can exchange what belongs to somebody else.
        if s.st_mode & S_IFMT == S_IFDIR, s.st_mode & S_ISVTX != 0 { return true }
        return s.st_mode & 0o002 == 0 && (s.st_mode & 0o020 == 0 || s.st_gid == admin)
    }
}
