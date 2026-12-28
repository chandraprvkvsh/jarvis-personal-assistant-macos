import Foundation

/// Tells whether a turn changed any of Jarvis' own data files, whichever module did it. Sizes and times only, nothing is opened.
/// The advice log is left out: every answer writes to it. Errs on the side of "yes": then an older "undo" is no longer offered.
public struct WriteMark: Equatable, Sendable {
    private static let files = ["jarvis.db", "crm.sqlite", "journal.sqlite", "rituals.sqlite"].flatMap { [$0, $0 + "-wal"] }
    private let marks: [[Int]]
    /// Every store in the folder and in the modules' own folders below it ("lifelog/lifelog.db"), but for backups and the advice log.
    static func all(in dir: String) -> [String] {
        let fm = FileManager.default, top = (try? fm.contentsOfDirectory(atPath: dir)) ?? []
        let below = top.filter { !$0.contains(".") && $0 != "backups" }.flatMap { d in ((try? fm.contentsOfDirectory(atPath: (dir as NSString).appendingPathComponent(d))) ?? []).map { d + "/" + $0 } }
        return (top + below).filter { f in [".db", ".sqlite", ".json"].contains { f.hasSuffix($0) } && !f.hasPrefix("advice") }.sorted()
    }
    public init(dataDir: String, of names: [String]? = nil) {
        marks = (names.map { $0.flatMap { [$0, $0 + "-wal"] } } ?? Self.files).map { f in
            var s = stat()
            guard stat((dataDir as NSString).appendingPathComponent(f), &s) == 0, s.st_size > 0 else { return [] }
            return [Int(s.st_size), s.st_mtimespec.tv_sec, s.st_mtimespec.tv_nsec]
        }
    }
}
