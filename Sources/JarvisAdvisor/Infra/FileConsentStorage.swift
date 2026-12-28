import Foundation
import KitAdvice

/// `advice-consent.json` in the Jarvis support folder, readable by the user only. Fails closed: a file that is a link, belongs to
/// someone else, is open to others, is damaged, or could not be written means "everything denied", never the defaults (which allow some).
public final class FileConsentStorage: ConsentStorage, @unchecked Sendable {
    public static let fileName = "advice-consent.json"
    static let denyAll: String = {
        "{\"cats\": {" + ConsentCategories.all.map { "\"\($0)\": false" }.joined(separator: ", ") + "}, \"granted_utc\": null, \"host\": null}"
    }()
    static let maxBytes = 64 * 1024

    public let path: String
    private let lock = NSLock()
    private var writeFailed = false

    public init(path: String) { self.path = path }
    public convenience init(dataDir: String) { self.init(path: (dataDir as NSString).appendingPathComponent(Self.fileName)) }

    /// True after a write did not reach the disk: every category reads as denied until a later write succeeds.
    public var lastWriteFailed: Bool { lock.lock(); defer { lock.unlock() }; return writeFailed }

    /// nil only when nothing was ever stored.
    public func read() -> String? {
        lock.lock(); defer { lock.unlock() }
        if writeFailed { return Self.denyAll }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return errno == ENOENT ? nil : Self.denyAll }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(), st.st_mode & 0o077 == 0, st.st_size <= off_t(Self.maxBytes) else { return Self.denyAll }
        guard let data = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(), let text = String(data: data, encoding: .utf8),
              let json = try? JSON.parse(text), json["cats"]?.isObject == true else { return Self.denyAll }
        return text
    }

    public func write(_ json: String) {
        lock.lock(); defer { lock.unlock() }
        writeFailed = !replace(with: Data(json.utf8))
        // An old grant must not outlive a revoke that could not be saved, not even after a restart: empty the old file (it then reads as denied).
        if writeFailed {
            let fd = open(path, O_WRONLY | O_TRUNC | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if fd >= 0 { close(fd) }
        }
    }

    /// A new 0600 file beside the old one, flushed, then renamed over it. A link at `path` is replaced, never followed.
    private func replace(with data: Data) -> Bool {
        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let tmp = path + ".\(UUID().uuidString).tmp"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let wrote = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, data.count) } == data.count
        let ok = wrote && fchmod(fd, 0o600) == 0 && fsync(fd) == 0
        close(fd)
        if ok, rename(tmp, path) == 0 { return true }
        unlink(tmp)
        return false
    }
}
