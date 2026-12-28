import Foundation

/// Every temporary file of the tests lives under one folder per test run, removed when the run ends.
public enum TestTemp {
    public static let root: String = {
        let path = NSTemporaryDirectory() + "jr-run-\(getpid())-\(UUID().uuidString.prefix(8))/"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        kept = path
        atexit { if let p = kept { try? FileManager.default.removeItem(atPath: p) } }
        return path
    }()
    nonisolated(unsafe) private static var kept: String?
}

public extension String {
    var waitsForYes: Bool { hasSuffix("?") || hasSuffix("Yes or no.") }
    /// The same question in either wording.
    func asks(_ question: String) -> Bool { self == question + "?" || self == question + ". Yes or no." }
}
